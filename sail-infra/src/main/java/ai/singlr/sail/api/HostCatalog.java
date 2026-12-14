/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.ProjectStore;
import java.util.List;
import java.util.Map;
import java.util.Optional;

/** The project catalog a host command reads or reshapes. */
public interface HostCatalog {
  Optional<ProjectStore.ProjectRow> project(String project);

  List<ProjectStore.ProjectRow> projects();

  /** The name of the channel each project is the Environment of, by project. */
  Map<String, String> channels();

  /** Projects in the catalog that hold shared files. */
  List<String> projectsWithFiles();

  /**
   * The row of {@code project}, when the bound actor reads it; one the catalog does not hold, or
   * the actor's scope leaves out, is not in the catalog.
   */
  ProjectStore.ProjectRow readable(String project);

  /** The definitions of this box's projects, read from the catalog. */
  ProjectReader definitions();

  Destroyed destroy(String name, boolean purge);

  Renamed rename(String from, String to);

  void undoRename(Renamed renamed);

  record Destroyed(String name, boolean purged) {}

  record Renamed(String from, String to, String previousDefinition) {}
}
