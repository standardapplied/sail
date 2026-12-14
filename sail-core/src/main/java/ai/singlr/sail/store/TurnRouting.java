/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.harness.Harnesses;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Optional;

/**
 * Multi-agent turn selection and cross-agent message filtering for {@link TurnStore}. Picks the
 * participating agent with the earliest unhandled directing human message (tie-broken by mention
 * order in {@code target_agents}) and builds the handed batch including prior other agents' text
 * replies without ever letting an agent reply trigger another agent autonomously.
 */
final class TurnRouting {

  record AgentHanded(String agent, long handed, long joinedAt) {}

  record Candidate(
      long seq,
      String authorId,
      String handle,
      String authorName,
      String text,
      Long turn,
      List<String> targetAgents) {

    TurnStore.WaitingMessage asWaiting(boolean agentReply) {
      return new TurnStore.WaitingMessage(
          seq,
          authorId,
          agentReply ? authorId : handle,
          agentReply ? Harnesses.displayName(authorId) : authorName,
          text);
    }
  }

  record Selected(AgentHanded agent, List<TurnStore.WaitingMessage> messages) {}

  private TurnRouting() {}

  static List<AgentHanded> parseAgentHanded(String raw) {
    if (raw == null || raw.isEmpty()) {
      return List.of();
    }
    var result = new ArrayList<AgentHanded>();
    for (var entry : raw.split(",")) {
      var parts = entry.split(":");
      result.add(new AgentHanded(parts[0], Long.parseLong(parts[1]), Long.parseLong(parts[2])));
    }
    result.sort(
        (left, right) -> {
          var cmp = Long.compare(left.joinedAt(), right.joinedAt());
          return cmp != 0 ? cmp : left.agent().compareTo(right.agent());
        });
    return List.copyOf(result);
  }

  static Optional<Selected> selectWaiting(
      MessagingAccess access,
      String threadId,
      String activeAgent,
      List<AgentHanded> agents,
      List<Candidate> candidatesNewestFirst) {
    var byAuthor = new HashMap<String, Optional<MessagingAccess.DirectAccess>>();
    AgentHanded best = null;
    var bestSeq = Long.MAX_VALUE;
    var bestMentionIndex = Integer.MAX_VALUE;
    for (var candidate : agents) {
      var earliestSeq = Long.MAX_VALUE;
      var earliestIndex = Integer.MAX_VALUE;
      for (var msg : candidatesNewestFirst) {
        if (msg.turn() != null || msg.seq() <= candidate.handed()) {
          continue;
        }
        var mentionIndex = targetIndex(msg.targetAgents(), activeAgent, candidate.agent());
        if (mentionIndex < 0
            || !authorDirects(
                access, byAuthor, msg.authorId(), threadId, candidate.agent(), msg.seq())) {
          continue;
        }
        if (msg.seq() < earliestSeq) {
          earliestSeq = msg.seq();
          earliestIndex = mentionIndex;
        }
      }
      if (earliestSeq < bestSeq || (earliestSeq == bestSeq && earliestIndex < bestMentionIndex)) {
        best = candidate;
        bestSeq = earliestSeq;
        bestMentionIndex = earliestIndex;
      }
    }
    if (best == null) {
      return Optional.empty();
    }
    var messages =
        filterHanded(
            access,
            byAuthor,
            candidatesNewestFirst,
            threadId,
            best.agent(),
            activeAgent,
            best.handed());
    return messages.isEmpty() ? Optional.empty() : Optional.of(new Selected(best, messages));
  }

  static List<TurnStore.WaitingMessage> filterHanded(
      MessagingAccess access,
      List<Candidate> candidatesNewestFirst,
      String threadId,
      String agent,
      String activeAgent,
      long after) {
    return filterHanded(
        access, new HashMap<>(), candidatesNewestFirst, threadId, agent, activeAgent, after);
  }

  private static List<TurnStore.WaitingMessage> filterHanded(
      MessagingAccess access,
      HashMap<String, Optional<MessagingAccess.DirectAccess>> byAuthor,
      List<Candidate> candidatesNewestFirst,
      String threadId,
      String agent,
      String activeAgent,
      long after) {
    var humanTriggers = new ArrayList<TurnStore.WaitingMessage>();
    var contextReplies = new ArrayList<TurnStore.WaitingMessage>();
    for (var msg : candidatesNewestFirst) {
      if (msg.seq() <= after) {
        continue;
      }
      if (msg.turn() == null) {
        if (targetIndex(msg.targetAgents(), activeAgent, agent) >= 0
            && authorDirects(access, byAuthor, msg.authorId(), threadId, agent, msg.seq())) {
          humanTriggers.add(msg.asWaiting(false));
        }
      } else if (!agent.equals(msg.authorId())) {
        contextReplies.add(msg.asWaiting(true));
      }
    }
    return humanTriggers.isEmpty() ? List.of() : batchByTextLimit(humanTriggers, contextReplies);
  }

  private static boolean authorDirects(
      MessagingAccess access,
      HashMap<String, Optional<MessagingAccess.DirectAccess>> byAuthor,
      String authorId,
      String threadId,
      String agent,
      long seq) {
    return byAuthor
        .computeIfAbsent(authorId, id -> access.threadDirect(id, threadId))
        .filter(direct -> direct.handsFor(agent, seq))
        .isPresent();
  }

  private static int targetIndex(List<String> targetAgents, String activeAgent, String agent) {
    if (!targetAgents.isEmpty()) {
      return targetAgents.indexOf(agent);
    }
    return agent.equals(activeAgent) ? 0 : -1;
  }

  private static List<TurnStore.WaitingMessage> batchByTextLimit(
      List<TurnStore.WaitingMessage> humanTriggersNewestFirst,
      List<TurnStore.WaitingMessage> contextRepliesNewestFirst) {
    var taken =
        new ArrayList<TurnStore.WaitingMessage>(
            humanTriggersNewestFirst.size() + contextRepliesNewestFirst.size());
    var chars = 0;
    for (var msg : humanTriggersNewestFirst) {
      var len = msg.text() == null ? 0 : msg.text().length();
      if (!taken.isEmpty() && chars + len > MessagingLimits.TURN_TEXT_MAX) {
        break;
      }
      taken.add(msg);
      chars += len;
    }
    for (var msg : contextRepliesNewestFirst) {
      var len = msg.text() == null ? 0 : msg.text().length();
      if (chars + len <= MessagingLimits.TURN_TEXT_MAX) {
        taken.add(msg);
        chars += len;
      }
    }
    taken.sort((left, right) -> Long.compare(left.seq(), right.seq()));
    return List.copyOf(taken);
  }
}
