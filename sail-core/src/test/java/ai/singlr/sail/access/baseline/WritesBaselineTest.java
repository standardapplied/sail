/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.access.baseline;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.identity.Actor;
import java.io.ByteArrayInputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.function.Consumer;
import org.junit.jupiter.api.Test;

/**
 * A1's snapshot, box half: every write a box makes of projects and shared files is decided as the
 * snapshot records it ({@link Baseline}, {@code core-writes}).
 */
class WritesBaselineTest {

  private record Mutation(String label, Consumer<World> act) {}

  @Test
  void everyWriteOfTheBoxsOwnIsAnsweredAsTheBaselineRecords() {
    try (var world = new World()) {
      var corpus = new Corpus(world.minted());
      var mutations = mutations();
      for (var member : Cast.everyone()) {
        for (var project : List.of("acme", "beta", "delta")) {
          corpus.ask(
              "decide project " + project + " write as " + member.label(),
              () ->
                  Corpus.decided(Actor.call(member.actor(), () -> world.projects.decide(project))));
          corpus.ask(
              "decide project " + project + " rename as " + member.label(),
              () ->
                  Corpus.decided(
                      Actor.call(member.actor(), () -> world.projects.decideRename(project))));
        }
        for (var mutation : mutations) {
          corpus.ask(
              "write " + mutation.label() + " as " + member.label(),
              () ->
                  world.rehearse(
                      member.actor(),
                      () -> {
                        mutation.act().accept(world);
                        return Corpus.ALLOWED;
                      }));
        }
      }
      Baseline.check("core-writes", corpus);
    }
  }

  private static List<Mutation> mutations() {
    var mutations = new ArrayList<Mutation>();
    for (var project : List.of("acme", "beta", "delta")) {
      mutations.add(
          new Mutation(
              "project " + project + " upsert",
              world -> world.projects.upsert(TestDefinitions.described(project, "edited"))));
      mutations.add(
          new Mutation("project " + project + " delete", world -> world.projects.delete(project)));
      mutations.add(
          new Mutation(
              "project " + project + " rename",
              world ->
                  world.projects.rename(
                      project, project + "-new", TestDefinitions.named(project + "-new"))));
    }
    mutations.add(
        new Mutation(
            "project omega create",
            world -> world.projects.create(TestDefinitions.named("omega"))));
    for (var project : List.of("acme", "beta", "omega")) {
      mutations.add(
          new Mutation(
              "file " + project + "/new.md create",
              world ->
                  world.files.put(
                      project,
                      "new.md",
                      new ByteArrayInputStream("new".getBytes(StandardCharsets.UTF_8)),
                      0644)));
    }
    for (var project : List.of("acme", "beta")) {
      mutations.add(
          new Mutation(
              "file " + project + "/notes.md delete",
              world -> world.files.delete(project, "notes.md")));
    }
    return mutations;
  }
}
