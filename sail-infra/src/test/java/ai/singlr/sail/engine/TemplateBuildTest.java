/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Instant;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * The groups a build's steps are shown in (V5 rule 21), held to the provisioner's phases, and the
 * record of a build that could not begin: one that ended at once, at step 0, in words for a person.
 */
class TemplateBuildTest {

  private static final Instant ASKED = Instant.parse("2026-12-12T10:00:00Z");
  private static final Instant ENDED = Instant.parse("2026-12-12T10:00:03Z");

  @TempDir Path tempDir;

  @Test
  void theSevenGroupsEachBeginAtTheStepOfTheirFirstPhase() {
    assertEquals(
        List.of(
            new BuildGroup("container_created", 1),
            new BuildGroup("tools_installed", 5),
            new BuildGroup("runtimes_installed", 10),
            new BuildGroup("repositories_cloned", 11),
            new BuildGroup("services_set_up", 13),
            new BuildGroup("agents_installed", 15),
            new BuildGroup("ready", 17)),
        BuildGroup.ALL);
    assertEquals(
        List.of(
            ProjectPhase.CONTAINER_LAUNCHED,
            ProjectPhase.PACKAGES_INSTALLED,
            ProjectPhase.RUNTIMES_INSTALLED,
            ProjectPhase.REPOS_CLONED,
            ProjectPhase.SERVICES_PROVISIONED,
            ProjectPhase.AGENT_TOOLS_INSTALLED,
            ProjectPhase.COMPLETE),
        BuildGroup.ALL.stream().map(group -> ProjectPhase.values()[group.firstStep() - 1]).toList(),
        "a phase added or moved moves the group that begins at it");
    assertEquals(
        List.of(
            "container_launched",
            "packages_installed",
            "runtimes_installed",
            "repos_cloned",
            "services_provisioned",
            "agent_tools_installed",
            "complete"),
        BuildGroup.ALL.stream()
            .map(group -> TemplateBuild.STEP_NAMES.get(group.firstStep() - 1))
            .toList(),
        "each first step is a step the build reports by that name");
    assertEquals(18, TemplateBuild.STEPS, "the last group runs to the lane's finish");
  }

  @Test
  void aBuildThatCouldNotBeginIsRecordedAsEndedAtOnceAtStepZeroInItsOwnWords() {
    var failure =
        Remedied.state(
            "  ada stores no token for github.com.  ", Remedy.of("Add one in Settings."));

    builds().neverBegan("acme", "ada", ASKED, failure);

    assertEquals(
        Optional.of(
            TemplateRecord.started("ada", ASKED, TemplateBuild.STEPS)
                .ended(
                    TemplateRecord.Outcome.FAILED,
                    ENDED,
                    "ada stores no token for github.com.",
                    Remedy.of("Add one in Settings."))),
        record());
    assertEquals(0, record().orElseThrow().step());
  }

  @Test
  void aFailureNotWrittenForAPersonIsRecordedAsTheRunners() {
    builds().neverBegan("acme", "ada", ASKED, new IOException("zfs: permission denied"));

    assertEquals(
        Optional.of(
            TemplateRecord.started("ada", ASKED, TemplateBuild.STEPS)
                .ended(
                    TemplateRecord.Outcome.FAILED,
                    ENDED,
                    "The runner could not finish that.",
                    Remedy.of("An admin looks at the runner."))),
        record());
  }

  @Test
  void nothingIsRecordedOverABuildUnderWayAndAnEndedOneIsReplaced() {
    var running = TemplateRecord.started("erin", ASKED, TemplateBuild.STEPS).at(4, ASKED);
    running.write(TemplateRecord.fileOf(projects(), "acme"));

    builds().neverBegan("acme", "ada", ENDED, Remedied.state("No pool.", Remedy.NONE));

    assertEquals(Optional.of(running), record(), "erin's build runs: its record is its own");

    running
        .ended(TemplateRecord.Outcome.BUILT, ENDED, null, Remedy.NONE)
        .write(TemplateRecord.fileOf(projects(), "acme"));
    builds().neverBegan("acme", "ada", ENDED, Remedied.state("No pool.", Remedy.NONE));

    assertEquals(
        Optional.of(
            TemplateRecord.started("ada", ENDED, TemplateBuild.STEPS)
                .ended(TemplateRecord.Outcome.FAILED, ENDED, "No pool.", Remedy.NONE)),
        record());
  }

  private TemplateBuild builds() {
    return new TemplateBuild(tempDir.resolve("locks"), projects(), () -> ENDED);
  }

  private Path projects() {
    return tempDir.resolve("projects");
  }

  private Optional<TemplateRecord> record() {
    return TemplateRecord.read(TemplateRecord.fileOf(projects(), "acme"));
  }
}
