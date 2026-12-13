/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.ProjectDefinition.Repo;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Optional;

/**
 * What a change of a channel's Environment makes of its definition, held to the rules a definition
 * is written under, each refusal under the change's own field.
 */
public final class EnvironmentChanges {

  private EnvironmentChanges() {}

  /**
   * The field of a change's body a definition's own field is: {@code repos[1].path} is {@code
   * repositories[1].path}, {@code resources.memory} is {@code computer.memory}.
   */
  public static String fieldOf(String definitionField) {
    if (definitionField.startsWith("repos")) {
      return "repositories" + definitionField.substring("repos".length());
    }
    if (definitionField.startsWith("resources")) {
      return "computer" + definitionField.substring("resources".length());
    }
    return definitionField;
  }

  /**
   * {@code held} with what {@code change} asks: each repository asked keeps the branch and forge
   * the one of its address held, and the whole is held to the rules a definition is written under,
   * each refusal under the change's own field.
   */
  static ProjectDefinition applied(ProjectDefinition held, EnvironmentStore.Change change) {
    var next = held;
    if (change.repositories() != null) {
      var byUrl = new LinkedHashMap<String, Repo>();
      Optional.ofNullable(held.repos())
          .orElse(List.of())
          .forEach(r -> byUrl.putIfAbsent(r.url(), r));
      next =
          next.withRepos(
              change.repositories().stream()
                  .map(
                      asked ->
                          Optional.ofNullable(byUrl.get(asked.url()))
                              .map(
                                  kept ->
                                      new Repo(
                                          asked.url(), asked.path(), kept.branch(), kept.forge()))
                              .orElse(asked))
                  .toList());
      if (next.repos().isEmpty() && held.repos() == null) {
        next = next.withRepos(null);
      }
    }
    if (change.computer() != null) {
      next = next.withResources(change.computer());
    }
    try {
      if (change.repositories() != null) {
        next.requireNoUserInAddresses();
      }
      return next.requireWritable();
    } catch (FieldsRefused refused) {
      throw wire(refused);
    }
  }

  private static FieldsRefused wire(FieldsRefused refused) {
    var fields = new LinkedHashMap<String, String>();
    refused.fields().forEach((field, sentence) -> fields.put(fieldOf(field), sentence));
    return new FieldsRefused(refused.getMessage(), fields);
  }
}
