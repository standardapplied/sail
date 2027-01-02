/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.SlugSuggestions;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.ProjectDefinition.Section;
import ai.singlr.sail.config.ProjectDefinitionJson;
import java.time.Instant;
import java.time.InstantSource;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * First-class named, shareable sandbox Templates ({@code templates} paired with {@code projects}),
 * allowing N channels and per-thread overrides to share one versioned blueprint.
 */
public final class TemplateStore {

  /**
   * Max length of a newly created template slug so {@code <slug>-t-<8hex>} fits Incus's 63-char
   * limit.
   */
  public static final int MAX_SLUG_LENGTH = 52;

  private static final String TEMPLATE_SLUG_REMEDY =
      "Use 1 to "
          + MAX_SLUG_LENGTH
          + " lowercase letters, digits, and hyphens starting with a letter or digit (not"
          + " ending in '--tmpl' or named '"
          + DefaultCompanyTemplate.PROJECT
          + "').";

  public record Record(
      String slug,
      String name,
      String description,
      boolean isDefault,
      String templateCurrent,
      ProjectStore.ProjectRow project,
      ProjectDefinition definition,
      List<String> channelIds,
      Instant createdAt,
      Instant updatedAt) {}

  private static final String SELECT_SQL =
      """
      SELECT p.name,
             tp.name,
             COALESCE(tp.description, ''),
             COALESCE(tp.is_default, 0),
             COALESCE(tp.template_current,
                      CASE WHEN dt.id = 1 AND dt.project = p.name THEN dt.template_current END),
             p.definition, p.created_by, p.created_at, p.updated_by, p.updated_at,
             COALESCE(tp.created_at, p.created_at),
             COALESCE(tp.updated_at, p.updated_at)
      FROM projects p
      LEFT JOIN templates tp ON tp.slug = p.name
      LEFT JOIN default_template dt ON dt.id = 1 AND dt.project = p.name""";

  private static final String UPSERT_META_SQL =
      """
      INSERT INTO templates (slug, name, description, is_default, template_current, created_at, updated_at)
      VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
      ON CONFLICT (slug) DO UPDATE SET
          name = excluded.name,
          description = excluded.description,
          is_default = excluded.is_default,
          updated_at = excluded.updated_at""";

  final Sqlite db;
  final StreamLog streamLog;
  private final ProjectStore projects;
  private final MessagingAccess access;
  private final InstantSource clock;

