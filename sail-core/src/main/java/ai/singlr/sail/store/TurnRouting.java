/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.harness.Harnesses;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Optional;

/**
 * Multi-agent turn selection, derived queue ordering, and cross-agent message filtering for {@link
 * TurnStore}. Picks the prioritized or earliest-unhandled participating agent (tie-broken by
 * mention order in {@code target_agents}) and builds the handed batch including prior other agents'
 * text replies without ever letting an agent reply trigger another agent autonomously.
 */
final class TurnRouting {

  record AgentHanded(String agent, long handed, long joinedAt, long priorityAt) {
    AgentHanded(String agent, long handed, long joinedAt) {
      this(agent, handed, joinedAt, 0L);
    }
  }

  record Candidate(
      long seq,
      String authorId,
      String handle,
      String authorName,
      String text,
      Long turn,
      List<String> targetAgents,
      List<String> mentions,
      Instant at,
      List<MessageRefs.Ref> refs) {

    Candidate(
        long seq,
        String authorId,
        String handle,
        String authorName,
        String text,
        Long turn,
        List<String> targetAgents,
        List<String> mentions,
        Instant at) {
      this(seq, authorId, handle, authorName, text, turn, targetAgents, mentions, at, List.of());
    }

    TurnStore.WaitingMessage asWaiting(boolean agentReply) {
      return new TurnStore.WaitingMessage(
          seq,
          authorId,
          agentReply ? authorId : handle,
          agentReply ? Harnesses.displayName(authorId) : authorName,
          text,
          agentReply ? List.of() : refs);
    }
  }

  record QueuedAgent(AgentHanded agent, Candidate earliestMessage, int mentionIndex) {}

  record Selected(AgentHanded agent, List<TurnStore.WaitingMessage> messages) {}

  private TurnRouting() {}

  static List<AgentHanded> parseAgentHanded(String raw) {
    if (raw == null || raw.isEmpty()) {
      return List.of();
    }
    var result = new ArrayList<AgentHanded>();
    for (var entry : raw.split(",")) {
      var parts = entry.split(":");
      var priority = parts.length > 3 ? Long.parseLong(parts[3]) : 0L;
      result.add(
          new AgentHanded(parts[0], Long.parseLong(parts[1]), Long.parseLong(parts[2]), priority));
    }
    result.sort(
        (left, right) -> {
          var cmp = Long.compare(left.joinedAt(), right.joinedAt());
          return cmp != 0 ? cmp : left.agent().compareTo(right.agent());
        });
    return List.copyOf(result);
  }

  static List<QueuedAgent> queuedAgents(
      MessagingAccess access,
      String threadId,
      String activeAgent,
      List<AgentHanded> agents,
      List<Candidate> candidatesNewestFirst) {
    return queuedAgents(
        access, new HashMap<>(), threadId, activeAgent, agents, candidatesNewestFirst);
  }

  static List<QueuedAgent> queuedAgents(
      HashMap<String, Optional<MessagingAccess.DirectAccess>> precomputedByAuthor,
      String threadId,
      String activeAgent,
      List<AgentHanded> agents,
      List<Candidate> candidatesNewestFirst) {
    return queuedAgents(
        null, precomputedByAuthor, threadId, activeAgent, agents, candidatesNewestFirst);
  }

  private static List<QueuedAgent> queuedAgents(
      MessagingAccess access,
      HashMap<String, Optional<MessagingAccess.DirectAccess>> byAuthor,
      String threadId,
      String activeAgent,
      List<AgentHanded> agents,
      List<Candidate> candidatesNewestFirst) {
    var queued = new ArrayList<QueuedAgent>();
    for (var candidate : agents) {
      Candidate earliestMsg = null;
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
        if (earliestMsg == null || msg.seq() < earliestMsg.seq()) {
          earliestMsg = msg;
          earliestIndex = mentionIndex;
        }
      }
      if (earliestMsg != null) {
        queued.add(new QueuedAgent(candidate, earliestMsg, earliestIndex));
      }
    }
    queued.sort(
        (left, right) -> {
          var leftPrio = left.agent().priorityAt() > 0L;
          var rightPrio = right.agent().priorityAt() > 0L;
          if (leftPrio != rightPrio) {
            return leftPrio ? -1 : 1;
          }
          if (leftPrio) {
            var p = Long.compare(right.agent().priorityAt(), left.agent().priorityAt());
            if (p != 0) {
              return p;
            }
          }
          var seqCmp = Long.compare(left.earliestMessage().seq(), right.earliestMessage().seq());
          if (seqCmp != 0) {
            return seqCmp;
          }
          var idxCmp = Integer.compare(left.mentionIndex(), right.mentionIndex());
          return idxCmp != 0 ? idxCmp : left.agent().agent().compareTo(right.agent().agent());
        });
    return List.copyOf(queued);
  }

  static Optional<Selected> selectWaiting(
      Sqlite db,
      MessagingAccess access,
      String threadId,
      String activeAgent,
      List<AgentHanded> agents,
      List<Candidate> candidatesNewestFirst) {
    var byAuthor = new HashMap<String, Optional<MessagingAccess.DirectAccess>>();
    var queued =
        queuedAgents(access, byAuthor, threadId, activeAgent, agents, candidatesNewestFirst);
    if (queued.isEmpty()) {
      return Optional.empty();
    }
    var best = queued.getFirst().agent();
    var messages =
        filterHanded(
            db,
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
      Sqlite db,
      MessagingAccess access,
      List<Candidate> candidatesNewestFirst,
      String threadId,
      String agent,
      String activeAgent,
      long after) {
    return filterHanded(
        db, access, new HashMap<>(), candidatesNewestFirst, threadId, agent, activeAgent, after);
  }

  private static List<TurnStore.WaitingMessage> filterHanded(
      Sqlite db,
      MessagingAccess access,
      HashMap<String, Optional<MessagingAccess.DirectAccess>> byAuthor,
      List<Candidate> candidatesNewestFirst,
      String threadId,
      String agent,
      String activeAgent,
      long after) {
    var humanTriggers = new ArrayList<TurnStore.WaitingMessage>();
    var contextReplies = new ArrayList<TurnStore.WaitingMessage>();
    var mentionsBySeq = new HashMap<Long, List<String>>();
    for (var msg : candidatesNewestFirst) {
      if (msg.seq() <= after) {
        continue;
      }
      if (msg.turn() == null) {
        if (targetIndex(msg.targetAgents(), activeAgent, agent) >= 0
            && authorDirects(access, byAuthor, msg.authorId(), threadId, agent, msg.seq())) {
          humanTriggers.add(msg.asWaiting(false));
          if (!msg.mentions().isEmpty()) {
            mentionsBySeq.put(msg.seq(), msg.mentions());
          }
        }
      } else if (!agent.equals(msg.authorId())) {
        contextReplies.add(msg.asWaiting(true));
      }
    }
    if (humanTriggers.isEmpty()) {
      return List.of();
    }
    var expandedTriggers = MentionExpander.expand(db, humanTriggers, mentionsBySeq);
    return batchByTextLimit(expandedTriggers, contextReplies);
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
