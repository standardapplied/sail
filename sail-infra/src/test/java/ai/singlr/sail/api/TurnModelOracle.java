/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.harness.HarnessChat;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.ThreadStore;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.stream.LongStream;

/**
 * Independent model oracle and invariant verifier for {@link ThreadTurnsModelTest}: tracks
 * membership, participants, owner state, agent tenure and direction independently of the store's
 * SQL, and checks every batch written to fake harnesses, every interrupt and every closed turn.
 */
final class TurnModelOracle {

  static final class PostedHuman {
    private final long seq;
    private final String authorId;
    private final String authorName;
    private final String clientId;
    private final String text;
    private final ThreadStore.ReplyWhen when;
    private final List<String> mentions;

    PostedHuman(
        long seq,
        String authorId,
        String authorName,
        String clientId,
        String text,
        ThreadStore.ReplyWhen when,
        List<String> mentions) {
      this.seq = seq;
      this.authorId = authorId;
      this.authorName = authorName;
      this.clientId = clientId;
      this.text = text;
      this.when = when;
      this.mentions = mentions;
    }

    long seq() {
      return seq;
    }

    String authorId() {
      return authorId;
    }

    String authorName() {
      return authorName;
    }

    String clientId() {
      return clientId;
    }

    String text() {
      return text;
    }

    ThreadStore.ReplyWhen when() {
      return when;
    }

    List<String> mentions() {
      return mentions;
    }
  }

  static final class ProcessTrack {
    final String threadId;
    final String session;
    int seenWritten;
    boolean initSent;

    ProcessTrack(String threadId, String session) {
      this.threadId = threadId;
      this.session = session;
    }
  }

  private final String ownerId;
  private final String openThread;
  private final List<String> threadIds;
  private final Set<String> channelMembers = new HashSet<>();
  private final Map<String, Set<String>> participants = new HashMap<>();
  private final Map<String, String> modelAgent = new HashMap<>();
  private final Map<String, ThreadStore.Direct> modelDirect = new HashMap<>();
  private final Map<String, Long> modelJoinedAt = new HashMap<>();
  private final Map<String, List<PostedHuman>> humanMessages = new HashMap<>();
  private final Map<String, Set<Long>> handedWithoutRestart = new HashMap<>();
  private final Map<String, Long> lastHandedSeq = new HashMap<>();
  private final Map<FakeAgentProcess.Fake, ProcessTrack> tracks = new HashMap<>();
  private final Map<String, Integer> linesWhileStopped = new HashMap<>();
  private final Map<String, Integer> startsWhileStopped = new HashMap<>();
  private boolean ownerActive = true;

  TurnModelOracle(
      String ownerId,
      String participantId,
      List<String> everyone,
      String openThread,
      String restrictedThread) {
    this.ownerId = ownerId;
    this.openThread = openThread;
    this.threadIds = List.of(openThread, restrictedThread);
    channelMembers.addAll(everyone);
    for (var tid : threadIds) {
      modelDirect.put(tid, ThreadStore.Direct.PARTICIPANTS);
      modelJoinedAt.put(tid, Long.MAX_VALUE);
      handedWithoutRestart.put(tid, new HashSet<>());
      lastHandedSeq.put(tid, 0L);
      humanMessages.put(tid, new ArrayList<>());
    }
    participants.put(openThread, new HashSet<>(Set.of(ownerId)));
    participants.put(restrictedThread, new HashSet<>(Set.of(ownerId, participantId)));
    humanMessages
        .get(openThread)
        .add(
            new PostedHuman(
                1L,
                ownerId,
                "Sam",
                "th-open",
                "Opening open",
                ThreadStore.ReplyWhen.NOW,
                List.of()));
    humanMessages
        .get(restrictedThread)
        .add(
            new PostedHuman(
                1L,
                ownerId,
                "Sam",
                "th-secret",
                "Opening secret",
                ThreadStore.ReplyWhen.NOW,
                List.of()));
  }

  boolean ownerActive() {
    return ownerActive;
  }

  void setOwnerActive(boolean active) {
    this.ownerActive = active;
  }

  Set<String> channelMembers() {
    return channelMembers;
  }

  Set<String> participants(String tid) {
    return participants.get(tid);
  }

  void leaveChannel(String memberId) {
    channelMembers.remove(memberId);
    participants.values().forEach(set -> set.remove(memberId));
  }

  String agent(String tid) {
    return modelAgent.get(tid);
  }

  void setAgent(String tid, String agent, long joinedAt) {
    if (agent == null) {
      modelAgent.remove(tid);
      modelJoinedAt.put(tid, Long.MAX_VALUE);
    } else {
      modelAgent.put(tid, agent);
      modelJoinedAt.put(tid, joinedAt);
    }
  }

