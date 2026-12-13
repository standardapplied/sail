/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.Harnesses;
import java.util.List;

/**
 * Resolves which chat-capable agents a channel offers from the project its Environment is ({@link
 * EnvironmentStore}), and whether a harness takes direction from the thread's owner alone.
 */
final class ChannelAgents {

  private ChannelAgents() {}

  /**
   * The chat-capable harnesses the project of the channel's Environment installs, in the order the
   * definition names them. No Environment, a project the catalog no longer holds, an unset agent
   * section, or an unreadable definition yields an empty list so a channel's people and posts never
   * fail on a broken project definition.
   */
  static List<String> offered(Sqlite db, String channelId) {
    var row =
        db.queryOne(
                "SELECT project FROM channel_environments WHERE channel_id = ?1",
                found -> found.text(0),
                channelId)
            .flatMap(project -> new ProjectStore(db).findByName(project))
            .orElse(null);
    if (row == null) {
      return List.of();
    }
    try {
      return EnvironmentObjects.offeredBy(row.definition());
    } catch (IllegalArgumentException broken) {
      return List.of();
    }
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
