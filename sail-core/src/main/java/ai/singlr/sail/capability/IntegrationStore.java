/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

import ai.singlr.sail.capability.CapabilityTypes.ChannelIntegration;
import ai.singlr.sail.capability.CapabilityTypes.CreateIntegration;
import ai.singlr.sail.capability.CapabilityTypes.EffectiveIntegration;
import ai.singlr.sail.capability.CapabilityTypes.Integration;
import ai.singlr.sail.capability.CapabilityTypes.IntegrationKind;
import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.capability.CapabilityTypes.UpdateIntegration;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.StageSkill;
import ai.singlr.sail.store.MessagingAccess;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Persistent registry for company MCP integrations ({@code integrations}) and channel attachments
 * ({@code channel_integrations}), encrypting secrets at rest via {@link IntegrationSecrets} and
 * never exposing secret values through public read views.
 */
public final class IntegrationStore {

  private static final int MAX_NAME_CHARS = 128;

  private static final String INTEGRATION_COLS =
      """
      i.id, i.slug, i.name, i.kind, i.enabled, i.transport_json, i.secrets_enc,
      i.tool_policies_json, i.auto_attach, i.created_by, i.updated_by, i.created_at, i.updated_at""";

  private final Sqlite db;
  private final MessagingAccess access;
  private final IntegrationSecrets secrets;
  private final TransportValidator validator;
  private final InstantSource clock;