  void setDirect(String tid, ThreadStore.Direct direct) {
    modelDirect.put(tid, direct);
  }

  void recordPost(String tid, PostedHuman msg) {
    humanMessages.get(tid).add(msg);
  }

  PostedHuman lastPostBy(String tid, String author) {
    var list = humanMessages.get(tid);
    for (var i = list.size() - 1; i >= 0; i--) {
      if (list.get(i).authorId().equals(author) && list.get(i).seq() > 1L) {
        return list.get(i);
      }
    }
    return null;
  }

  void onRestart() {
    handedWithoutRestart.values().forEach(Set::clear);
    lastHandedSeq.replaceAll((k, v) -> 0L);
  }

  ProcessTrack track(FakeAgentProcess.Fake fake) {
    return tracks.get(fake);
  }

  void registerProcesses(ChatBench chat, Map<String, FakeAgentProcess.Fake> activeProcess) {
    for (var i = 0; i < chat.processes.processes.size(); i++) {
      var fake = chat.processes.processes.get(i);
      if (tracks.containsKey(fake)) {
        continue;
      }
      var started = chat.processes.starts.get(i);
      var session = Path.of(started.pidFile()).getParent().getFileName().toString();
      var threadId = chat.store.find(session).orElseThrow().thread();
      tracks.put(fake, new ProcessTrack(threadId, session));
      if (!fake.stdinClosed() && chat.processes.container().alive(fake.runId)) {
        activeProcess.put(threadId, fake);
      }
    }
  }

  boolean seesThread(String person, String tid) {
    if (!channelMembers.contains(person)) {
      return false;
    }
    return openThread.equals(tid) || participants.get(tid).contains(person);
  }

  boolean ownerActs(String tid) {
    return ownerActive && seesThread(ownerId, tid);
  }

  /** Independent reading of the direction rule, written without touching store SQL. */
  boolean mayDirect(String person, String tid) {
    if (!seesThread(person, tid)) {
      return false;
    }
    var agent = modelAgent.get(tid);
    if (agent == null || !ownerActs(tid)) {
      return false;
    }
    if (person.equals(ownerId)) {
      return true;
    }
    var asks = Harnesses.of(agent).chat().map(HarnessChat::asks).orElse(false);
    return asks && modelDirect.get(tid) == ThreadStore.Direct.PARTICIPANTS;
  }

  void snapshotStoppedOwners() {
    linesWhileStopped.clear();
    startsWhileStopped.clear();
    for (var tid : threadIds) {
      if (!ownerActs(tid)) {
        linesWhileStopped.put(tid, totalWrittenFor(tid));
        startsWhileStopped.put(tid, totalStartsFor(tid));
      }
    }
  }

  void checkStoppedOwners(String when) {
    for (var entry : linesWhileStopped.entrySet()) {
      var tid = entry.getKey();
      if (ownerActs(tid)) {
        continue;
      }
      assertEquals(
          entry.getValue(),
          totalWrittenFor(tid),
          when + ": after owner stopped acting, no line may be written to " + thName(tid));
      assertEquals(
          startsWhileStopped.get(tid),
          totalStartsFor(tid),
          when + ": after owner stopped acting, no process may start for " + thName(tid));
    }
  }

  @SuppressWarnings("unchecked")
  void inspectAllWritten(String when) {
    for (var entry : tracks.entrySet()) {
      var fake = entry.getKey();
      var track = entry.getValue();
      while (track.seenWritten < fake.written.size()) {
        var raw = fake.written.get(track.seenWritten++);
        var parsed = YamlUtil.parseMap(raw);
        if (!"user".equals(String.valueOf(parsed.get("type")))) {
          continue;
        }
        var message = (Map<String, Object>) parsed.get("message");
        var content = message.get("content");
        var text =
            content instanceof List<?> blocks
                ? ((Map<String, Object>) blocks.getFirst()).get("text").toString()
                : content.toString();
        verifyHandedBatch(when, track.threadId, text);
      }
    }
  }

  int interruptsFor(String tid) {
    var count = 0;
    for (var entry : tracks.entrySet()) {
      if (!entry.getValue().threadId.equals(tid)) {
        continue;
      }
      for (var line : entry.getKey().written) {
        if ("control_request".equals(YamlUtil.parseMap(line).get("type"))) {
          count++;
        }
      }
    }
    return count;
  }

  void verifyStoreAndProcessInvariants(String when, ChatBench chat) {
    for (var tid : threadIds) {
      verifyThreadStoreState(when, chat.db, tid);
      var liveProcesses =
          tracks.entrySet().stream()
              .filter(e -> e.getValue().threadId.equals(tid))
              .filter(
                  e ->
                      !e.getKey().stdinClosed()
                          && chat.processes.container().alive(e.getKey().runId))
              .count();
      assertTrue(liveProcesses <= 1L, when + ": more than one live fake process on " + thName(tid));
    }
  }

