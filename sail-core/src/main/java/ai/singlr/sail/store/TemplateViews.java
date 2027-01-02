/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.Resource;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.identity.Actor;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;

/**
 * Renders named sandbox templates ({@link TemplateStore.Record}) for wire responses and coordinates
 * atomic channel-template assignment with {@link EnvironmentStore}.
 */
public final class TemplateViews {

  private final TemplateStore store;
  private final Sqlite db;
  private final StreamLog streamLog;

  public TemplateViews(TemplateStore store) {
    this.store = Objects.requireNonNull(store, "store");
    this.db = store.db;
    this.streamLog = store.streamLog;
  }

  /** Renders {@code rec} as a first-class named template JSON object for {@code personId}. */
  public Map<String, Object> render(
      TemplateStore.Record rec, String personId, EnvironmentStore.Facts facts) {
    return db.read(() -> renderInTx(rec, personId, memberChannelsInTx(personId), facts));
  }

  /**
   * Lists all named templates readable by the current actor, with channels filtered by membership.
   */
  public Positioned<List<Map<String, Object>>> listRendered(
      String personId, EnvironmentStore.Facts facts) {
    return db.read(
        () -> {
          var memberChannels = memberChannelsInTx(personId);
          var rendered =
              store.listInTx().stream()
                  .filter(TemplateViews::canRead)
                  .map(rec -> renderInTx(rec, personId, memberChannels, facts))
                  .toList();
          return new Positioned<>(rendered, streamLog.position());
        });
  }

  /** Reads and renders a single named template by slug if readable by the current actor. */
  public Positioned<Map<String, Object>> readRendered(
      String personId, String slug, EnvironmentStore.Facts facts) {
    Strings.requireNonBlank(slug, "Template slug");
    var clean = slug.trim();
    return db.read(
        () -> {
          var rec =
              store
                  .findInTx(clean)
                  .filter(TemplateViews::canRead)
                  .orElseThrow(() -> MessagingNotFoundException.template(clean));
          return new Positioned<>(
              renderInTx(rec, personId, memberChannelsInTx(personId), facts), streamLog.position());
        });
  }

  /** Assigned template slug and display name for a channel. */
  public record TemplateRef(String slug, String name) {}

  /**
   * Resolves a template's display name, falling back to {@code slug} whenever stored metadata is
   * absent or whitespace-only (consistent across catalog listing, setup, and channel assignment).
   */
  public static String displayName(String slug, String rawName) {
    return rawName == null || rawName.isBlank() ? slug : rawName;
  }

  /**
   * Named template slug and display name assigned to {@code channelId}, if linked to a project in
   * {@code channel_environments}. Callers must verify active channel membership before invoking
   * this lookup.
   */
  public static Optional<TemplateRef> templateForChannel(Sqlite db, String channelId) {
    Objects.requireNonNull(db, "db");
    Strings.requireNonBlank(channelId, "channelId");
    return db.read(
        () ->
            db.queryOne(
                "SELECT p.name, t.name"
                    + " FROM channel_environments ce"
                    + " JOIN projects p ON p.name = ce.project"
                    + " LEFT JOIN templates t ON t.slug = p.name"
                    + " WHERE ce.channel_id = ?1",
                row -> {
                  var slug = row.text(0);
                  return new TemplateRef(slug, displayName(slug, row.text(1)));
                },
                channelId));
  }

  /**
   * Writes {@code template} and {@code template_name} into {@code body} when a template is
   * assigned, omitting both keys otherwise.
   */
  public static void putChannelTemplate(Map<String, Object> body, Optional<TemplateRef> template) {
    template.ifPresent(
        ref -> {
          body.put("template", ref.slug());
          body.put("template_name", ref.name());
        });
  }

  /**
   * Atomically assigns {@code slug} (or detaches when {@code slug} is null) as channel {@code
   * channelId}'s named template, emits {@code environment.changed} when changed, and returns the
   * resulting channel-template payload and cursor from the same SQLite write transaction.
   */
  public static Positioned<Map<String, Object>> assignChannelTemplate(
      TemplateStore templates,
      EnvironmentStore environments,
      String personId,
      String channelId,
      String slug,
      EnvironmentStore.Facts facts) {
    Objects.requireNonNull(templates, "templates");
    Objects.requireNonNull(environments, "environments");
    Objects.requireNonNull(facts, "facts");
    return templates.db.transaction(
        () -> {
          var assigned = templates.assignChannel(personId, channelId, slug);
          if (assigned.value().changed() && !environments.retell(channelId, facts, true, true)) {
            environments.tellUnlinked(channelId, facts);
          }
          var env = environments.read(personId, channelId, facts);
          var template =
              assigned.value().template().map(rec -> new TemplateRef(rec.slug(), rec.name()));
          var body = new LinkedHashMap<String, Object>();
          body.put("channel_id", channelId);
          putChannelTemplate(body, template);
          body.put("environment", env.value());
          return new Positioned<>(body, env.seq());
        });
  }

