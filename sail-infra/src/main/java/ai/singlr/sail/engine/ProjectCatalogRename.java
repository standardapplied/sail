/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.api.HostCatalog;
import ai.singlr.sail.config.ProjectDefinitionJson;
import ai.singlr.sail.store.FileStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.Sqlite;

public final class ProjectCatalogRename {
  private ProjectCatalogRename() {}

  public static HostCatalog.Renamed rename(Sqlite db, String from, String to) {
    NameValidator.requireValidProjectName(from);
    NameValidator.requireValidProjectName(to);
    if (from.equals(to)) {
      throw new IllegalArgumentException("'" + to + "' is already the project's name.");
    }
    return db.transaction(
        () -> {
          var projects = new ProjectStore(db);
          var existing =
              projects
                  .findByName(from)
                  .orElseThrow(
                      () ->
                          new IllegalStateException(
                              "No project '" + from + "' in the catalog to rename."));
          if (projects.findByName(to).isPresent()) {
            throw new ProjectStore.NameTaken(to);
          }
          projects.rename(from, to, existing.definition().withName(to));
          new FileStore(db).reproject(from, to);
          return new HostCatalog.Renamed(from, to, existing.document());
        });
  }

  public static void restore(Sqlite db, HostCatalog.Renamed renamed) {
    db.transaction(
        () -> {
          new ProjectStore(db)
              .rename(
                  renamed.to(),
                  renamed.from(),
                  ProjectDefinitionJson.read(renamed.previousDefinition()));
          new FileStore(db).reproject(renamed.to(), renamed.from());
        });
  }
}
