/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.ProjectResourceReconciler;
import ai.singlr.sail.store.EnvironmentStore;
import java.io.IOException;
import java.util.List;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;

/**
 * A new size on its way to a project's workspaces: pending from the change until it is applied,
 * then the workspaces that kept their old size, each with why, the template and the project's own
 * container left to the template's staleness; nothing pending once a change is abandoned.
 */
class EnvironmentSizesTest {

  private static final ProjectDefinition.Resources FROM =
      new ProjectDefinition.Resources(4, "8GB", "50GB");
  private static final ProjectDefinition APP =
      new ProjectDefinition(
          "app",
          null,
          new ProjectDefinition.Resources(8, "16GB", "100GB"),
          null,
          null,
          null,
          null,
          null,
          null,
          null,
          null);

  private final AtomicReference<Object> next = new AtomicReference<>();
  private final EnvironmentSizes sizes =
      new EnvironmentSizes(
          definition -> {
            if (next.get() instanceof Exception failure) {
              throw failure;
            }
            @SuppressWarnings("unchecked")
            var sized = (List<ProjectResourceReconciler.Sized>) next.get();
            return sized;
          });

  @Test
  void aSizeIsPendingUntilAppliedThenTheWorkspacesThatKeptTheirsAreSaid() {
    assertEquals(Optional.empty(), sizes.sizing("app"));
    assertTrue(sizes.begin("app", FROM));
    assertEquals(Optional.of(new EnvironmentStore.Sizing(true, List.of())), sizes.sizing("app"));
    assertEquals(Optional.of(new EnvironmentSizes.From(FROM)), sizes.from("app"));
    assertFalse(sizes.begin("app", APP.resources()), "it joined the size on its way");
    assertEquals(
        Optional.of(new EnvironmentSizes.From(FROM)),
        sizes.from("app"),
        "the size it first moved from is kept");
    next.set(
        List.of(
            sized("app-t-1a2b3c4d", "The pool is full."),
            sized("app--tmpl", "The template is busy."),
            sized("app", "Kept."),
            new ProjectResourceReconciler.Sized("app-ada", true, List.of(), List.of(), false)));

    var failed = sizes.apply(APP);
    sizes.done("app", failed);

    assertEquals(List.of(new EnvironmentStore.Unsized("t-1a2b3c4d", "The pool is full.")), failed);
    assertEquals(Optional.of(new EnvironmentStore.Sizing(false, failed)), sizes.sizing("app"));
    sizes.abandon("app");
    assertEquals(
        Optional.of(new EnvironmentStore.Sizing(false, failed)),
        sizes.sizing("app"),
        "a change abandoned takes back only a size pending");
    assertEquals(Optional.empty(), sizes.from("app"));
    sizes.done("app", List.of());
    assertEquals(Optional.empty(), sizes.sizing("app"), "nothing pending and nothing failed");
  }

  @Test
  void aFirstSizeMovesFromNoneAndIsPendingUntilApplied() {
    assertTrue(sizes.begin("app", null));

    assertEquals(Optional.of(new EnvironmentStore.Sizing(true, List.of())), sizes.sizing("app"));
    assertEquals(Optional.of(new EnvironmentSizes.From(null)), sizes.from("app"));
    assertFalse(sizes.begin("app", FROM), "a size moved again keeps moving from none");
    assertEquals(Optional.of(new EnvironmentSizes.From(null)), sizes.from("app"));
    sizes.abandon("app");
    assertEquals(
        Optional.empty(), sizes.sizing("app"), "abandoned, a first size is not on its way");
  }

  @Test
  void aChangeAbandonedLeavesNothingPendingAndABoxThatCannotSizeSaysNoWorkspace() {
    sizes.begin("app", FROM);
    sizes.abandon("app");
    assertEquals(Optional.empty(), sizes.sizing("app"));

    next.set(new IOException("incus: command not found"));
    assertEquals(List.of(), sizes.apply(APP));
    next.set(new InterruptedException());
    assertEquals(List.of(), sizes.apply(APP));
    assertTrue(Thread.interrupted(), "the interrupt is kept for the caller");
  }

  private static ProjectResourceReconciler.Sized sized(String container, String refused) {
    return new ProjectResourceReconciler.Sized(container, true, List.of(), List.of(refused), false);
  }
}
