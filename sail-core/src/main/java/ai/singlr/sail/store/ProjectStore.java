/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.AccessRefused;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.Refusal;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.access.SystemOnly;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.ProjectDefinition.Section;
import ai.singlr.sail.config.ProjectDefinitionJson;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.identity.Actor;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;

/**
 * Project-definition catalog on SQLite. Each project's {@link ProjectDefinition} is stored as its
 * JSON document ({@link ProjectDefinitionJson}), keyed by name, alongside the attribution columns
 * the board lists on. Every definition is checked whole before it is held, and every mutation is
 * decided by {@link Access} for the bound {@link Actor}.
 */
public final class ProjectStore {

  private final Sqlite db;

  public ProjectStore(Sqlite db) {
    this.db = db;
  }

  /**
   * A catalogued project: its definition's JSON {@code document} and who made and last changed it.
   */
  public record ProjectRow(
      String name,
      String document,
      String createdBy,
      Instant createdAt,
      String updatedBy,
      Instant updatedAt) {

    /** The definition the row holds, read whole; a row that holds none readable is refused. */
    public ProjectDefinition definition() {
      return ProjectDefinitionJson.read(document);
    }
  }

  /**
   * A create or rename refused because a project by that name is already catalogued: the one
   * sentence every door that refuses a taken name says.
   */
  public static final class NameTaken extends IllegalStateException {
    public NameTaken(String name) {
      super("A project named " + name + " already exists.");
    }
  }

  /** A section write refused because the section is no longer the one its writer last read. */
  public static final class StaleSection extends RuntimeException {
    StaleSection(String name, Section section) {
      super(
          "The "
              + section.key()
              + " section of project '"
              + name
              + "' changed since it was read. Read it again, then write it.");
    }
  }

  /**
   * Inserts the project or replaces its definition as the bound {@link Actor}, preserving the
   * original {@code created_by}/{@code created_at}. The definition is checked whole first.
   */
  public void upsert(ProjectDefinition definition) {
    requireWritable(definition.name());
    var validated = ProjectDefinitionJson.validated(definition).requireNoUserInAddresses();
    var document = ProjectDefinitionJson.write(validated);
    db.transaction(
        () -> {
          admit(definition.name(), false);
          var beforeAgents =
              findByName(definition.name())
                  .map(row -> ChannelAgents.safeOffered(row.document()))
                  .orElse(List.of());
          var now = DateTimeUtils.now();
          writeRow(definition.name(), document, author(), null, null, now);
          announceAgentOfferChanged(
              definition.name(), beforeAgents, EnvironmentObjects.offeredBy(validated), now);
        });
  }

  /**
   * Creates the project {@code definition} names as the bound {@link Actor}; refused when one by
   * that name is already catalogued.
   */
  public ProjectRow create(ProjectDefinition definition) {
    var name =
        FieldsRefused.naming("name", () -> NameValidator.requireNewProjectName(definition.name()));
    var document =
        ProjectDefinitionJson.write(
            ProjectDefinitionJson.validated(definition).requireNoUserInAddresses());
    return db.transaction(
        () -> {
          admit(name, false);
          if (findByName(name).isPresent()) {
            throw new NameTaken(name);
          }
          writeRow(name, document, author(), null, null, DateTimeUtils.now());
          return findByName(name).orElseThrow();
        });
  }

  /**
   * Writes {@code json}, the JSON value of {@code section} ({@code null} unsets it), into project
   * {@code name}'s definition as the bound {@link Actor}: checked whole. When {@code expected}
   * names the section's tag ({@link #tagOf}) its writer last read, a section changed since is
   * refused as {@link StaleSection}, the project left as it is; null writes whatever it holds.
   */
  public ProjectRow writeSection(String name, Section section, String json, String expected) {
    var values = new LinkedHashMap<Section, String>();
    values.put(section, json);
    var tags = new LinkedHashMap<Section, String>();
    if (expected != null) {
      tags.put(section, expected);
    }
    return writeSections(name, values, tags);
  }

