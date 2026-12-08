/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.Harnesses;
import java.util.List;
import java.util.Set;
import java.util.stream.Collectors;

/**
 * Resolves which chat-capable agents a channel offers from the catalog project matching the
 * channel's name, and whether a harness takes direction from the thread's owner alone.
 */
final class ChannelAgents {

  private static final Set<String> CHAT_HARNESSES =
      Harnesses.all().stream()
          .filter(harness -> harness.chat().isPresent())
          .map(Harness::yamlName)
          .collect(Collectors.toUnmodifiableSet());

  private ChannelAgents() {}

  /**
   * The chat-capable harnesses the channel's matching catalog project installs, in the order the
   * definition names them. A missing project, an unset agent section, or an unreadable definition
   * yields an empty list so a channel's people and posts never fail on a broken project definition.
   */
  static List<String> offered(Sqlite db, String channelId) {
    var name =
        db.queryOne("SELECT name FROM channels WHERE id = ?1", row -> row.text(0), channelId)
            .orElse(null);
    if (name == null) {
      return List.of();
    }
    var row = new ProjectStore(db).findByName(name).orElse(null);
    if (row == null) {
      return List.of();
    }
    ProjectDefinition definition;
    try {
      definition = row.definition();
    } catch (IllegalArgumentException broken) {
      return List.of();
    }
    if (definition.agent() == null) {
      return List.of();
    }
    return definition.agent().installs().stream().filter(CHAT_HARNESSES::contains).toList();
  }

  /**
   * Whether {@code agent}'s harness never asks a person before a call it was not allowed, so only
   * the thread's owner may direct it.
   */
  static boolean ownerDirectsAlone(String agent) {
    return Harnesses.all().stream()
        .filter(harness -> harness.yamlName().equals(agent))
        .findFirst()
        .flatMap(Harness::chat)
        .map(chat -> !chat.asks())
        .orElse(false);
  }

  static MessagingConflictException alreadyHas(String existingAgent) {
    return new MessagingConflictException(
        "The thread already has "
            + Harnesses.displayName(existingAgent)
            + " taking part; its owner takes it out first.");
  }
}