  static void requireAdmin() {
    if (!(Access.decide(Actor.current(), Action.MANAGE_PEOPLE, Resources.people())
        instanceof Decision.Allowed)) {
      throw new MessagingRefusedException("Only an admin can change the default company template.");
    }
  }

  static void requireCanConfigureAny() {
    if (Access.atAll(Actor.current(), Action.CONFIGURE, Resource.Kind.PROJECT).isPresent()) {
      throw new MessagingRefusedException(
          "Only an admin or someone who may configure templates can change them.");
    }
  }

  static void requireCanCreate(String slug) {
    if (!(Access.decide(
            Actor.current(), Action.CONFIGURE, Resources.project(slug, Actor.current().handle()))
        instanceof Decision.Allowed)) {
      throw new MessagingRefusedException(
          "Only people who may configure templates can create templates.");
    }
  }

  static void requireConfigures(ProjectStore.ProjectRow row) {
    var decision =
        Access.decide(
            Actor.current(), Action.CONFIGURE, Resources.project(row.name(), row.createdBy()));
    if (decision instanceof Decision.NotFound) {
      throw MessagingNotFoundException.template(row.name());
    }
    if (!(decision instanceof Decision.Allowed)) {
      throw new MessagingRefusedException(
          "Only an admin or someone who may configure this template can change it.");
    }
  }

  /**
   * Whether the bound actor may read template/project {@code slug}'s definition ({@link
   * Action#READ_DEFINITION}), matching {@code GET /v1/templates/{slug}}.
   */
  public static boolean canReadProject(Sqlite db, String slug) {
    Objects.requireNonNull(db, "db");
    if (Strings.isBlank(slug)) {
      return false;
    }
    return db.read(
        () ->
            db.queryOne(
                    "SELECT name, created_by FROM projects WHERE name = ?1",
                    row -> Resources.project(row.text(0), row.text(1)),
                    slug)
                .filter(
                    res ->
                        Access.decide(Actor.current(), Action.READ_DEFINITION, res)
                            instanceof Decision.Allowed)
                .isPresent());
  }

  /**
   * Resolved effective template for a new thread in a channel (or explicit per-thread override):
   * {@code fromChannel} is {@code true} strictly when no explicit per-thread override was given
   * (AR1).
   */
  public record ResolvedTemplate(String project, String templateCurrent, boolean fromChannel) {}

  private static final String RESOLVE_TEMPLATE_SQL =
      """
      SELECT COALESCE(?2, e.project, dt.project),
             COALESCE(
                 tp.template_current,
                 CASE WHEN ?2 IS NULL THEN e.template_current END,
                 CASE WHEN ?2 IS NULL AND e.channel_id IS NULL THEN dt.template_current END),
             CASE WHEN ?2 IS NULL THEN 1 ELSE 0 END
      FROM (SELECT 1) _
      LEFT JOIN channel_environments e ON e.channel_id = ?1
      LEFT JOIN default_template dt ON dt.id = 1 AND e.channel_id IS NULL
      LEFT JOIN templates tp ON tp.slug = COALESCE(?2, e.project, dt.project)""";

  /**
   * Resolves the effective template for a new thread in {@code channelId} with optional explicit
   * {@code explicitTemplate} override (empty when caller {@code personId} is not an active member
   * of an active channel).
   */
  public static Optional<ResolvedTemplate> resolveChannelTemplate(
      Sqlite db, String personId, String channelId, String explicitTemplate) {
    return db.read(
        () -> {
          var member =
              db.queryOne(
                  "SELECT 1 FROM channels c"
                      + " JOIN channel_members m ON m.channel_id = c.id"
                      + "   AND m.member_id = ?2 AND m.left_at IS NULL"
                      + " WHERE c.id = ?1 AND c.archived_at IS NULL",
                  row -> row.integer(0),
                  channelId,
                  personId);
          if (member.isEmpty()) {
            return Optional.empty();
          }
          if (explicitTemplate != null && !canReadProject(db, explicitTemplate)) {
            throw MessagingNotFoundException.template(explicitTemplate)
                .withField("template", "Choose a template you can access from Templates.");
          }
          return Optional.of(
              db.queryOne(
                      RESOLVE_TEMPLATE_SQL,
                      row -> new ResolvedTemplate(row.text(0), row.text(1), row.integer(2) != 0),
                      channelId,
                      explicitTemplate)
                  .orElse(new ResolvedTemplate(null, null, explicitTemplate == null)));
        });
  }