  public TemplateStore(Sqlite db, StreamLog streamLog, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    this.projects = new ProjectStore(db);
    this.access = new MessagingAccess(db);
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /** Lists all named templates ordered default-first, then slug ascending. */
  public Positioned<List<Record>> list() {
    return db.read(
        () -> {
          var channelsByProject = channelsByProject();
          var rows =
              db.query(
                  SELECT_SQL + " ORDER BY COALESCE(tp.is_default, 0) DESC, p.name ASC",
                  row -> map(row, channelsByProject));
          return new Positioned<>(rows, streamLog.position());
        });
  }

  /** Finds a single named template by slug. */
  public Positioned<Optional<Record>> find(String slug) {
    requireSlug(slug);
    return db.read(
        () -> {
          var channelsByProject = channelsByProject();
          var row =
              db.queryOne(
                  SELECT_SQL + " WHERE p.name = ?1", r -> map(r, channelsByProject), slug.trim());
          return new Positioned<>(row, streamLog.position());
        });
  }

  /** Whether a template with slug {@code slug} exists in the catalog. */
  public boolean exists(String slug) {
    return slug != null && !slug.isBlank() && db.read(() -> projects.findByName(slug).isPresent());
  }

  /** Creates a new named template and announces {@code foundations.changed} ({@code template}). */
  public Positioned<Record> create(
      String rawSlug,
      String rawName,
      String rawDescription,
      EnvironmentStore.Change initial,
      boolean makeDefault) {
    var slug = requireValidSlug(rawSlug);
    var name = cleanName(rawName, slug);
    var description = cleanDescription(rawDescription);
    if (makeDefault) {
      TemplateViews.requireAdmin();
    }
    TemplateViews.requireCanCreate(slug);
    return db.transaction(
        () -> {
          if (projects.findByName(slug).isPresent()) {
            var remedy =
                SlugSuggestions.tryFree(
                    slug, MAX_SLUG_LENGTH, candidate -> projects.findByName(candidate).isPresent());
            throw new MessagingConflictException(
                "Template '" + slug + "' already exists.", "slug", remedy);
          }
          var base =
              new ProjectDefinition(
                  slug,
                  null,
                  null,
                  null,
                  null,
                  null,
                  null,
                  null,
                  null,
                  ProjectDefinition.Agent.created(
                      EnvironmentObjects.CHATTING.getFirst(), EnvironmentObjects.CHATTING));
          var def = initial == null ? base : EnvironmentChanges.applied(base, initial);
          projects.create(def);
          var now = clock.instant();
          if (makeDefault) {
            clearOtherDefaults(slug, now);
          }
          db.execute(UPSERT_META_SQL, slug, name, description, makeDefault ? 1 : 0, null, now, now);
          if (makeDefault) {
            syncDefaultTable(slug, now);
          }
          announceChanged(slug, now);
          return new Positioned<>(findInTx(slug).orElseThrow(), streamLog.position());
        });
  }

  /**
   * Updates an existing named template's metadata, repositories/size, and/or default status,
   * returning the updated record and whether its container resource size changed.
   */
  public record Updated(Record template, boolean resized, long seq) {}

  public Updated update(
      String rawSlug,
      String rawName,
      String rawDescription,
      EnvironmentStore.Change change,
      Boolean makeDefault,
      String ifMatch,
      EnvironmentStore.Facts facts) {
    requireSlug(rawSlug);
    TemplateViews.requireCanConfigureAny();
    if (makeDefault != null) {
      TemplateViews.requireAdmin();
    }
    var slug = rawSlug.trim();
    return db.transaction(
        () -> {
          var existing =
              findInTx(slug).orElseThrow(() -> MessagingNotFoundException.template(slug));
          TemplateViews.requireConfigures(existing.project());
          if (ifMatch != null && !EnvironmentObjects.tagOf(existing.definition()).equals(ifMatch)) {
            throw new EnvironmentStore.Stale("Template '" + slug + "' changed since you read it.");
          }
          var nextName = rawName != null ? cleanName(rawName, slug) : existing.name();
          var nextDesc =
              rawDescription != null ? cleanDescription(rawDescription) : existing.description();
          if (existing.isDefault() && Boolean.FALSE.equals(makeDefault)) {
            throw new MessagingConflictException(
                "Cannot unset the default template directly; set another template as default"
                    + " instead.");
          }
          var nextDefault = makeDefault != null ? makeDefault : existing.isDefault();
          var resized = false;
          if (change != null && (change.repositories() != null || change.computer() != null)) {
            var held = existing.definition();
            var nextDef = EnvironmentChanges.applied(held, change);
            if (!nextDef.equals(held)) {
              var values = new LinkedHashMap<Section, String>();
              if (change.repositories() != null) {
                values.put(Section.REPOS, ProjectDefinitionJson.section(nextDef, Section.REPOS));
              }
              resized = !Objects.equals(held.resources(), nextDef.resources());
              if (resized) {
                values.put(
                    Section.RESOURCES, ProjectDefinitionJson.section(nextDef, Section.RESOURCES));
              }
              projects.writeSections(slug, values, Map.of());
              if (resized && facts != null) {
                facts.resizes(slug, held.resources());
              }
            }
          }
          var now = clock.instant();
          if (nextDefault && !existing.isDefault()) {
            clearOtherDefaults(slug, now);
          }
          db.execute(
              UPSERT_META_SQL,
              slug,
              nextName,
              nextDesc,
              nextDefault ? 1 : 0,
              existing.templateCurrent(),
              existing.createdAt(),
              now);
          if (nextDefault) {
            syncDefaultTable(slug, now);
          }
          announceChanged(slug, now);
          return new Updated(findInTx(slug).orElseThrow(), resized, streamLog.position());
        });
  }

  /**
   * Deletes a custom named template (refuses default template or templates still bound to
   * channels).
   */
  public Positioned<Boolean> delete(String rawSlug, String personId) {
    requireSlug(rawSlug);
    TemplateViews.requireCanConfigureAny();
    var slug = rawSlug.trim();
    return db.transaction(
        () -> {
          var existing =
              findInTx(slug).orElseThrow(() -> MessagingNotFoundException.template(slug));
          TemplateViews.requireConfigures(existing.project());
          if (existing.isDefault() || DefaultCompanyTemplate.PROJECT.equals(slug)) {
            throw new MessagingConflictException("The default company template cannot be deleted.");
          }
          if (!existing.channelIds().isEmpty()) {
            throw new MessagingConflictException(
                TemplateViews.assignedChannelsRefusal(db, slug, existing.channelIds(), personId));
          }
          var liveComputers =
              db.queryOne(
                      "SELECT COUNT(*) FROM thread_computers WHERE project = ?1 AND state <> 'gone'",
                      row -> row.integer(0),
                      slug)
                  .orElse(0L);
          if (liveComputers > 0) {
            throw new MessagingConflictException(
                "Template '"
                    + slug
                    + "' still backs "
                    + liveComputers
                    + (liveComputers == 1 ? " active sandbox" : " active sandboxes")
                    + "; delete those sandboxes first.");
          }
          var referencedThreads =
              db.queryOne(
                      "SELECT COUNT(*) FROM threads WHERE template = ?1 AND template IS NOT NULL",
                      row -> row.integer(0),
                      slug)
                  .orElse(0L);
          if (referencedThreads > 0) {
            throw new MessagingConflictException(
                "Template '"
                    + slug
                    + "' is referenced by "
                    + referencedThreads
                    + (referencedThreads == 1 ? " thread" : " threads")
                    + "; cannot delete a template still selected on threads.");
          }
          db.execute("DELETE FROM template_edits WHERE project = ?1", slug);
          projects.eraseRow(slug);
          announceChanged(slug, clock.instant());
          return new Positioned<>(true, streamLog.position());
        });
  }

  /** Result of assigning or detaching a channel's named template. */
  public record ChannelAssignment(Optional<Record> template, boolean changed) {}

  /**
   * Assigns channel {@code channelId} to named template {@code slug} (or detaches it back to the
   * company default template when {@code slug} is null). Multiple channels may share one template.
   */
  public Positioned<ChannelAssignment> assignChannel(
      String personId, String channelId, String slug) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    return db.transaction(
        () -> {
          access.requireChannelMember(personId, channelId);
          TemplateViews.requireCanConfigureAny();
          var beforeAgents = ChannelAgents.offered(db, channelId);
          var now = clock.instant();
          var currentProject =
              db.queryOne(
                      "SELECT project FROM channel_environments WHERE channel_id = ?1",
                      row -> row.text(0),
                      channelId)
                  .orElse(null);
          if (slug == null) {
            if (currentProject == null) {
              return new Positioned<>(
                  new ChannelAssignment(Optional.empty(), false), streamLog.position());
            }
            projects.findByName(currentProject).ifPresent(TemplateViews::requireConfigures);
            db.execute("DELETE FROM channel_environments WHERE channel_id = ?1", channelId);
            db.execute(
                "UPDATE template_edits SET channel_id = NULL"
                    + " WHERE project = ?1 AND channel_id = ?2",
                currentProject,
                channelId);
            var afterAgents = ChannelAgents.offered(db, channelId);
            ChannelAgents.announceOfferChanged(
                db, StreamLog.Audience.channel(channelId), beforeAgents, afterAgents, now);
            announceChanged(currentProject, now);
            return new Positioned<>(
                new ChannelAssignment(Optional.empty(), true), streamLog.position());
          }
          var target = findInTx(slug).orElseThrow(() -> MessagingNotFoundException.template(slug));
          TemplateViews.requireConfigures(target.project());
          if (slug.equals(currentProject)) {
            return new Positioned<>(
                new ChannelAssignment(Optional.of(target), false), streamLog.position());
          }
          if (currentProject != null) {
            projects.findByName(currentProject).ifPresent(TemplateViews::requireConfigures);
            db.execute(
                "UPDATE template_edits SET channel_id = NULL"
                    + " WHERE project = ?1 AND channel_id = ?2",
                currentProject,
                channelId);
          }
          db.execute(
              """
              INSERT INTO channel_environments (channel_id, project, shown_seq, template_current)
              VALUES (?1, ?2, 0, ?3)
              ON CONFLICT (channel_id) DO UPDATE SET
                  project = excluded.project,
                  shown = NULL,
                  shown_seq = 0,
                  template_current = excluded.template_current""",
              channelId,
              slug,
              target.templateCurrent());
          var afterAgents = EnvironmentObjects.offeredBy(target.definition());
          ChannelAgents.announceOfferChanged(
              db, StreamLog.Audience.channel(channelId), beforeAgents, afterAgents, now);
          if (currentProject != null) {
            announceChanged(currentProject, now);
          }
          announceChanged(slug, now);
          return new Positioned<>(
              new ChannelAssignment(Optional.of(findInTx(slug).orElseThrow()), true),
              streamLog.position());
        });
  }

