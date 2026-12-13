/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.EnvironmentStore;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.ConcurrentHashMap;

/**
 * What this server remembers of its template verbs beside what the box and the database say, in
 * memory: a build asked that its record does not say yet, so the template says building from the
 * moment it is asked; and the last verb of each project that failed, until another is asked. A
 * restart forgets both: a build that had not begun never did, and a failure stays in the log.
 */
final class TemplateNotes {

  private final Map<String, EnvironmentStore.Build> asked = new ConcurrentHashMap<>();
  private final Map<String, EnvironmentStore.Failure> failed = new ConcurrentHashMap<>();

  /** A verb is asked of {@code project}: what failed before is no longer its last word. */
  void asks(String project) {
    failed.remove(project);
  }

  /** A build of {@code project} is asked: {@code build} is it until its record says so. */
  void builds(String project, EnvironmentStore.Build build) {
    asked.put(project, build);
  }

  /** The build asked of {@code project} began, ended or was never accepted: its record says it. */
  void began(String project) {
    asked.remove(project);
  }

  /** The build asked of {@code project} that its record does not say yet. */
  Optional<EnvironmentStore.Build> building(String project) {
    return Optional.ofNullable(asked.get(project));
  }

  /** {@code project}'s last verb failed as {@code failure} says. */
  void failed(String project, EnvironmentStore.Failure failure) {
    failed.put(project, failure);
  }

  /** The last verb of {@code project} that failed. */
  Optional<EnvironmentStore.Failure> failure(String project) {
    return Optional.ofNullable(failed.get(project));
  }
}
