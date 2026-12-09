/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.store.Sqlite;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.stream.LongStream;

/**
 * Verifies durable SQLite invariants for {@link TurnModelOracle}: dense message seqs, at most one
 * open turn, agent turn attribution across {@code text}/{@code steps}/{@code ask} messages,
 * closed-turn message ordering and counts, and answer/ask ownership and lifecycle invariants.
 */
final class TurnModelStoreChecks {

  private static final class TurnRow {
    final long turn;
    final String agent;
    final boolean closed;

    TurnRow(long turn, String agent, boolean closed) {
      this.turn = turn;
      this.agent = agent;
      this.closed = closed;
    }
  }

  private static final class StoredMsg {
    final long seq;
    final String authorId;
    final String kind;
    final Long turn;
    final String answered;
    final String withdrawn;

    StoredMsg(
        long seq, String authorId, String kind, Long turn, String answered, String withdrawn) {
      this.seq = seq;
      this.authorId = authorId;
      this.kind = kind;
      this.turn = turn;
      this.answered = answered;
      this.withdrawn = withdrawn;
    }
  }

  private TurnModelStoreChecks() {}

  static void verifyThread(
      String when, Sqlite db, String tid, String threadLabel, String ownerId, Set<String> people) {
    var seqs =
        db.query(
            "SELECT seq FROM messages WHERE thread_id = ? ORDER BY seq ASC",
            row -> row.integer(0),
            tid);
    assertEquals(
        LongStream.rangeClosed(1L, seqs.size()).boxed().toList(),
        seqs,
        when + ": non-dense seqs on " + threadLabel);

    var openCount =
        db.queryOne(
                "SELECT COUNT(*) FROM thread_turns WHERE thread_id = ? AND ended_at IS NULL",
                row -> row.integer(0),
                tid)
            .orElseThrow();
    assertTrue(openCount <= 1L, when + ": more than one open turn on " + threadLabel);

    var turnsByNum = new HashMap<Long, TurnRow>();
    for (var row :
        db.query(
            "SELECT turn, agent, ended_at IS NOT NULL FROM thread_turns WHERE thread_id = ?",
            r -> new TurnRow(r.integer(0), r.text(1), r.integer(2) != 0),
            tid)) {
      turnsByNum.put(row.turn, row);
    }
    var allMessages =
        db.query(
            "SELECT seq, author_id, kind, turn,"
                + " json_extract(detail, '$.ask.answered'),"
                + " json_extract(detail, '$.ask.withdrawn')"
                + " FROM messages WHERE thread_id = ? ORDER BY seq ASC",
            r ->
                new StoredMsg(
                    r.integer(0),
                    r.text(1),
                    r.text(2),
                    r.isNull(3) ? null : r.integer(3),
                    r.text(4),
                    r.text(5)),
            tid);
    verifyAgentTurnAttribution(when, threadLabel, people, turnsByNum, allMessages);
    for (var row : turnsByNum.values()) {
      if (row.closed) {
        verifyClosedTurn(when, threadLabel, row.turn, allMessages);
      }
    }
    verifyAsksAndAnswers(when, db, tid, threadLabel, ownerId, openCount);
  }

  private static void verifyAgentTurnAttribution(
      String when,
      String threadLabel,
      Set<String> people,
      Map<Long, TurnRow> turnsByNum,
      List<StoredMsg> allMessages) {
    var maxTurn = 0L;
    for (var msg : allMessages) {
      if (!isAgentTurnMessage(msg, people)) {
        continue;
      }
      assertTrue(
          msg.turn != null,
          when + ": agent " + msg.kind + " seq " + msg.seq + " on " + threadLabel + " has no turn");
      var turnRow = turnsByNum.get(msg.turn);
      assertTrue(
          turnRow != null,
          when
              + ": agent "
              + msg.kind
              + " seq "
              + msg.seq
              + " on "
              + threadLabel
              + " names unknown turn "
              + msg.turn);
      assertEquals(
          turnRow.agent,
          msg.authorId,
          when
              + ": agent "
              + msg.kind
              + " seq "
              + msg.seq
              + " on "
              + threadLabel
              + " author does not match turn "
              + msg.turn);
      assertTrue(
          msg.turn >= maxTurn,
          when
              + ": agent "
              + msg.kind
              + " seq "
              + msg.seq
              + " on "
              + threadLabel
              + " turn "
              + msg.turn
              + " precedes earlier turn "
              + maxTurn);
      maxTurn = msg.turn;
      verifyTurnMessageState(when, threadLabel, msg, turnRow);
    }
  }