  /** Every channel currently assigned to template {@code slug}. */
  public List<String> channelsOf(String slug) {
    return db.read(
        () ->
            db.query(
                "SELECT channel_id FROM channel_environments WHERE project = ?1 ORDER BY channel_id",
                row -> row.text(0),
                slug));
  }

  /** Current stream log position. */
  public long position() {
    return streamLog.position();
  }

  /**
   * Syncs current template version for named template {@code slug} and notifies sandboxes; returns
   * whether the stored version moved.
   */
  public boolean syncCurrent(String slug, String version) {
    return db.transaction(
        () -> TemplateCurrent.storeForProject(db, streamLog, slug, version, clock.instant()));
  }

  List<Record> listInTx() {
    var channelsByProject = channelsByProject();
    return db.query(
        SELECT_SQL + " ORDER BY COALESCE(tp.is_default, 0) DESC, p.name ASC",
        row -> map(row, channelsByProject));
  }

  Optional<Record> findInTx(String slug) {
    var channelsByProject = channelsByProject();
    return db.queryOne(SELECT_SQL + " WHERE p.name = ?1", r -> map(r, channelsByProject), slug);
  }

  private Map<String, List<String>> channelsByProject() {
    var grouped = new LinkedHashMap<String, List<String>>();
    db.query(
            "SELECT project, channel_id FROM channel_environments ORDER BY project, channel_id",
            row -> Map.entry(row.text(0), row.text(1)))
        .forEach(
            entry ->
                grouped
                    .computeIfAbsent(entry.getKey(), ignored -> new java.util.ArrayList<>())
                    .add(entry.getValue()));
    return grouped;
  }

