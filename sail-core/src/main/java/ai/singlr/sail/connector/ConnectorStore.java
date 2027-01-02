/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.SlugSuggestions;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorScope;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorStatus;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary;
import ai.singlr.sail.connector.ConnectorTypes.CreateConnector;
import ai.singlr.sail.connector.ConnectorTypes.UpdateConnector;
import ai.singlr.sail.engine.StageSkill;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.PreconditionConflictException;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.time.Instant;
import java.time.InstantSource;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Persistent connector registry ({@code connectors}) spanning org ({@code company}), channel
 * ({@code channel}), and personal ({@code person}) scopes. Encrypts all tokens/secrets at rest via
 * {@link IntegrationSecrets} and enforces strict scope isolation.
 */
public final class ConnectorStore {

  private static final String COLS =
      """
      c.id, c.slug, c.name, c.scope, c.channel_id, c.person_id, c.provider, c.account_email,
      c.status, c.config_json, c.credentials_enc, c.scopes_json, c.tool_policies_json,
      c.created_by, c.updated_by, c.created_at, c.updated_at, c.last_used_at, c.last_checked_at,
      c.last_error, c.reauth_since,
      COALESCE(
          (SELECT COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)
             FROM fdes f WHERE f.id = c.updated_by),
          (SELECT COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)
             FROM fdes f WHERE f.handle = c.updated_by))""";

  private final Sqlite db;
  private final IntegrationSecrets secrets;
  private final InstantSource clock;