  /**
   * Writes each section {@code values} names, as {@link #writeSection} writes one, all in one
   * transaction or none. Who may write is decided first, so one who may not learns nothing of what
   * the values would make.
   */
  public ProjectRow writeSections(
      String name, Map<Section, String> values, Map<Section, String> expected) {
    requireWritable(name);
    return db.transaction(
        () -> {
          admit(name, false);
          var held =
              findByName(name)
                  .orElseThrow(
                      () ->
                          new IllegalArgumentException(
                              "Project '" + name + "' is not in the catalog."));
          var definition = held.definition();
          for (var tag : expected.entrySet()) {
            if (!tag.getValue()
                .equals(tagOf(ProjectDefinitionJson.section(definition, tag.getKey())))) {
              throw new StaleSection(name, tag.getKey());
            }
          }
          var next = definition;
          for (var value : values.entrySet()) {
            next = ProjectDefinitionJson.withSection(next, value.getKey(), value.getValue());
          }
          if (values.containsKey(Section.REPOS)) {
            next.requireNoUserInAddresses();
          }
          if (next.equals(definition)) {
            return held;
          }
          var now = DateTimeUtils.now();
          writeRow(name, ProjectDefinitionJson.write(next), author(), null, null, now);
          announceAgentOfferChanged(
              name,
              EnvironmentObjects.offeredBy(definition),
              EnvironmentObjects.offeredBy(next),
              now);
          return findByName(name).orElseThrow();
        });
  }

  /**
   * The tag of a section's JSON value as a project holds it: what a writer names to write only over
   * the section it read. Equal values have equal tags; an unset section has one too.
   */
  public static String tagOf(String sectionJson) {
    return Revisions.shortHash(sectionJson == null ? "null" : sectionJson);
  }

  /** Deletes a project; a no-op if it is already absent. */
  public boolean delete(String name) {
    requireWritable(name);
    return db.transaction(
        () -> {
          if (findByName(name).isEmpty()) {
            return false;
          }
          admit(name, false);
          eraseRow(name);
          return true;
        });
  }

  /**
   * Renames a project; a channel whose Environment it is keeps it under its new name. Idempotent —
   * a no-op once {@code old} is gone; rejects a rename onto a name that is still live here.
   */
  public void rename(String old, String renamed, ProjectDefinition newDefinition) {
    requireWritable(old);
    requireWritable(renamed);
    var validated = ProjectDefinitionJson.validated(newDefinition);
    var canonical = ProjectDefinitionJson.write(validated);
    db.transaction(
        () -> {
          var existing = findByName(old);
          if (existing.isEmpty()) {
            return;
          }
          admit(old, true);
          admit(renamed, false);
          if (findByName(renamed).isPresent()) {
            throw new NameTaken(renamed);
          }
          var beforeAgents = ChannelAgents.safeOffered(existing.get().document());
          var now = DateTimeUtils.now();
          record Meta(
              String name, String description, long isDefault, String current, Instant created) {}
          var meta =
              db.queryOne(
                  "SELECT name, description, is_default, template_current, created_at"
                      + " FROM templates WHERE slug = ?1",
                  row ->
                      new Meta(
                          row.text(0), row.text(1), row.integer(2), row.text(3), row.instant(4)),
                  old);
          writeRow(renamed, canonical, author(), null, null, now);
          db.execute(
              "UPDATE channel_environments SET project = ?2 WHERE project = ?1", old, renamed);
          db.execute(
              "UPDATE default_template SET project = ?2 WHERE id = 1 AND project = ?1",
              old,
              renamed);
          db.execute("UPDATE thread_computers SET project = ?2 WHERE project = ?1", old, renamed);
          db.execute("UPDATE template_edits SET project = ?2 WHERE project = ?1", old, renamed);
          db.execute("UPDATE threads SET template = ?2 WHERE template = ?1", old, renamed);
          meta.ifPresent(
              m ->
                  db.execute(
                      """
                      UPDATE templates
                      SET name = ?2, description = ?3, is_default = ?4,
                          template_current = ?5, created_at = ?6, updated_at = ?7
                      WHERE slug = ?1""",
                      renamed,
                      m.name().equals(old) ? renamed : m.name(),
                      m.description(),
                      m.isDefault(),
                      m.current(),
                      m.created(),
                      now));
          db.execute("DELETE FROM projects WHERE name = ?", old);
          announceAgentOfferChanged(
              renamed, beforeAgents, EnvironmentObjects.offeredBy(validated), now);
        });
  }

  private static void requireWritable(String name) {
    if (DefaultCompanyTemplate.PROJECT.equals(name)) {
      SystemOnly.requireSail(
          Actor.current(),
          "Project '" + name + "' is reserved for Sail's default company template.");
    }
  }

  public Optional<ProjectRow> findByName(String name) {
    return db.queryOne(SELECT + " WHERE name = ?", ProjectStore::map, name);
  }

  public List<ProjectRow> list() {
    return db.query(SELECT + " ORDER BY name", ProjectStore::map);
  }

  /** What a box does about {@code project}, which its catalog does not hold. */
  public static Remedy uncatalogued(String project) {
    return Remedy.of("Create it with '", Remedy.sail("project create", project), "'.");
  }

