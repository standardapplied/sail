/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.store.EnvironmentStore;
import java.time.Instant;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.Test;

/**
 * What a server remembers of its template verbs: a build asked, until its record says it; and the
 * last verb of each project that failed, until another is asked of that project.
 */
class TemplateNotesTest {

  private static final Instant AT = Instant.parse("2026-12-12T10:00:00Z");
  private static final EnvironmentStore.Build ASKED =
      new EnvironmentStore.Build("ada", AT, 0, 1, List.of("a"), List.of(), null, null, null);
  private static final EnvironmentStore.Failure FAILED =
      new EnvironmentStore.Failure("save", "fde_ada", AT, "A token is in it.", null);

  private final TemplateNotes notes = new TemplateNotes();

  @Test
  void aBuildAskedIsItsProjectsUntilItsRecordSaysIt() {
    assertEquals(Optional.empty(), notes.building("app"));

    notes.builds("app", ASKED);

    assertEquals(Optional.of(ASKED), notes.building("app"));
    assertEquals(Optional.empty(), notes.building("web"));
    notes.began("web");
    assertEquals(Optional.of(ASKED), notes.building("app"), "another project's build began");
    notes.began("app");
    assertEquals(Optional.empty(), notes.building("app"));
  }

  @Test
  void theLastFailureIsItsProjectsUntilAnotherVerbIsAskedOfIt() {
    assertEquals(Optional.empty(), notes.failure("app"));

    notes.failed("app", FAILED);

    assertEquals(Optional.of(FAILED), notes.failure("app"));
    assertEquals(Optional.empty(), notes.failure("web"));
    notes.asks("web");
    notes.began("app");
    assertEquals(Optional.of(FAILED), notes.failure("app"), "neither is a verb asked of it");
    notes.asks("app");
    assertEquals(Optional.empty(), notes.failure("app"));
  }
}
