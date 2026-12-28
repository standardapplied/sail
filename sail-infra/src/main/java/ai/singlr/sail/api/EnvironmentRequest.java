/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.ProjectDefinition.Section;
import ai.singlr.sail.config.ProjectDefinitionJson;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.EnvironmentStore;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * The body of {@code PUT /v1/channels/{c}/environment} and its {@code If-Match}, read once at the
 * edge: each repository and the size held to a project definition's own rules, every refusal said
 * under the body's own field ({@code repositories[1].url}, {@code computer.memory}) in the
 * definition's words. The task limit and the agents are not the Environment's to change (rules 22
 * and 24): a body naming them is refused as any unknown field is.
 */
final class EnvironmentRequest {

  private static final Set<String> FIELDS = Set.of("repositories", "computer");
  private static final Set<String> REPOSITORY_FIELDS = Set.of("url", "path");
  private static final Set<String> COMPUTER_FIELDS = Set.of("cpu", "memory", "disk");

  /** What one section's value is checked against: a definition holding nothing else. */
  private static final ProjectDefinition CHECKED =
      new ProjectDefinition("environment", null, null, null, null, null, null, null, null, null);

  private EnvironmentRequest() {}

  /** The change {@code body} asks over the environment whose tag {@code ifMatch} names. */
  static EnvironmentStore.Change change(Map<String, Object> body, String ifMatch) {
    MessagingRequest.rejectUnknown(body, FIELDS);
    var tag = ProjectDefinitionOperations.unquoted(ifMatch);
    if (tag == null) {
      throw new IllegalArgumentException(
          "If-Match is required: the tag of the Environment as you read it.");
    }
    return parseDefinitionFields(body, tag);
  }

  /**
   * Parses optional {@code repositories} and {@code computer} fields with validated project rules.
   */
  static EnvironmentStore.Change parseDefinitionFields(Map<String, Object> body, String tag) {
    var refused = new LinkedHashMap<String, String>();
    var repositories =
        body.containsKey("repositories") ? repositories(body.get("repositories"), refused) : null;
    var computer = body.containsKey("computer") ? computer(body.get("computer"), refused) : null;
    if (!refused.isEmpty()) {
      throw new FieldsRefused(String.join(" ", new LinkedHashSet<>(refused.values())), refused);
    }
    return new EnvironmentStore.Change(repositories, computer, tag);
  }

  private static List<ProjectDefinition.Repo> repositories(
      Object raw, Map<String, String> refused) {
    if (!(raw instanceof List<?> listed)) {
      throw new IllegalArgumentException("repositories must be a list of { url, path }.");
    }
    var repositories = new ArrayList<ProjectDefinition.Repo>();
    for (var i = 0; i < listed.size(); i++) {
      if (!(listed.get(i) instanceof Map<?, ?> repository)) {
        throw new IllegalArgumentException("repositories[" + i + "] must be an object.");
      }
      MessagingRequest.rejectUnknown(repository, REPOSITORY_FIELDS);
      try {
        repositories.add(
            ProjectDefinitionJson.withSection(
                    CHECKED, Section.REPOS, YamlUtil.dumpJsonValue(List.of(repository)))
                .repos()
                .getFirst());
      } catch (IllegalArgumentException wrong) {
        var field = wrong.getMessage().contains("repos[].path") ? "path" : "url";
        refused.put("repositories[" + i + "]." + field, wrong.getMessage());
        continue;
      }
      try {
        CHECKED.withRepos(List.of(repositories.getLast())).requireNoUserInAddresses();
      } catch (IllegalArgumentException carriesUser) {
        refused.put("repositories[" + i + "].url", carriesUser.getMessage());
      }
    }
    return repositories;
  }

  private static ProjectDefinition.Resources computer(Object raw, Map<String, String> refused) {
    if (!(raw instanceof Map<?, ?> computer)) {
      throw new IllegalArgumentException("computer must be an object with cpu, memory and disk.");
    }
    MessagingRequest.rejectUnknown(computer, COMPUTER_FIELDS);
    try {
      return ProjectDefinitionJson.withSection(
              CHECKED, Section.RESOURCES, YamlUtil.dumpJsonValue(computer))
          .resources();
    } catch (IllegalArgumentException wrong) {
      var field =
          COMPUTER_FIELDS.stream()
              .filter(part -> wrong.getMessage().contains("resources." + part))
              .findFirst()
              .orElse("cpu");
      refused.put("computer." + field, wrong.getMessage());
      return null;
    }
  }
}
