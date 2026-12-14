/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.access.baseline;

import ai.singlr.sail.access.ReadFilter;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ProjectStore;
import java.util.List;
import java.util.stream.Collectors;
import org.junit.jupiter.api.Test;

/**
 * A4 and A5's snapshot: what each reader is shown of projects and files is what the snapshot
 * records ({@link Baseline}, {@code core-reads}).
 */
class ReadsBaselineTest {

  private static final List<String> PROJECTS = List.of("acme", "beta", "delta", "omega");

  @Test
  void everyReaderIsShownWhatTheBaselineRecords() {
    try (var world = new World()) {
      var corpus = new Corpus(world.minted());
      for (var member : Cast.everyone()) {
        corpus.ask("list projects as " + member.label(), () -> projects(world, member.actor()));
        for (var project : PROJECTS) {
          corpus.ask(
              "read project " + project + " as " + member.label(),
              () -> ReadFilter.reads(member.actor(), () -> project) ? "shown" : "withheld");
        }
      }
      Baseline.check("core-reads", corpus);
    }
  }

  private static String projects(World world, Actor reader) {
    var shown =
        ReadFilter.readable(reader, world.projects.list(), ProjectStore.ProjectRow::name).stream()
            .map(ProjectStore.ProjectRow::name)
            .collect(Collectors.joining(", "));
    return shown.isEmpty() ? "shown nothing" : "shown " + shown;
  }
}