  public void eraseRow(String id) {
    db.transaction(
        () -> {
          var linkedChannels =
              db.query(
                  "SELECT channel_id FROM channel_environments WHERE project = ?1 ORDER BY channel_id",
                  row -> row.text(0),
                  id);
          var beforeAgents =
              linkedChannels.isEmpty()
                  ? List.<String>of()
                  : findByName(id)
                      .map(row -> ChannelAgents.safeOffered(row.document()))
                      .orElse(List.of());
          db.execute("DELETE FROM projects WHERE name = ?", id);
          db.execute("DELETE FROM channel_environments WHERE project = ?", id);
          if (!linkedChannels.isEmpty()) {
            var fallbackAgents =
                DefaultCompanyTemplate.findInScope(db)
                    .map(state -> ChannelAgents.offeredForProject(db, state.project()))
                    .orElse(List.of());
            var now = DateTimeUtils.now();
            for (var channelId : linkedChannels) {
              ChannelAgents.announceOfferChanged(
                  db, StreamLog.Audience.channel(channelId), beforeAgents, fallbackAgents, now);
            }
          }
        });
  }

  private void announceAgentOfferChanged(
      String name, List<String> beforeAgents, List<String> afterAgents, Instant at) {
    if (DefaultCompanyTemplate.PROJECT.equals(name)) {
      if (DefaultCompanyTemplate.findInScope(db)
              .filter(state -> name.equals(state.project()))
              .isPresent()
          && DefaultCompanyTemplate.hasUnlinkedChannel(db)) {
        ChannelAgents.announceOfferChanged(
            db, StreamLog.Audience.company(), beforeAgents, afterAgents, at);
      }
      return;
    }
    db.query(
            "SELECT channel_id FROM channel_environments WHERE project = ?1 ORDER BY channel_id",
            row -> row.text(0),
            name)
        .forEach(
            channelId ->
                ChannelAgents.announceOfferChanged(
                    db, StreamLog.Audience.channel(channelId), beforeAgents, afterAgents, at));
  }

  /** Why the bound {@link Actor} may not configure project {@code name}; empty if it may. */
  public Optional<Refusal> decide(String name) {
    return decide(name, false);
  }

  /** Why the bound {@link Actor} may not rename project {@code name}; empty if it may. */
  public Optional<Refusal> decideRename(String name) {
    return decide(name, true);
  }

  private void admit(String name, boolean rename) {
    decide(name, rename)
        .ifPresent(
            refused -> {
              throw new AccessRefused(refused);
            });
  }

  private Optional<Refusal> decide(String name, boolean rename) {
    var actor = Actor.current();
    var creator = findByName(name).map(ProjectRow::createdBy).orElse(actor.actingFde());
    var resource = Resources.project(name, creator);
    var configured = toRefusal(Access.decide(actor, Action.CONFIGURE, resource), name);
    if (configured.isPresent() || !rename) {
      return configured;
    }
    return toRefusal(Access.decide(actor, Action.PURGE, resource), name);
  }

  private static Optional<Refusal> toRefusal(Decision decision, String project) {
    return switch (decision) {
      case Decision.Allowed _ -> Optional.empty();
      case Decision.Refused refused -> Optional.of(refused.refusal());
      case Decision.NotFound _ ->
          Refusal.of(
              Refusal.Kind.OUT_OF_SCOPE,
              "Project '" + project + "' was not found.",
              Remedy.of(
                  "Ask an admin on main for the project: ",
                  Remedy.sail("fde grant", "<handle>", "<project>"),
                  "."));
    };
  }

  private static String author() {
    return Actor.current().handle();
  }

  private void writeRow(
      String name,
      String definition,
      String actor,
      String creator,
      Instant createdAt,
      Instant updatedAt) {
    db.execute(
        "INSERT INTO projects (name, definition, created_by, created_at, updated_by, updated_at)"
            + " VALUES (?, ?, COALESCE(?, ?), COALESCE(?, ?), ?, ?) ON CONFLICT(name) DO UPDATE SET"
            + " definition = excluded.definition, updated_by = excluded.updated_by,"
            + " updated_at = excluded.updated_at,"
            + " created_by = COALESCE(?, projects.created_by),"
            + " created_at = COALESCE(?, projects.created_at)",
        name,
        definition,
        creator,
        actor,
        createdAt,
        updatedAt,
        actor,
        updatedAt,
        creator,
        createdAt);
    TemplateStore.ensureMetadataInTx(db, name, createdAt != null ? createdAt : updatedAt);
  }

  private static final String SELECT =
      "SELECT name, definition, created_by, created_at, updated_by, updated_at FROM projects";

  private static ProjectRow map(Sqlite.Row row) {
    return new ProjectRow(
        row.text(0), row.text(1), row.text(2), row.instant(3), row.text(4), row.instant(5));
  }
}