  private static Record map(Sqlite.Row row, Map<String, List<String>> channelsByProject) {
    var slug = row.text(0);
    var projectRow =
        new ProjectStore.ProjectRow(
            slug, row.text(5), row.text(6), row.instant(7), row.text(8), row.instant(9));
    return new Record(
        slug,
        TemplateViews.displayName(slug, row.text(1)),
        row.text(2),
        row.integer(3) != 0,
        row.text(4),
        projectRow,
        projectRow.definition(),
        List.copyOf(channelsByProject.getOrDefault(slug, List.of())),
        row.instant(10),
        row.instant(11));
  }

  private void clearOtherDefaults(String keepSlug, Instant now) {
    var previous =
        db.query(
            "SELECT slug FROM templates WHERE is_default = 1 AND slug <> ?1",
            row -> row.text(0),
            keepSlug);
    db.execute(
        "UPDATE templates SET is_default = 0, updated_at = ?2 WHERE is_default = 1 AND slug <> ?1",
        keepSlug,
        now);
    for (var prev : previous) {
      announceChanged(prev, now);
    }
  }

  private void syncDefaultTable(String slug, Instant now) {
    var previousProject =
        db.queryOne("SELECT project FROM default_template WHERE id = 1", row -> row.text(0))
            .orElse(null);
    var beforeAgents =
        previousProject == null
            ? List.<String>of()
            : ChannelAgents.offeredForProject(db, previousProject);
    var resolvedCurrent =
        db.queryOne(
                """
                SELECT COALESCE(
                    (SELECT template_current FROM templates WHERE slug = ?1),
                    (SELECT template_current FROM channel_environments WHERE project = ?1 LIMIT 1),
                    (SELECT template_current FROM default_template WHERE id = 1 AND project = ?1))""",
                row -> Optional.ofNullable(row.text(0)),
                slug)
            .flatMap(v -> v)
            .orElse(null);
    db.execute(
        """
        INSERT INTO default_template (id, project, template_current) VALUES (1, ?1, ?2)
        ON CONFLICT (id) DO UPDATE SET project = excluded.project,
            template_current = excluded.template_current""",
        slug,
        resolvedCurrent);
    if (!slug.equals(previousProject) && DefaultCompanyTemplate.hasUnlinkedChannel(db)) {
      var afterAgents = ChannelAgents.offeredForProject(db, slug);
      ChannelAgents.announceOfferChanged(
          db, StreamLog.Audience.company(), beforeAgents, afterAgents, now);
    }
  }