  public IntegrationStore(
      Sqlite db, IntegrationSecrets secrets, TransportValidator validator, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.access = new MessagingAccess(db);
    this.secrets = Objects.requireNonNull(secrets, "secrets");
    this.validator = Objects.requireNonNull(validator, "validator");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /** Lists all integrations ordered by slug (secret key names only, never values). */
  public List<Integration> list() {
    return listPositioned().value();
  }

  /**
   * Lists all integrations ordered by slug alongside the stream cursor of the same read snapshot.
   */
  public Positioned<List<Integration>> listPositioned() {
    return db.read(
        () -> {
          var position = StreamLog.position(db);
          var list =
              db.query(
                  "SELECT " + INTEGRATION_COLS + " FROM integrations i ORDER BY i.slug ASC",
                  this::mapIntegration);
          return new Positioned<>(list, position);
        });
  }

  /** Finds an integration by id or slug (secret key names only, never values). */
  public Optional<Integration> find(String idOrSlug) {
    Strings.requireNonBlank(idOrSlug, "Integration id");
    return db.read(() -> findInTx(idOrSlug));
  }

  /** Creates a new MCP integration, validating its transport and encrypting secrets at rest. */
  public Integration create(String actorId, CreateIntegration spec) {
    return createPositioned(actorId, spec).value();
  }

  /** Creates a new MCP integration alongside the stream cursor of the same write transaction. */
  public Positioned<Integration> createPositioned(String actorId, CreateIntegration spec) {
    Strings.requireNonBlank(actorId, "Actor id");
    Objects.requireNonNull(spec, "spec");
    StageSkill.requireName(spec.slug());
    var name = requireName(spec.name());
    var kind = Objects.requireNonNull(spec.kind(), "kind");
    var transport = validator.validate(kind, spec.transport());
    var validatedSecrets = validator.validateSecrets(kind, spec.secrets());
    var policies = spec.toolPolicies() == null ? Map.<String, ToolPolicy>of() : spec.toolPolicies();
    var encrypted = secrets.encrypt(validatedSecrets);
    var now = clock.instant();
    var id = Ids.newId().toString();
    return db.transaction(
        () -> {
          if (db.queryOne("SELECT 1 FROM integrations WHERE slug = ?1", row -> 1, spec.slug())
              .isPresent()) {
            throw new MessagingConflictException(
                "Integration slug '" + spec.slug() + "' already exists.");
          }
          db.execute(
              """
              INSERT INTO integrations (
                  id, slug, name, kind, enabled, transport_json, secrets_enc, tool_policies_json,
                  auto_attach, created_by, updated_by, created_at, updated_at)
              VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?10, ?11, ?11)""",
              id,
              spec.slug(),
              name,
              kind.wire(),
              spec.enabled() ? 1 : 0,
              YamlUtil.dumpJson(new LinkedHashMap<>(transport)),
              encrypted,
              dumpPolicies(policies),
              spec.autoAttach() ? 1 : 0,
              actorId,
              now);
          var created = findInTx(id).orElseThrow();
          StreamLog.foundationChanged(
              db, StreamLog.Audience.company(), "integration", created.id(), now);
          return new Positioned<>(created, StreamLog.position(db));
        });
  }

  /**
   * Updates an existing integration; preserves stored secrets when {@code spec.secrets()} is null.
   */
  public Integration update(String actorId, String idOrSlug, UpdateIntegration spec) {
    return updatePositioned(actorId, idOrSlug, spec).value();
  }

  /** Updates an existing integration alongside the stream cursor of the same write transaction. */
  public Positioned<Integration> updatePositioned(
      String actorId, String idOrSlug, UpdateIntegration spec) {
    Strings.requireNonBlank(actorId, "Actor id");
    Strings.requireNonBlank(idOrSlug, "Integration id");
    Objects.requireNonNull(spec, "spec");
    var now = clock.instant();
    return db.transaction(
        () -> {
          var current = findInTx(idOrSlug).orElseThrow(MessagingNotFoundException::integration);
          var name = spec.name() != null ? requireName(spec.name()) : current.name();
          var kind = spec.kind() != null ? spec.kind() : current.kind();
          var enabled = spec.enabled() != null ? spec.enabled() : current.enabled();
          var transport =
              spec.transport() != null
                  ? validator.validate(kind, spec.transport())
                  : validator.validate(kind, current.transport());
          var policies = spec.toolPolicies() != null ? spec.toolPolicies() : current.toolPolicies();
          var autoAttach = spec.autoAttach() != null ? spec.autoAttach() : current.autoAttach();
          if (spec.secrets() == null
              && Objects.equals(name, current.name())
              && kind == current.kind()
              && enabled == current.enabled()
              && Objects.equals(transport, current.transport())
              && Objects.equals(policies, current.toolPolicies())
              && autoAttach == current.autoAttach()) {
            return new Positioned<>(current, StreamLog.position(db));
          }
          if (spec.secrets() != null) {
            var encrypted = secrets.encrypt(validator.validateSecrets(kind, spec.secrets()));
            db.execute(
                """
                UPDATE integrations
                SET name = ?2, kind = ?3, enabled = ?4, transport_json = ?5, secrets_enc = ?6,
                    tool_policies_json = ?7, auto_attach = ?8, updated_by = ?9, updated_at = ?10
                WHERE id = ?1""",
                current.id(),
                name,
                kind.wire(),
                enabled ? 1 : 0,
                YamlUtil.dumpJson(new LinkedHashMap<>(transport)),
                encrypted,
                dumpPolicies(policies),
                autoAttach ? 1 : 0,
                actorId,
                now);
          } else {
            db.execute(
                """
                UPDATE integrations
                SET name = ?2, kind = ?3, enabled = ?4, transport_json = ?5,
                    tool_policies_json = ?6, auto_attach = ?7, updated_by = ?8, updated_at = ?9
                WHERE id = ?1""",
                current.id(),
                name,
                kind.wire(),
                enabled ? 1 : 0,
                YamlUtil.dumpJson(new LinkedHashMap<>(transport)),
                dumpPolicies(policies),
                autoAttach ? 1 : 0,
                actorId,
                now);
          }
          var updated = findInTx(current.id()).orElseThrow();
          StreamLog.foundationChanged(
              db, StreamLog.Audience.company(), "integration", updated.id(), now);
          return new Positioned<>(updated, StreamLog.position(db));
        });
  }

  /** Deletes an integration by id or slug. */
  public void delete(String idOrSlug) {
    deletePositioned(idOrSlug);
  }

  /** Deletes an integration and returns the stream cursor of the same write transaction. */
  public long deletePositioned(String idOrSlug) {
    Strings.requireNonBlank(idOrSlug, "Integration id");
    return db.transaction(
        () -> {
          var current = findInTx(idOrSlug).orElseThrow(MessagingNotFoundException::integration);
          db.execute("DELETE FROM integrations WHERE id = ?1", current.id());
          StreamLog.foundationChanged(
              db, StreamLog.Audience.company(), "integration", current.id(), clock.instant());
          return StreamLog.position(db);
        });
  }

  /** Lists integrations explicitly attached to {@code channelId} for an active channel member. */
  public List<ChannelIntegration> channelIntegrations(String personId, String channelId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    return db.read(
        () -> {
          access.checkChannelMember(personId, channelId);
          return db.query(
              "SELECT "
                  + INTEGRATION_COLS
                  + ", ci.tool_policies_override_json, ci.attached_by, ci.attached_at"
                  + " FROM channel_integrations ci"
                  + " JOIN integrations i ON i.id = ci.integration_id"
                  + " WHERE ci.channel_id = ?1"
                  + " ORDER BY i.slug ASC",
              row ->
                  new ChannelIntegration(
                      mapIntegration(row),
                      parsePoliciesJson(row.text(13)),
                      row.text(14),
                      row.instant(15)),
              channelId);
        });
  }

  /**
   * Attaches {@code integrationIdOrSlug} to {@code channelId} with optional policy overrides.
   * Non-admins are refused when {@code override} loosens any base policy.
   */
  public ChannelIntegration attachToChannel(
      String personId,
      String channelId,
      String integrationIdOrSlug,
      Map<String, ToolPolicy> override,
      boolean isAdmin) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    Strings.requireNonBlank(integrationIdOrSlug, "Integration id");
    var normalizedOverride = override == null ? Map.<String, ToolPolicy>of() : Map.copyOf(override);
    var now = clock.instant();
    return db.transaction(
        () -> {
          access.checkChannelMember(personId, channelId);
          var integration =
              findInTx(integrationIdOrSlug).orElseThrow(MessagingNotFoundException::integration);
          var existingOverride = existingOverrideInTx(channelId, integration.id());
          var effectiveCurrent =
              McpPolicyEvaluator.merge(integration.toolPolicies(), existingOverride);
          var effectiveNext =
              McpPolicyEvaluator.merge(integration.toolPolicies(), normalizedOverride);
          if (!isAdmin && McpPolicyEvaluator.loosensEffective(effectiveCurrent, effectiveNext)) {
            throw new MessagingRefusedException(
                "Only an admin may loosen MCP tool approval policies.");
          }
          var overrideJson = normalizedOverride.isEmpty() ? null : dumpPolicies(normalizedOverride);
          db.execute(
              """
              INSERT INTO channel_integrations (
                  channel_id, integration_id, tool_policies_override_json, attached_by, attached_at)
              VALUES (?1, ?2, ?3, ?4, ?5)
              ON CONFLICT (channel_id, integration_id) DO UPDATE
                SET tool_policies_override_json = excluded.tool_policies_override_json,
                    attached_by = excluded.attached_by,
                    attached_at = excluded.attached_at""",
              channelId,
              integration.id(),
              overrideJson,
              personId,
              now);
          StreamLog.foundationChanged(
              db, StreamLog.Audience.channel(channelId), "integration", integration.id(), now);
          return new ChannelIntegration(integration, normalizedOverride, personId, now);
        });
  }