  /**
   * Computes a deterministic fingerprint of a standalone template's rendered build/edit/resize
   * state for deduplicated {@code foundations.changed} progress notifications (AQ1).
   */
  public static String standaloneFingerprint(
      TemplateStore templates, Sqlite db, String slug, EnvironmentStore.Facts facts) {
    return db.read(
        () ->
            templates
                .findInTx(slug)
                .map(
                    rec -> {
                      var edit = TemplateEdits.find(db, slug);
                      var env =
                          EnvironmentObjects.environment(
                              null,
                              slug,
                              rec.project(),
                              rec.definition(),
                              facts,
                              edit,
                              Optional.empty(),
                              handles -> Map.of());
                      return EnvironmentObjects.fingerprint(env);
                    })
                .orElse(null));
  }

  static String assignedChannelsRefusal(
      Sqlite db, String slug, List<String> channelIds, String personId) {
    var total = channelIds.size();
    var hidden = 0;
    if (personId != null) {
      var mine = memberChannelsInTx(db, personId);
      for (var ch : channelIds) {
        if (!mine.contains(ch)) {
          hidden++;
        }
      }
    }
    if (hidden == 0) {
      return "Template '"
          + slug
          + "' is assigned to "
          + total
          + (total == 1 ? " channel" : " channels")
          + "; reassign or detach those channels first.";
    }
    if (hidden == total) {
      return "Template '"
          + slug
          + "' is assigned to "
          + hidden
          + (hidden == 1 ? " channel" : " channels")
          + " you are not a member of; ask a member to reassign or detach it first.";
    }
    return "Template '"
        + slug
        + "' is assigned to "
        + total
        + " channels ("
        + hidden
        + " you are not a member of); reassign or detach those channels first.";
  }

  private static boolean canRead(TemplateStore.Record rec) {
    var resource = Resources.project(rec.project().name(), rec.project().createdBy());
    return Access.decide(Actor.current(), Action.READ_DEFINITION, resource)
        instanceof Decision.Allowed;
  }

  private Set<String> memberChannelsInTx(String personId) {
    return memberChannelsInTx(db, personId);
  }

  private static Set<String> memberChannelsInTx(Sqlite db, String personId) {
    return Set.copyOf(
        db.query(
            "SELECT channel_id FROM channel_members WHERE member_id = ?1 AND left_at IS NULL",
            row -> row.text(0),
            personId));
  }

  private Map<String, Object> renderInTx(
      TemplateStore.Record rec,
      String personId,
      Set<String> memberChannels,
      EnvironmentStore.Facts facts) {
    var edit = TemplateEdits.find(db, rec.slug());
    var resource = Resources.project(rec.project().name(), rec.project().createdBy());
    var mayChange =
        Access.decide(Actor.current(), Action.CONFIGURE, resource) instanceof Decision.Allowed;
    var mayTemplate =
        Access.decide(Actor.current(), Action.BUILD_TEMPLATE, resource) instanceof Decision.Allowed;
    var visibleChannels = rec.channelIds().stream().filter(memberChannels::contains).toList();
    var hiddenChannels = rec.channelIds().size() - visibleChannels.size();
    var scopedRec =
        new TemplateStore.Record(
            rec.slug(),
            rec.name(),
            rec.description(),
            rec.isDefault(),
            rec.templateCurrent(),
            rec.project(),
            rec.definition(),
            visibleChannels,
            rec.createdAt(),
            rec.updatedAt());
    var mine =
        facts.sizing(rec.slug()).map(EnvironmentStore.Sizing::failed).orElse(List.of()).stream()
            .filter(
                unsized ->
                    db.queryOne(
                            """
                            SELECT 1 FROM thread_computers h JOIN threads t ON t.id = h.thread_id
                            WHERE h.project = ?1 AND h.workspace = ?2 AND h.shared = 0 AND t.owner_id = ?3""",
                            row -> 1,
                            rec.slug(),
                            unsized.workspace(),
                            personId)
                        .isPresent())
            .toList();
    return EnvironmentObjects.namedTemplate(
        scopedRec, facts, edit, mayChange, mayTemplate, mine, this::ids, hiddenChannels);
  }

  private Map<String, String> ids(Set<String> handles) {
    if (handles.isEmpty()) {
      return Map.of();
    }
    var marks = String.join(", ", handles.stream().map(handle -> "?").toList());
    var found = new LinkedHashMap<String, String>();
    db.query(
            "SELECT handle, id FROM fdes WHERE handle IN (" + marks + ")",
            row -> Map.entry(row.text(0), row.text(1)),
            handles.toArray())
        .forEach(entry -> found.put(entry.getKey(), entry.getValue()));
    return found;
  }
}