  public ConnectorStore(Sqlite db, IntegrationSecrets secrets, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.secrets = Objects.requireNonNull(secrets, "secrets");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  InstantSource getClock() {
    return clock;
  }

  /**
   * Lists all {@code company} connectors plus {@code channel} connectors for active non-archived
   * channels where {@code personId} is an active member. Never returns {@code person} connectors.
   */
  public Positioned<List<ConnectorSummary>> listOrgAndVisibleChannelsPositioned(String personId) {
    Strings.requireNonBlank(personId, "personId");
    return db.read(
        () -> {
          var pos = StreamLog.position(db);
          var list =
              db.query(
                  "SELECT "
                      + COLS
                      + " FROM connectors c"
                      + " WHERE c.scope = 'company'"
                      + " UNION ALL"
                      + " SELECT "
                      + COLS
                      + " FROM channel_members cm"
                      + " JOIN channels ch ON ch.id = cm.channel_id"
                      + " JOIN connectors c ON c.channel_id = cm.channel_id AND c.scope = 'channel'"
                      + " WHERE cm.member_id = ?1"
                      + "   AND cm.left_at IS NULL"
                      + "   AND ch.archived_at IS NULL"
                      + " ORDER BY 4 ASC, 2 ASC",
                  row -> ConnectorCodec.mapRecord(row, secrets).summary(),
                  personId);
          return new Positioned<>(list, pos);
        });
  }

  /** Lists {@code channel} connectors for {@code channelId} after verifying active membership. */
  public Positioned<List<ConnectorSummary>> listChannelPositioned(
      String personId, String channelId) {
    Strings.requireNonBlank(personId, "personId");
    Strings.requireNonBlank(channelId, "channelId");
    return db.read(
        () -> {
          if (!isActiveChannelMemberInTx(personId, channelId)) {
            throw MessagingNotFoundException.channel();
          }
          var pos = StreamLog.position(db);
          var list =
              db.query(
                  "SELECT "
                      + COLS
                      + " FROM connectors c"
                      + " WHERE c.scope = 'channel' AND c.channel_id = ?1"
                      + " ORDER BY c.slug ASC",
                  row -> ConnectorCodec.mapRecord(row, secrets).summary(),
                  channelId);
          return new Positioned<>(list, pos);
        });
  }

  /** Lists {@code person} connectors belonging exclusively to {@code personId}. */
  public Positioned<List<ConnectorSummary>> listPersonalPositioned(String personId) {
    Strings.requireNonBlank(personId, "personId");
    return db.read(
        () -> {
          var pos = StreamLog.position(db);
          var list =
              db.query(
                  "SELECT "
                      + COLS
                      + " FROM connectors c"
                      + " WHERE c.scope = 'person' AND c.person_id = ?1"
                      + " ORDER BY c.slug ASC",
                  row -> ConnectorCodec.mapRecord(row, secrets).summary(),
                  personId);
          return new Positioned<>(list, pos);
        });
  }

  /**
   * Reads a single connector by id visible to {@code callerPersonId} on either the org/channel
   * endpoint ({@code personalEndpoint == false}) or the personal endpoint ({@code personalEndpoint
   * == true}), paired with the atomic stream cursor.
   */
  public Positioned<ConnectorSummary> findVisiblePositioned(
      String id, boolean personalEndpoint, String callerPersonId) {
    Strings.requireNonBlank(id, "Connector id");
    Strings.requireNonBlank(callerPersonId, "callerPersonId");
    return db.read(
        () -> {
          var pos = StreamLog.position(db);
          var summary =
              findRecordInTx(id).orElseThrow(MessagingNotFoundException::connector).summary();
          requireEndpointOwnershipInTx(summary, personalEndpoint, callerPersonId);
          return new Positioned<>(summary, pos);
        });
  }

  /**
   * Host-only lookup of every non-disabled connector visible to an agent turn in {@code channelId}
   * acting for {@code personId}. Personal connectors are included only when {@code personalAllowed}
   * is {@code true}; channel connectors require active membership in a non-archived channel.
   */
  public List<ConnectorRecord> visibleForTurn(
      String personId, String channelId, boolean personalAllowed) {
    Strings.requireNonBlank(personId, "personId");
    return db.read(
        () -> {
          var records = new ArrayList<ConnectorRecord>();
          records.addAll(
              db.query(
                  "SELECT "
                      + COLS
                      + " FROM connectors c"
                      + " WHERE c.scope = 'company' AND c.status != 'disabled'"
                      + " ORDER BY c.slug ASC",
                  row -> ConnectorCodec.mapRecord(row, secrets)));
          if (!Strings.isBlank(channelId) && isActiveChannelMemberInTx(personId, channelId)) {
            records.addAll(
                db.query(
                    "SELECT "
                        + COLS
                        + " FROM connectors c"
                        + " WHERE c.scope = 'channel' AND c.channel_id = ?1"
                        + "   AND c.status != 'disabled'"
                        + " ORDER BY c.slug ASC",
                    row -> ConnectorCodec.mapRecord(row, secrets),
                    channelId));
          }
          if (personalAllowed) {
            records.addAll(
                db.query(
                    "SELECT "
                        + COLS
                        + " FROM connectors c"
                        + " WHERE c.scope = 'person' AND c.person_id = ?1"
                        + "   AND c.status != 'disabled'"
                        + " ORDER BY c.slug ASC",
                    row -> ConnectorCodec.mapRecord(row, secrets),
                    personId));
          }
          return List.copyOf(records);
        });
  }

  /** Host-only lookup of a connector record by id (including encrypted credentials). */
  public Optional<ConnectorRecord> findRecordById(String id) {
    if (Strings.isBlank(id)) {
      return Optional.empty();
    }
    return db.read(() -> findRecordInTx(id));
  }

  /**
   * Validates that an OAuth start target (channel or existing connector being reconnected) exists
   * and matches the requested scope, owner, and provider before issuing a redirect URL.
   */
  public void verifyOAuthTarget(
      ConnectorScope scope,
      String channelId,
      String personId,
      ConnectorProviderKind provider,
      String connectorId) {
    ConnectorValidator.validateScopeBinding(scope, channelId, personId);
    db.read(
        () -> {
          if (!Strings.isBlank(connectorId)) {
            var existing =
                findRecordInTx(connectorId)
                    .orElseThrow(MessagingNotFoundException::connector)
                    .summary();
            if (existing.scope() != scope
                || !Objects.equals(existing.channelId(), channelId)
                || !Objects.equals(existing.personId(), personId)
                || existing.provider() != provider) {
              throw MessagingNotFoundException.connector();
            }
            if (scope == ConnectorScope.CHANNEL) {
              requireActiveChannelInTx(channelId);
            }
          } else if (scope == ConnectorScope.CHANNEL) {
            requireActiveChannelInTx(channelId);
          }
          return null;
        });
  }

  /** Decrypts a connector record's credentials on the host. */
  public Map<String, String> decryptCredentials(ConnectorRecord record) {
    Objects.requireNonNull(record, "record");
    return secrets.decrypt(record.credentialsEnc());
  }

  /** Creates a new connector in the requested scope, validating config and encrypting secrets. */
  public Positioned<ConnectorSummary> createPositioned(String actorId, CreateConnector spec) {
    Strings.requireNonBlank(actorId, "Actor id");
    Objects.requireNonNull(spec, "spec");
    var slug = ConnectorValidator.requireSlug(spec.slug());
    var name = ConnectorValidator.requireName(spec.name());
    ConnectorValidator.validateScopeBinding(spec.scope(), spec.channelId(), spec.personId());
    var provider = Objects.requireNonNull(spec.provider(), "provider");
    var status = spec.status() == null ? ConnectorStatus.CONNECTED : spec.status();
    var config = ConnectorValidator.validateConfig(provider, spec.config());
    var creds = ConnectorValidator.validateCredentials(provider, spec.credentials(), true);
    var scopes = ConnectorValidator.validateScopes(spec.scopes());
    var policies = spec.toolPolicies() == null ? Map.<String, ToolPolicy>of() : spec.toolPolicies();
    var email = ConnectorCodec.normalizeEmail(spec.accountEmail());
    var encrypted = secrets.encrypt(creds);
    var now = clock.instant();
    var id = Ids.newId().toString();
    return db.transaction(
        () -> {
          if (spec.scope() == ConnectorScope.CHANNEL) {
            requireActiveChannelInTx(spec.channelId());
          }
          if (slugExistsInTx(spec.scope(), spec.channelId(), spec.personId(), slug)) {
            var remedy =
                SlugSuggestions.tryFree(
                    slug,
                    StageSkill.MAX_NAME_LENGTH,
                    candidate ->
                        slugExistsInTx(spec.scope(), spec.channelId(), spec.personId(), candidate));
            throw new MessagingConflictException(
                "Connector slug '"
                    + slug
                    + "' already exists in this "
                    + spec.scope().wire()
                    + " scope.",
                "slug",
                remedy);
          }
          db.execute(
              """
              INSERT INTO connectors (
                  id, slug, name, scope, channel_id, person_id, provider, account_email, status,
                  config_json, credentials_enc, scopes_json, tool_policies_json,
                  created_by, updated_by, created_at, updated_at, reauth_since)
              VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?14, ?15, ?15,
                      ?16)""",
              id,
              slug,
              name,
              spec.scope().wire(),
              spec.channelId(),
              spec.personId(),
              provider.wire(),
              email,
              status.wire(),
              YamlUtil.dumpJson(new LinkedHashMap<>(config)),
              encrypted,
              YamlUtil.dumpJson(scopes),
              ConnectorCodec.dumpPolicies(policies),
              actorId,
              now,
              status == ConnectorStatus.NEEDS_REAUTH ? now : null);
          var saved = findRecordInTx(id).orElseThrow().summary();
          emitChangedInTx(saved, now);
          return new Positioned<>(saved, StreamLog.position(db));
        });
  }

  /**
   * Upserts an OAuth-backed connector on callback: reconnects {@code connectorId} when supplied,
   * otherwise creates a new connector in {@code scope}.
   */
  public Positioned<ConnectorSummary> saveOAuthConnectionPositioned(
      String actorId,
      String connectorId,
      String slug,
      String name,
      ConnectorScope scope,
      String channelId,
      String personId,
      ConnectorProviderKind provider,
      String accountEmail,
      Map<String, String> credentials,
      List<String> grantedScopes) {
    Strings.requireNonBlank(actorId, "Actor id");
    ConnectorValidator.validateScopeBinding(scope, channelId, personId);
    if (provider == null || !provider.isOAuth()) {
      throw new IllegalArgumentException("OAuth connection requires an OAuth provider.");
    }
    var validCreds = ConnectorValidator.validateCredentials(provider, credentials, false);
    var validScopes = ConnectorValidator.validateScopes(grantedScopes);
    var email = ConnectorCodec.normalizeEmail(accountEmail);
    var encrypted = secrets.encrypt(validCreds);
    var now = clock.instant();
    return db.transaction(
        () -> {
          if (!Strings.isBlank(connectorId)) {
            var existing =
                findRecordInTx(connectorId)
                    .orElseThrow(MessagingNotFoundException::connector)
                    .summary();
            if (existing.scope() != scope
                || !Objects.equals(existing.channelId(), channelId)
                || !Objects.equals(existing.personId(), personId)
                || existing.provider() != provider) {
              throw MessagingNotFoundException.connector();
            }
            if (scope == ConnectorScope.CHANNEL) {
              requireActiveChannelInTx(channelId);
            }
            var writeAt = monotonicWriteAt(existing.updatedAt(), now);
            db.execute(
                """
                UPDATE connectors
                SET account_email = ?1, status = 'connected', credentials_enc = ?2,
                    scopes_json = ?3, updated_by = ?4, updated_at = ?5, reauth_since = NULL
                WHERE id = ?6""",
                email != null ? email : existing.accountEmail(),
                encrypted,
                YamlUtil.dumpJson(validScopes),
                actorId,
                writeAt,
                connectorId);
            var updated = findRecordInTx(connectorId).orElseThrow().summary();
            emitChangedInTx(updated, writeAt);
            return new Positioned<>(updated, StreamLog.position(db));
          }
          if (scope == ConnectorScope.CHANNEL) {
            requireActiveChannelInTx(channelId);
          }
          var resolvedSlug = resolveAvailableSlugInTx(scope, channelId, personId, slug);
          var resolvedName = ConnectorValidator.requireName(name);
          var id = Ids.newId().toString();
          db.execute(
              """
              INSERT INTO connectors (
                  id, slug, name, scope, channel_id, person_id, provider, account_email, status,
                  config_json, credentials_enc, scopes_json, tool_policies_json,
                  created_by, updated_by, created_at, updated_at)
              VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, 'connected', '{}', ?9, ?10, '{}',
                      ?11, ?11, ?12, ?12)""",
              id,
              resolvedSlug,
              resolvedName,
              scope.wire(),
              channelId,
              personId,
              provider.wire(),
              email,
              encrypted,
              YamlUtil.dumpJson(validScopes),
              actorId,
              now);
          var created = findRecordInTx(id).orElseThrow().summary();
          emitChangedInTx(created, now);
          return new Positioned<>(created, StreamLog.position(db));
        });
  }

  /**
   * Updates an existing connector after verifying scope/owner ownership. Preserves encrypted
   * credentials when {@code spec.credentials()} is {@code null}.
   */
  public Positioned<ConnectorSummary> updatePositioned(
      String actorId,
      String id,
      boolean personalEndpoint,
      String callerPersonId,
      UpdateConnector spec) {
    Strings.requireNonBlank(actorId, "Actor id");
    Strings.requireNonBlank(id, "Connector id");
    Objects.requireNonNull(spec, "spec");
    var now = clock.instant();
    return db.transaction(
        () -> {
          var existingRecord =
              findRecordInTx(id).orElseThrow(MessagingNotFoundException::connector);
          var existing = existingRecord.summary();
          requireEndpointOwnershipInTx(existing, personalEndpoint, callerPersonId);
          if (spec.expectedUpdatedAt() != null
              && !existing.updatedAt().equals(spec.expectedUpdatedAt())) {
            throw new PreconditionConflictException(
                "Connector '"
                    + existing.slug()
                    + "' was updated at "
                    + existing.updatedAt()
                    + " (expected "
                    + spec.expectedUpdatedAt()
                    + ").",
                null,
                existing.updatedBy(),
                ConnectorCodec.resolveActorNameInTx(db, existing.updatedBy()),
                existing.updatedAt(),
                StreamLog.position(db));
          }
          var nextName =
              spec.name() == null ? existing.name() : ConnectorValidator.requireName(spec.name());
          var nextStatus = spec.status() == null ? existing.status() : spec.status();
          if (existing.provider().isOAuth()
              && existing.status() == ConnectorStatus.NEEDS_REAUTH
              && nextStatus == ConnectorStatus.CONNECTED) {
            throw new IllegalArgumentException(
                "Reconnect OAuth connectors through sign-in before setting status to connected.");
          }
          var nextConfig =
              spec.config() == null
                  ? existing.config()
                  : ConnectorValidator.validateConfig(existing.provider(), spec.config());
          byte[] nextCredsEnc = existingRecord.credentialsEnc();
          if (spec.credentials() != null) {
            if (existing.provider().isOAuth()) {
              throw new IllegalArgumentException(
                  "OAuth connector credentials can only be updated through OAuth sign-in.");
            }
            var validated =
                ConnectorValidator.validateCredentials(
                    existing.provider(), spec.credentials(), true);
            nextCredsEnc = secrets.encrypt(validated);
          }
          var nextPolicies =
              spec.toolPolicies() == null ? existing.toolPolicies() : spec.toolPolicies();
          if (existing.provider() == ConnectorProviderKind.CUSTOM_MCP) {
            nextConfig =
                CustomMcpToolGuard.applyOnUpdate(
                    existing.config(),
                    nextConfig,
                    spec.config(),
                    existing.toolPolicies(),
                    nextPolicies,
                    spec.toolPolicies() != null);
          }
          var writeAt = monotonicWriteAt(existing.updatedAt(), now);
          var nextReauthSince =
              nextStatus == ConnectorStatus.NEEDS_REAUTH
                  ? (existing.reauthSince() != null ? existing.reauthSince() : writeAt)
                  : null;
          db.execute(
              """
              UPDATE connectors
              SET name = ?1, status = ?2, config_json = ?3, credentials_enc = ?4,
                  tool_policies_json = ?5, updated_by = ?6, updated_at = ?7, reauth_since = ?8
              WHERE id = ?9""",
              nextName,
              nextStatus.wire(),
              YamlUtil.dumpJson(new LinkedHashMap<>(nextConfig)),
              nextCredsEnc,
              ConnectorCodec.dumpPolicies(nextPolicies),
              actorId,
              writeAt,
              nextReauthSince,
              id);
          var updated = findRecordInTx(id).orElseThrow().summary();
          emitChangedInTx(updated, writeAt);
          return new Positioned<>(updated, StreamLog.position(db));
        });
  }

  /**
   * Host-only internal update after a successful OAuth token refresh. Refuses to re-enable a
   * disabled connector, emits {@code foundations.changed} if recovering from {@code needs_reauth},
   * and returns {@code false} if the connector was deleted or disabled mid-flight.
   */
  public boolean updateRefreshedCredentials(String id, Map<String, String> credentials) {
    Strings.requireNonBlank(id, "Connector id");
    var now = clock.instant();
    var encrypted = secrets.encrypt(credentials);
    return db.transaction(
        () -> {
          var existing = findRecordInTx(id).orElse(null);
          if (existing == null || existing.summary().status() == ConnectorStatus.DISABLED) {
            return false;
          }
          var wasNeedsReauth = existing.summary().status() == ConnectorStatus.NEEDS_REAUTH;
          db.execute(
              """
              UPDATE connectors
              SET credentials_enc = ?1, status = 'connected', reauth_since = NULL
              WHERE id = ?2 AND status != 'disabled'""",
              encrypted,
              id);
          if (wasNeedsReauth) {
            emitChangedInTx(existing.summary(), now);
          }
          return true;
        });
  }

  /**
   * Host-only status transition marking an OAuth connector as {@code needs_reauth}. Leaves {@code
   * updated_at} and {@code updated_by} untouched so background auth transitions never trigger
   * spurious edit conflicts or misattribute the change to the last human editor.
   */
  public void markNeedsReauth(String id) {
    if (Strings.isBlank(id)) {
      return;
    }
    var now = clock.instant();
    db.transaction(
        () -> {
          var existing = findRecordInTx(id).orElse(null);
          if (existing == null || existing.summary().status() == ConnectorStatus.NEEDS_REAUTH) {
            return;
          }
          db.execute(
              "UPDATE connectors SET status = 'needs_reauth', reauth_since = ?1 WHERE id = ?2",
              now,
              id);
          emitChangedInTx(existing.summary(), now);
        });
  }

  /**
   * Deletes a connector after verifying endpoint scope ownership and returns the deleted record
   * (for best-effort OAuth token revocation) plus the stream cursor.
   */
  public Positioned<ConnectorRecord> deletePositioned(
      String id, boolean personalEndpoint, String callerPersonId) {
    Strings.requireNonBlank(id, "Connector id");
    var now = clock.instant();
    return db.transaction(
        () -> {
          var existing = findRecordInTx(id).orElseThrow(MessagingNotFoundException::connector);
          requireEndpointOwnershipInTx(existing.summary(), personalEndpoint, callerPersonId);
          db.execute("DELETE FROM connectors WHERE id = ?1", id);
          emitChangedInTx(existing.summary(), now);
          return new Positioned<>(existing, StreamLog.position(db));
        });
  }

  private boolean isActiveChannelMemberInTx(String personId, String channelId) {
    return db.queryOne(
            """
            SELECT 1
            FROM channel_members cm
            JOIN channels ch ON ch.id = cm.channel_id
            WHERE cm.channel_id = ?1
              AND cm.member_id = ?2
              AND cm.left_at IS NULL
              AND ch.archived_at IS NULL""",
            row -> 1,
            channelId,
            personId)
        .isPresent();
  }

  private void requireActiveChannelInTx(String channelId) {
    var active =
        db.queryOne(
                "SELECT 1 FROM channels WHERE id = ?1 AND archived_at IS NULL", row -> 1, channelId)
            .isPresent();
    if (!active) {
      throw MessagingNotFoundException.channel();
    }
  }

  private String resolveAvailableSlugInTx(
      ConnectorScope scope, String channelId, String personId, String desired) {
    var base = ConnectorValidator.requireSlug(desired);
    if (!slugExistsInTx(scope, channelId, personId, base)) {
      return base;
    }
    for (var i = 2; i <= 50; i++) {
      var candidate = base + "-" + i;
      if (candidate.length() <= 64 && !slugExistsInTx(scope, channelId, personId, candidate)) {
        return candidate;
      }
    }
    throw new MessagingConflictException(
        "Connector slug '" + base + "' is already in use in this " + scope.wire() + " scope.");
  }

  private boolean slugExistsInTx(
      ConnectorScope scope, String channelId, String personId, String slug) {
    return switch (scope) {
      case COMPANY ->
          db.queryOne(
                  "SELECT 1 FROM connectors WHERE scope = 'company' AND slug = ?1", row -> 1, slug)
              .isPresent();
      case CHANNEL ->
          db.queryOne(
                  "SELECT 1 FROM connectors WHERE scope = 'channel' AND channel_id = ?1"
                      + " AND slug = ?2",
                  row -> 1,
                  channelId,
                  slug)
              .isPresent();
      case PERSON ->
          db.queryOne(
                  "SELECT 1 FROM connectors WHERE scope = 'person' AND person_id = ?1"
                      + " AND slug = ?2",
                  row -> 1,
                  personId,
                  slug)
              .isPresent();
    };
  }

  /**
   * Finds a connector by id after enforcing strict endpoint ownership rules ({@code /v1/me} vs
   * {@code /v1/connectors}).
   */
  public ConnectorRecord findForEndpoint(
      String id, boolean personalEndpoint, String callerPersonId) {
    Strings.requireNonBlank(id, "Connector id");
    return db.read(
        () -> {
          var existing = findRecordInTx(id).orElseThrow(MessagingNotFoundException::connector);
          requireEndpointOwnershipInTx(existing.summary(), personalEndpoint, callerPersonId);
          return existing;
        });
  }

  /** Records the timestamp of a tool invocation and clears or updates {@code last_error}. */
  public void recordUsed(String id, Instant at, String error) {
    if (Strings.isBlank(id)) {
      return;
    }
    var safeErr = truncateError(error);
    db.transaction(
        () -> {
          db.execute(
              "UPDATE connectors SET last_used_at = ?2, last_error = ?3 WHERE id = ?1",
              id,
              at,
              safeErr);
          return null;
        });
  }

  /**
   * Persists health-check metadata ({@code last_checked_at}, {@code last_error}) and optionally
   * updates {@code config.cached_tools} for {@code custom_mcp} connectors only when the connector's
   * {@code config.url} still matches {@code expectedConfigUrl} (preventing stale tools from
   * attaching across a concurrent URL update).
   */
  public Positioned<ConnectorSummary> recordCheckResult(
      String id,
      boolean ok,
      String error,
      Instant checkedAt,
      String expectedConfigUrl,
      List<Map<String, Object>> discoveredTools,
      boolean alwaysAnnounce) {
    Strings.requireNonBlank(id, "Connector id");
    var safeErr = ok ? null : truncateError(error);
    return db.transaction(
        () -> {
          var existing = findRecordInTx(id).orElseThrow(MessagingNotFoundException::connector);
          var shouldEmit =
              alwaysAnnounce || !ok || !Objects.equals(existing.summary().lastError(), safeErr);
          if (discoveredTools != null
              && existing.summary().provider() == ConnectorProviderKind.CUSTOM_MCP
              && Objects.equals(expectedConfigUrl, existing.summary().config().get("url"))) {
            var nextConfig =
                CustomMcpToolFingerprint.reconcileDiscovery(
                    existing.summary().config(), discoveredTools);
            shouldEmit =
                shouldEmit
                    || CustomMcpToolFingerprint.discoveryChanged(
                        existing.summary().config(), nextConfig);
            db.execute(
                "UPDATE connectors SET config_json = ?2, last_checked_at = ?3, last_error = ?4"
                    + " WHERE id = ?1",
                id,
                YamlUtil.dumpJson(new LinkedHashMap<>(nextConfig)),
                checkedAt,
                safeErr);
          } else {
            db.execute(
                "UPDATE connectors SET last_checked_at = ?2, last_error = ?3 WHERE id = ?1",
                id,
                checkedAt,
                safeErr);
          }
          var updated = findRecordInTx(id).orElseThrow().summary();
          if (shouldEmit) {
            emitChangedInTx(updated, checkedAt);
          }
          return new Positioned<>(updated, StreamLog.position(db));
        });
  }

  private static String truncateError(String error) {
    if (Strings.isBlank(error)) {
      return null;
    }
    var trimmed = error.strip();
    return trimmed.length() > 500 ? trimmed.substring(0, 500) : trimmed;
  }

  private static Instant monotonicWriteAt(Instant previous, Instant now) {
    var nowMs = now.truncatedTo(ChronoUnit.MILLIS);
    return nowMs.isAfter(previous) ? nowMs : previous.plusMillis(1);
  }

  private void requireEndpointOwnershipInTx(
      ConnectorSummary existing, boolean personalEndpoint, String callerPersonId) {
    if (personalEndpoint) {
      if (existing.scope() != ConnectorScope.PERSON
          || !Objects.equals(existing.personId(), callerPersonId)) {
        throw MessagingNotFoundException.connector();
      }
    } else {
      if (existing.scope() == ConnectorScope.PERSON) {
        throw MessagingNotFoundException.connector();
      }
      if (existing.scope() == ConnectorScope.CHANNEL
          && callerPersonId != null
          && !isActiveChannelMemberInTx(callerPersonId, existing.channelId())) {
        throw MessagingNotFoundException.connector();
      }
    }
  }

  private void emitChangedInTx(ConnectorSummary connector, Instant at) {
    var audience =
        switch (connector.scope()) {
          case COMPANY -> StreamLog.Audience.company();
          case CHANNEL -> StreamLog.Audience.channel(connector.channelId());
          case PERSON -> StreamLog.Audience.personOnly(connector.personId());
        };
    StreamLog.foundationChanged(db, audience, "connector", connector.id(), at);
  }

  private Optional<ConnectorRecord> findRecordInTx(String id) {
    return db.queryOne(
        "SELECT " + COLS + " FROM connectors c WHERE c.id = ?1",
        row -> ConnectorCodec.mapRecord(row, secrets),
        id);
  }
}
