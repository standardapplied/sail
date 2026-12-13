/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.store.EnvironmentStore;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;

/**
 * The body of a change of a channel's Environment, read at the edge: each repository and the size
 * held to a definition's own rules, each refusal under the body's own field, and the task limit and
 * the agents refused as fields the Environment does not take (rules 22 and 24).
 */
class EnvironmentRequestTest {

  @Test
  void aChangeNamesTheRepositoriesAndTheSizeItAsksUnderTheTagItRead() {
    var change =
        EnvironmentRequest.change(
            Map.of(
                "repositories",
                List.of(Map.of("url", "https://github.com/acme/app.git", "path", "app")),
                "computer",
                Map.of("cpu", 2, "memory", "4GB", "disk", "30GB")),
            "W/\"3f2a9c01b4d7\"");

    assertEquals(
        new EnvironmentStore.Change(
            List.of(new ProjectDefinition.Repo("https://github.com/acme/app.git", "app", null)),
            new ProjectDefinition.Resources(2, "4GB", "30GB"),
            "3f2a9c01b4d7"),
        change);
    var sizeAlone =
        EnvironmentRequest.change(
            Map.of("computer", Map.of("cpu", 2, "memory", "4GB", "disk", "30GB")), "3f2a");
    assertNull(sizeAlone.repositories());
  }

  @Test
  void eachRefusalIsSaidUnderTheBodysOwnFieldInTheDefinitionsWords() {
    var body = new LinkedHashMap<String, Object>();
    body.put(
        "repositories",
        List.of(
            Map.of("url", "https://github.com/acme/app.git", "path", "app"),
            Map.of("url", "git@github.com:acme/web.git", "path", "web"),
            Map.of("url", "https://github.com/acme/api.git", "path", "../api")));
    body.put("computer", Map.of("cpu", 2, "memory", "lots", "disk", "30GB"));

    var refused = assertThrows(FieldsRefused.class, () -> EnvironmentRequest.change(body, "t"));

    assertEquals(
        List.of("repositories[1].url", "repositories[2].path", "computer.memory"),
        List.copyOf(refused.fields().keySet()));
    assertEquals(
        "repos[].url 'git@github.com:acme/web.git' is not an https URL: sail clones over https"
            + " with the box's forge token. Use https://github.com/acme/web.git.",
        refused.fields().get("repositories[1].url"));
    assertEquals(
        "resources.memory must be a size such as 8GB: a whole number, 1 or more, and a unit (MB,"
            + " GB, TB, MiB, GiB, TiB); got 'lots'.",
        refused.fields().get("computer.memory"));
    var tokened =
        assertThrows(
            FieldsRefused.class,
            () ->
                EnvironmentRequest.change(
                    Map.of(
                        "repositories",
                        List.of(
                            Map.of(
                                "url",
                                "https://ada:ghp_x@github.com/acme/app.git",
                                "path",
                                "app"))),
                    "t"));
    assertEquals(
        Map.of("repositories[0].url", ProjectDefinition.USER_IN_ADDRESS), tokened.fields());
    var cpu =
        assertThrows(
            FieldsRefused.class,
            () ->
                EnvironmentRequest.change(
                    Map.of("computer", Map.of("cpu", 0, "memory", "4GB", "disk", "30GB")), "t"));
    assertEquals(List.of("computer.cpu"), List.copyOf(cpu.fields().keySet()));
  }

  @Test
  void theTaskLimitTheAgentsAndAShapeNotTheEnvironmentsAreRefusedAndATagIsRequired() {
    for (var field : List.of("task_limit", "agents_found")) {
      assertEquals(
          "Unknown field '" + field + "'.",
          assertThrows(
                  IllegalArgumentException.class,
                  () -> EnvironmentRequest.change(Map.of(field, List.of()), "t"))
              .getMessage());
    }
    assertEquals(
        "If-Match is required: the tag of the Environment as you read it.",
        assertThrows(
                IllegalArgumentException.class, () -> EnvironmentRequest.change(Map.of(), null))
            .getMessage());
    assertEquals(
        "repositories must be a list of { url, path }.",
        assertThrows(
                IllegalArgumentException.class,
                () -> EnvironmentRequest.change(Map.of("repositories", "app"), "t"))
            .getMessage());
    assertEquals(
        "repositories[0] must be an object.",
        assertThrows(
                IllegalArgumentException.class,
                () -> EnvironmentRequest.change(Map.of("repositories", List.of("app")), "t"))
            .getMessage());
    assertEquals(
        "Unknown field 'branch'.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    EnvironmentRequest.change(
                        Map.of(
                            "repositories",
                            List.of(
                                Map.of("url", "https://x.dev/a.git", "path", "a", "branch", "b"))),
                        "t"))
            .getMessage());
    assertEquals(
        "computer must be an object with cpu, memory and disk.",
        assertThrows(
                IllegalArgumentException.class,
                () -> EnvironmentRequest.change(Map.of("computer", 4), "t"))
            .getMessage());
    var cleared = new HashMap<String, Object>();
    cleared.put("computer", null);
    assertEquals(
        "computer must be an object with cpu, memory and disk.",
        assertThrows(IllegalArgumentException.class, () -> EnvironmentRequest.change(cleared, "t"))
            .getMessage(),
        "a size is changed, never taken away");
  }
}