  private void verifyThreadStoreState(String when, Sqlite db, String tid) {
    var seqs =
        db.query(
            "SELECT seq FROM messages WHERE thread_id = ? ORDER BY seq ASC",
            row -> row.integer(0),
            tid);
    assertEquals(
        LongStream.rangeClosed(1L, seqs.size()).boxed().toList(),
        seqs,
        when + ": non-dense seqs on " + thName(tid));

    var openCount =
        db.queryOne(
                "SELECT COUNT(*) FROM thread_turns WHERE thread_id = ? AND ended_at IS NULL",
                row -> row.integer(0),
                tid)
            .orElseThrow();
    assertTrue(openCount <= 1L, when + ": more than one open turn on " + thName(tid));

    var closedTurns =
        db.query(
            "SELECT turn FROM thread_turns WHERE thread_id = ? AND ended_at IS NOT NULL",
            row -> row.integer(0),
            tid);
    for (var turnNum : closedTurns) {
      verifyClosedTurn(when, db, tid, turnNum);
    }
  }

  private void verifyClosedTurn(String when, Sqlite db, String tid, long turnNum) {
    var msgs =
        db.query(
            "SELECT seq, kind FROM messages WHERE thread_id = ? AND turn = ? ORDER BY seq ASC",
            row -> Map.entry(row.integer(0), row.text(1)),
            tid,
            turnNum);
    var textCount = 0;
    var stepsCount = 0;
    var lastTextSeq = -1L;
    var firstStepsSeq = Long.MAX_VALUE;
    for (var m : msgs) {
      if ("text".equals(m.getValue())) {
        textCount++;
        lastTextSeq = m.getKey();
      } else if ("steps".equals(m.getValue())) {
        stepsCount++;
        firstStepsSeq = Math.min(firstStepsSeq, m.getKey());
      }
    }
    assertTrue(textCount <= 1, when + ": turn " + turnNum + " left " + textCount + " text msgs");
    assertTrue(stepsCount <= 1, when + ": turn " + turnNum + " left " + stepsCount + " steps msgs");
    if (textCount == 1 && stepsCount == 1) {
      assertTrue(
          lastTextSeq < firstStepsSeq, when + ": text must precede steps on turn " + turnNum);
    }
  }

  private void verifyHandedBatch(String when, String tid, String content) {
    assertTrue(
        ownerActs(tid),
        when + ": batch written to " + thName(tid) + " while owner cannot act: " + content);
    var parts = content.split("\n\n");
    var anyMayDirect = false;
    var prevSeq = lastHandedSeq.get(tid);
    var joinedAt = modelJoinedAt.get(tid);
    for (var part : parts) {
      var matched = matchHumanMessage(tid, part);
      assertTrue(
          matched != null,
          when
              + ": batch piece did not match '<authorName>: <text>' on "
              + thName(tid)
              + ": "
              + part);
      assertTrue(
          matched.seq() > joinedAt,
          when + ": message seq " + matched.seq() + " predates agent join " + joinedAt);
      assertTrue(
          matched.seq() > prevSeq,
          when
              + ": batch not in seq order ("
              + prevSeq
              + " then "
              + matched.seq()
              + ") content="
              + content);
      assertTrue(
          handedWithoutRestart.get(tid).add(matched.seq()),
          when
              + ": message seq "
              + matched.seq()
              + " handed twice without restart on "
              + thName(tid));
      prevSeq = matched.seq();
      if (mayDirect(matched.authorId(), tid)) {
        anyMayDirect = true;
      }
    }
    assertTrue(
        anyMayDirect,
        when + ": batch on " + thName(tid) + " contained no message from a director: " + content);
    lastHandedSeq.put(tid, prevSeq);
  }

  private PostedHuman matchHumanMessage(String tid, String formatted) {
    for (var msg : humanMessages.get(tid)) {
      if ((msg.authorName() + ": " + msg.text()).equals(formatted)) {
        return msg;
      }
    }
    return null;
  }

  private int totalWrittenFor(String tid) {
    return tracks.entrySet().stream()
        .filter(e -> e.getValue().threadId.equals(tid))
        .mapToInt(e -> e.getKey().written.size())
        .sum();
  }

  private int totalStartsFor(String tid) {
    return (int) tracks.values().stream().filter(t -> t.threadId.equals(tid)).count();
  }

  String thName(String tid) {
    return openThread.equals(tid) ? "open" : "restricted";
  }
}
