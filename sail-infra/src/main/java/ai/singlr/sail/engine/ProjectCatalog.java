/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.access.AccessRefused;
import ai.singlr.sail.access.ReadFilter;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.ProjectDefinition.Section;
import ai.singlr.sail.config.ProjectDefinitionJson;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Consumer;

/**
 * Reads and records a project's definition in the control-plane catalog (the {@code projects}
 * table), the source of truth that everything running a project reads.
 */
public final class ProjectCatalog {

  private final Path database;

  public ProjectCatalog(Path database) {
    this.database = Objects.requireNonNull(database, "database");
  }

  public static ProjectCatalog here() {
    return new ProjectCatalog(SailPaths.controlPlaneDb());
  }

  public void requireRecordable(String name, Actor operator) {
    if (!Files.isRegularFile(database)) {
      return;
    }
    try (var db = Sqlite.open(database)) {
      new SchemaManager(db).migrate();
      Actor.call(operator, () -> new ProjectStore(db).decide(name))
          .ifPresent(
              refused -> {
                throw new AccessRefused(refused);
              });
    }
  }

  public Optional<ProjectDefinition> read(String name) {
    if (!Files.isRegularFile(database)) {
      return Optional.empty();
    }
    try (var db = Sqlite.open(database)) {
      new SchemaManager(db).migrate();
      return ReadFilter.readable(
              Actor.reader(), new ProjectStore(db).findByName(name), ProjectStore.ProjectRow::name)
          .map(ProjectStore.ProjectRow::definition);
    }
  }

  public void create(ProjectDefinition definition, Actor operator) {
    write(definition.name(), operator, store -> store.create(definition));
  }

  public void writeSection(
      String name,
      Section section,
      ProjectDefinition read,
      ProjectDefinition edited,
      Actor operator) {
    write(
        name,
        operator,
        store ->
            store.writeSection(
                name,
                section,
                ProjectDefinitionJson.section(edited, section),
                ProjectStore.tagOf(ProjectDefinitionJson.section(read, section))));
  }

  public List<Section> writeChanged(
      ProjectDefinition read, ProjectDefinition edited, Actor operator) {
    var before = ProjectDefinitionJson.sections(read);
    var after = ProjectDefinitionJson.sections(edited);
    var values = new LinkedHashMap<Section, String>();
    var tags = new LinkedHashMap<Section, String>();
    for (var section : Section.values()) {
      if (!Objects.equals(before.get(section.key()), after.get(section.key()))) {
        values.put(section, after.get(section.key()));
        tags.put(section, ProjectStore.tagOf(before.get(section.key())));
      }
    }
    if (!values.isEmpty()) {
      write(read.name(), operator, store -> store.writeSections(read.name(), values, tags));
    }
    return List.copyOf(values.keySet());
  }

  private void write(String name, Actor operator, Consumer<ProjectStore> change) {
    try (var db = Sqlite.open(database)) {
      new SchemaManager(db).migrate();
      Actor.run(operator, () -> change.accept(new ProjectStore(db)));
    } catch (AccessRefused | ProjectStore.NameTaken | ProjectStore.StaleSection refused) {
      throw refused;
    } catch (Exception e) {
      throw new IllegalStateException(
          "Project '" + name + "' was not recorded in the catalog: " + e.getMessage(), e);
    }
  }
}