  private static boolean isAgentTurnMessage(StoredMsg msg, Set<String> people) {
    return "steps".equals(msg.kind)
        || "ask".equals(msg.kind)
        || ("text".equals(msg.kind) && !people.contains(msg.authorId));
  }

  private static void verifyTurnMessageState(
      String when, String threadLabel, StoredMsg msg, TurnRow turnRow) {
    if ("text".equals(msg.kind) || "steps".equals(msg.kind)) {
      assertTrue(
          turnRow.closed,
          when
              + ": agent "
              + msg.kind
              + " seq "
              + msg.seq
              + " on "
              + threadLabel
              + " belongs to open turn "
              + msg.turn);
    }
    if ("ask".equals(msg.kind) && turnRow.closed) {
      assertTrue(
          msg.answered != null || msg.withdrawn != null,
          when
              + ": ask seq "
              + msg.seq
              + " on closed turn "
              + msg.turn
              + " of "
              + threadLabel
              + " remained open");
    }
  }

  private static void verifyClosedTurn(
      String when, String threadLabel, long turnNum, List<StoredMsg> allMessages) {
    var textCount = 0;
    var stepsCount = 0;
    var lastTextSeq = -1L;
    var firstStepsSeq = Long.MAX_VALUE;
    for (var m : allMessages) {
      if (!Long.valueOf(turnNum).equals(m.turn)) {
        continue;
      }
      if ("text".equals(m.kind)) {
        textCount++;
        lastTextSeq = m.seq;
      } else if ("steps".equals(m.kind)) {
        stepsCount++;
        firstStepsSeq = Math.min(firstStepsSeq, m.seq);
      }
    }
    assertTrue(
        textCount <= 1,
        when + ": turn " + turnNum + " on " + threadLabel + " left " + textCount + " text msgs");
    assertTrue(
        stepsCount <= 1,
        when + ": turn " + turnNum + " on " + threadLabel + " left " + stepsCount + " steps msgs");
    if (textCount == 1 && stepsCount == 1) {
      assertTrue(
          lastTextSeq < firstStepsSeq,
          when + ": text must precede steps on turn " + turnNum + " of " + threadLabel);
    }
  }

  private static void verifyAsksAndAnswers(
      String when, Sqlite db, String tid, String threadLabel, String ownerId, long openCount) {
    var answerAuthors =
        db.query(
            "SELECT author_id, json_extract(detail, '$.answer.ask') FROM messages"
                + " WHERE thread_id = ? AND kind = 'answer'",
            row -> Map.entry(row.text(0), row.text(1)),
            tid);
    var answeredAsks = new HashSet<String>();
    for (var ans : answerAuthors) {
      assertEquals(
          ownerId, ans.getKey(), when + ": non-owner authored an answer on " + threadLabel);
      assertTrue(
          answeredAsks.add(ans.getValue()),
          when + ": ask " + ans.getValue() + " answered more than once on " + threadLabel);
    }
    if (openCount == 0L) {
      var openAsks =
          db.queryOne(
                  "SELECT COUNT(*) FROM messages WHERE thread_id = ? AND kind = 'ask'"
                      + " AND json_extract(detail, '$.ask.answered') IS NULL"
                      + " AND json_extract(detail, '$.ask.withdrawn') IS NULL",
                  row -> row.integer(0),
                  tid)
              .orElseThrow();
      assertEquals(0L, openAsks, when + ": open ask remained with no open turn on " + threadLabel);
    }
  }
}