  /** Announces a standalone template progress transition to company subscribers (AQ1). */
  public void announceProgress(String slug) {
    db.transaction(() -> announceChanged(slug, clock.instant()));
  }

  private void announceChanged(String slug, Instant at) {
    streamLog.append(
        StreamLog.Audience.company(),
        StreamLog.EventType.FOUNDATIONS_CHANGED,
        Map.of("kind", "template", "id", slug),
        at);
  }

  private static String requireValidSlug(String rawSlug) {
    if (rawSlug == null || rawSlug.isBlank()) {
      throw FieldsRefused.of("slug", "Template slug must not be blank.", TEMPLATE_SLUG_REMEDY);
    }
    var slug = rawSlug.trim();
    if (slug.length() > MAX_SLUG_LENGTH) {
      throw FieldsRefused.of(
          "slug",
          "Template slug must be at most " + MAX_SLUG_LENGTH + " characters.",
          TEMPLATE_SLUG_REMEDY);
    }
    if (!slug.matches("[a-z0-9][a-z0-9-]*")) {
      throw FieldsRefused.of(
          "slug",
          "Invalid template slug '"
              + slug
              + "'. Must match [a-z0-9][a-z0-9-]*, max "
              + MAX_SLUG_LENGTH
              + " characters.",
          TEMPLATE_SLUG_REMEDY);
    }
    if (slug.endsWith("--tmpl")) {
      throw FieldsRefused.of(
          "slug", "Template slug '" + slug + "' cannot end with '--tmpl'.", TEMPLATE_SLUG_REMEDY);
    }
    if (DefaultCompanyTemplate.PROJECT.equals(slug)) {
      throw FieldsRefused.of(
          "slug",
          "Template slug '"
              + DefaultCompanyTemplate.PROJECT
              + "' is reserved for Sail's default company template.",
          TEMPLATE_SLUG_REMEDY);
    }
    return slug;
  }

  private static String cleanName(String rawName, String fallbackSlug) {
    if (rawName == null || rawName.isBlank()) {
      return fallbackSlug;
    }
    var trimmed = rawName.trim();
    if (trimmed.length() > 120) {
      throw FieldsRefused.of(
          "name",
          "Template name must be at most 120 characters.",
          "Keep name to at most 120 characters.");
    }
    return trimmed;
  }

  private static String cleanDescription(String rawDescription) {
    if (rawDescription == null) {
      return "";
    }
    var trimmed = rawDescription.trim();
    if (trimmed.length() > 1000) {
      throw FieldsRefused.of(
          "description",
          "Template description must be at most 1000 characters.",
          "Keep description to at most 1,000 characters.");
    }
    return trimmed;
  }

  private static void requireSlug(String value) {
    if (value == null || value.isBlank()) {
      throw FieldsRefused.of("slug", "Template slug must not be blank.", TEMPLATE_SLUG_REMEDY);
    }
  }

  static void ensureMetadataInTx(Sqlite db, String slug, Instant at) {
    db.execute(
        """
        INSERT OR IGNORE INTO templates
            (slug, name, description, is_default, template_current, created_at, updated_at)
        VALUES (?1, ?1, '', ?2, NULL, ?3, ?3)""",
        slug,
        DefaultCompanyTemplate.PROJECT.equals(slug) ? 1 : 0,
        at == null ? Instant.now() : at);
  }
}