  /**
   * Detaches {@code integrationIdOrSlug} from {@code channelId}. Non-admins are refused when the
   * integration is {@code auto_attach} or when deleting the channel override would loosen effective
   * tool policies relative to the current channel override.
   */
  public void detachFromChannel(
      String personId, String channelId, String integrationIdOrSlug, boolean isAdmin) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    Strings.requireNonBlank(integrationIdOrSlug, "Integration id");
    db.transaction(
        () -> {
          access.checkChannelMember(personId, channelId);
          var integration =
              findInTx(integrationIdOrSlug).orElseThrow(MessagingNotFoundException::integration);
          var existingOverride = existingOverrideInTx(channelId, integration.id());
          if (!isAdmin) {
            var effectiveCurrent =
                McpPolicyEvaluator.merge(integration.toolPolicies(), existingOverride);
            if (integration.autoAttach()
                || McpPolicyEvaluator.loosensEffective(
                    effectiveCurrent, integration.toolPolicies())) {
              throw new MessagingRefusedException(
                  "Only an admin may detach an auto-attached integration or loosen its MCP tool"
                      + " policy.");
            }
          }
          db.execute(
              "DELETE FROM channel_integrations WHERE channel_id = ?1 AND integration_id = ?2",
              channelId,
              integration.id());
          StreamLog.foundationChanged(
              db,
              StreamLog.Audience.channel(channelId),
              "integration",
              integration.id(),
              clock.instant());
        });
  }

  /**
   * Resolves all enabled integrations effective for {@code channelId} (both {@code auto_attach} and
   * channel-attached), including decrypted secrets and merged policies, for internal
   * materialization.
   */
  public List<EffectiveIntegration> effectiveForChannel(String channelId) {
    MessagingLimits.requireChannelId(channelId);
    var found =
        new ArrayList<>(
            db.read(
                () ->
                    db.query(
                        "SELECT "
                            + INTEGRATION_COLS
                            + ", ci.tool_policies_override_json"
                            + " FROM integrations i"
                            + " LEFT JOIN channel_integrations ci"
                            + "   ON ci.channel_id = ?1 AND ci.integration_id = i.id"
                            + " WHERE i.enabled = 1 AND i.auto_attach = 1"
                            + " UNION ALL"
                            + " SELECT "
                            + INTEGRATION_COLS
                            + ", ci.tool_policies_override_json"
                            + " FROM channel_integrations ci"
                            + " JOIN integrations i ON i.id = ci.integration_id"
                            + " WHERE ci.channel_id = ?1 AND i.enabled = 1 AND i.auto_attach = 0",
                        this::mapEffectiveIntegration,
                        channelId)));
    found.sort(Comparator.comparing(entry -> entry.integration().slug()));
    return List.copyOf(found);
  }

  /**
   * Evaluates the fail-closed {@link ToolPolicy} for {@code rawToolName} in {@code channelId}.
   * Unknown integrations or channels always fail closed to {@link ToolPolicy#ASK_INBOX}.
   */
  public ToolPolicy evaluateToolPolicy(String channelId, String rawToolName) {
    if (Strings.isBlank(channelId) || Strings.isBlank(rawToolName)) {
      return ToolPolicy.ASK_INBOX;
    }
    var ref = McpPolicyEvaluator.parseMcpTool(rawToolName);
    if (ref.isEmpty()) {
      return ToolPolicy.ASK_INBOX;
    }
    var slug = ref.get().integrationSlug();
    var toolName = ref.get().toolName();
    return db.read(
        () ->
            db.queryOne(
                    """
                    SELECT i.tool_policies_json, ci.tool_policies_override_json
                    FROM integrations i
                    LEFT JOIN channel_integrations ci
                      ON ci.integration_id = i.id AND ci.channel_id = ?1
                    WHERE i.slug = ?2 AND i.enabled = 1
                      AND (i.auto_attach = 1 OR ci.integration_id IS NOT NULL)""",
                    row -> {
                      var merged =
                          McpPolicyEvaluator.merge(
                              parsePoliciesJson(row.text(0)), parsePoliciesJson(row.text(1)));
                      return McpPolicyEvaluator.evaluate(merged, toolName);
                    },
                    channelId,
                    slug)
                .orElse(ToolPolicy.ASK_INBOX));
  }

  private Map<String, ToolPolicy> existingOverrideInTx(String channelId, String integrationId) {
    return db.queryOne(
            "SELECT tool_policies_override_json FROM channel_integrations"
                + " WHERE channel_id = ?1 AND integration_id = ?2",
            row -> parsePoliciesJson(row.text(0)),
            channelId,
            integrationId)
        .orElse(Map.of());
  }

  private EffectiveIntegration mapEffectiveIntegration(Sqlite.Row row) {
    var integration = mapIntegration(row);
    var decrypted = secrets.decrypt(row.bytes(6));
    var merged =
        McpPolicyEvaluator.merge(integration.toolPolicies(), parsePoliciesJson(row.text(13)));
    return new EffectiveIntegration(integration, decrypted, merged);
  }

  private Optional<Integration> findInTx(String idOrSlug) {
    return db.queryOne(
        "SELECT " + INTEGRATION_COLS + " FROM integrations i WHERE i.id = ?1 OR i.slug = ?1",
        this::mapIntegration,
        idOrSlug);
  }

  private Integration mapIntegration(Sqlite.Row row) {
    return new Integration(
        row.text(0),
        row.text(1),
        row.text(2),
        IntegrationKind.of(row.text(3)).orElseThrow(),
        row.integer(4) != 0,
        YamlUtil.parseMap(row.text(5)),
        secrets.secretKeys(row.bytes(6)),
        parsePoliciesJson(row.text(7)),
        row.integer(8) != 0,
        row.text(9),
        row.text(10),
        row.instant(11),
        row.instant(12));
  }

  private static String requireName(String raw) {
    var trimmed = Strings.requireNonBlank(raw, "name").trim();
    if (trimmed.length() > MAX_NAME_CHARS) {
      throw new IllegalArgumentException("name must be at most " + MAX_NAME_CHARS + " characters.");
    }
    return trimmed;
  }

  private static String dumpPolicies(Map<String, ToolPolicy> policies) {
    var wire = new LinkedHashMap<String, Object>();
    policies.forEach((k, v) -> wire.put(k, v.wire()));
    return YamlUtil.dumpJson(wire);
  }

  private static Map<String, ToolPolicy> parsePoliciesJson(String json) {
    if (Strings.isBlank(json)) {
      return Map.of();
    }
    return McpPolicyEvaluator.parsePolicyMap(YamlUtil.parseMap(json));
  }
}
