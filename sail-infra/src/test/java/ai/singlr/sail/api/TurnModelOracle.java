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
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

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
    private final ThreadMessages.ReplyWhen when;
    private final List<String> mentions;

    PostedHuman(
        long seq,
        String authorId,
        String authorName,
        String clientId,
        String text,
        ThreadMessages.ReplyWhen when,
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

    ThreadMessages.ReplyWhen when() {
      return when;
    }

    List<String> mentions() {
      return mentions;
    }
  }

  static final class ProcessTrack {
    final String threadId;
    final String session;
    final String agent;
    int seenWritten;
    boolean initSent;

    ProcessTrack(String threadId, String session, String agent) {
      this.threadId = threadId;
      this.session = session;
      this.agent = agent;
    }
  }

  private final String ownerId;
  private final String openThread;
  private final List<String> threadIds;
  private final Set<String> people;
  private final Set<String> channelMembers = new HashSet<>();
  private final Map<String, Set<String>> participants = new HashMap<>();
  private final Map<String, List<String>> modelAgents = new HashMap<>();
  private final Map<String, String> modelAgent = new HashMap<>();
  private final Map<String, ThreadAgents.Direct> modelDirect = new HashMap<>();
  private final Map<String, Long> modelDirectSince = new HashMap<>();
  private final Map<String, Map<String, Long>> modelJoinedAt = new HashMap<>();
  private final Map<String, List<PostedHuman>> humanMessages = new HashMap<>();
  private final Map<String, Map<String, Set<Long>>> handedWithoutRestart = new HashMap<>();
  private final Map<String, Map<String, Long>> lastHandedSeq = new HashMap<>();
  private final Map<FakeAgentProcess.Fake, ProcessTrack> tracks = new HashMap<>();
  private final Map<String, Integer> linesWhileStopped = new HashMap<>();
  private final Map<String, Integer> startsWhileStopped = new HashMap<>();
  private final Set<String> ownerAnsweredRequests = new HashSet<>();
  private final Set<String> harnessAnsweredRequests = new HashSet<>();
  private boolean ownerActive = true;
  private int codexOwnerTurns;

  TurnModelOracle(
      String ownerId,
      String participantId,
      List<String> everyone,
      String openThread,
      String restrictedThread) {
    this.ownerId = ownerId;
    this.openThread = openThread;
    this.threadIds = List.of(openThread, restrictedThread);
    this.people = Set.copyOf(everyone);
    channelMembers.addAll(everyone);
    for (var tid : threadIds) {
      modelAgents.put(tid, new ArrayList<>());
      modelDirect.put(tid, ThreadAgents.Direct.OWNER);
      modelDirectSince.put(tid, 0L);
      modelJoinedAt.put(tid, new HashMap<>());
      handedWithoutRestart.put(tid, new HashMap<>());
      lastHandedSeq.put(tid, new HashMap<>());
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
                ThreadMessages.ReplyWhen.NOW,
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
                ThreadMessages.ReplyWhen.NOW,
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

  List<String> agents(String tid) {
    return List.copyOf(modelAgents.get(tid));
  }

  void addAgent(String tid, String agent, long joinedAt) {
    var list = modelAgents.get(tid);
    if (!list.contains(agent)) {
      list.add(agent);
      modelJoinedAt.get(tid).put(agent, joinedAt);
      handedWithoutRestart.get(tid).put(agent, new HashSet<>());
      lastHandedSeq.get(tid).put(agent, 0L);
    }
    modelAgent.put(tid, agent);
  }

  void setActiveAgent(String tid, String agent) {
    modelAgent.put(tid, agent);
  }

  void removeAgent(String tid, String agent) {
    var list = modelAgents.get(tid);
    list.remove(agent);
    modelJoinedAt.get(tid).remove(agent);
    handedWithoutRestart.get(tid).remove(agent);
    lastHandedSeq.get(tid).remove(agent);
    if (agent.equals(modelAgent.get(tid))) {
      if (list.isEmpty()) {
        modelAgent.remove(tid);
      } else {
        modelAgent.put(tid, list.getLast());
      }
    }
  }

  /** The owner set {@code direct} when the thread's newest message was {@code lastSeq}. */
  void setDirect(String tid, ThreadAgents.Direct direct, long lastSeq) {
    if (modelDirect.put(tid, direct) != direct) {
      modelDirectSince.put(tid, lastSeq);
    }
  }

  int codexOwnerTurns() {
    return codexOwnerTurns;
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
    handedWithoutRestart.values().forEach(perAgent -> perAgent.values().forEach(Set::clear));
    lastHandedSeq.values().forEach(perAgent -> perAgent.replaceAll((k, v) -> 0L));
  }

  ProcessTrack track(FakeAgentProcess.Fake fake) {
    return tracks.get(fake);
  }

  void registerProcesses(
      ChatBench chat, Map<String, Map<String, FakeAgentProcess.Fake>> activeProcesses) {
    for (var i = 0; i < chat.processes.processes.size(); i++) {
      var fake = chat.processes.processes.get(i);
      if (tracks.containsKey(fake)) {
        continue;
      }
      var started = chat.processes.starts.get(i);
      var session = Path.of(started.pidFile()).getParent().getFileName().toString();
      var found = chat.store.find(session).orElseThrow();
      tracks.put(fake, new ProcessTrack(found.thread(), session, found.harness()));
      if (!fake.stdinClosed() && chat.processes.container().alive(fake.runId)) {
        activeProcesses
            .computeIfAbsent(found.thread(), ignored -> new HashMap<>())
            .put(found.harness(), fake);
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

  /** Independent reading of the direction rule for a specific agent. */
  boolean mayDirect(String person, String tid, String agent) {
    if (!seesThread(person, tid) || agent == null || !ownerActs(tid)) {
      return false;
    }
    if (person.equals(ownerId)) {
      return true;
    }
    return asks(agent) && modelDirect.get(tid) == ThreadAgents.Direct.PARTICIPANTS;
  }

  /** Independent reading of who puts an agent in a thread: only someone who would direct it. */
  boolean mayAdd(String person, String tid, String agent) {
    return mayDirect(person, tid, agent);
  }

  /**
   * Independent reading of what {@code agent} is handed: a message of someone who directs it, and
   * of anyone but the owner only one written after the owner last changed who directs.
   */
  private boolean hands(PostedHuman msg, String tid, String agent) {
    return mayDirect(msg.authorId(), tid, agent)
        && (msg.authorId().equals(ownerId) || msg.seq() > modelDirectSince.get(tid));
  }

  private static boolean asks(String agent) {
    return Harnesses.of(agent).chat().map(HarnessChat::asks).orElse(false);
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

  void allowOwnerAnswer(String requestId) {
    ownerAnsweredRequests.add(requestId);
  }

  int answerLinesFor(String tid) {
    var count = 0;
    for (var entry : tracks.entrySet()) {
      if (!entry.getValue().threadId.equals(tid)) {
        continue;
      }
      for (var line : entry.getKey().written) {
        if ("control_response".equals(YamlUtil.parseMap(line).get("type"))) {
          count++;
        }
      }
    }
    return count;
  }

  @SuppressWarnings("unchecked")
  void inspectAllWritten(String when) {
    for (var entry : tracks.entrySet()) {
      var fake = entry.getKey();
      var track = entry.getValue();
      while (track.seenWritten < fake.written.size()) {
        var raw = fake.written.get(track.seenWritten++);
        var parsed = YamlUtil.parseMap(raw);
        var type = String.valueOf(parsed.get("type"));
        if ("control_response".equals(type)) {
          var response = (Map<String, Object>) parsed.get("response");
          var reqId = String.valueOf(response.get("request_id"));
          assertTrue(
              ownerAnsweredRequests.contains(reqId),
              when + ": harness received answer for " + reqId + " without owner answer");
          assertTrue(
              harnessAnsweredRequests.add(reqId),
              when + ": harness received more than one answer for " + reqId);
          continue;
        }
        if ("turn/start".equals(parsed.get("method"))) {
          var params = (Map<String, Object>) parsed.get("params");
          var input = (List<Map<String, Object>>) params.get("input");
          verifyHandedBatch(
              when, track.threadId, track.agent, String.valueOf(input.getFirst().get("text")));
          continue;
        }
        if (!"user".equals(type)) {
          continue;
        }
        var message = (Map<String, Object>) parsed.get("message");
        var content = message.get("content");
        var text =
            content instanceof List<?> blocks
                ? ((Map<String, Object>) blocks.getFirst()).get("text").toString()
                : content.toString();
        verifyHandedBatch(when, track.threadId, track.agent, text);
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
        var parsed = YamlUtil.parseMap(line);
        if ("control_request".equals(parsed.get("type"))
            || "turn/interrupt".equals(parsed.get("method"))) {
          count++;
        }
      }
    }
    return count;
  }

  void verifyStoreAndProcessInvariants(String when, ChatBench chat) {
    for (var tid : threadIds) {
      TurnModelStoreChecks.verifyThread(when, chat.db, tid, thName(tid), ownerId, people);
      var liveByHarness = new HashMap<String, Integer>();
      for (var entry : tracks.entrySet()) {
        if (!entry.getValue().threadId.equals(tid)) {
          continue;
        }
        if (!entry.getKey().stdinClosed()
            && chat.processes.container().alive(entry.getKey().runId)) {
          liveByHarness.merge(entry.getValue().agent, 1, Integer::sum);
        }
      }
      for (var count : liveByHarness.entrySet()) {
        assertTrue(
            count.getValue() <= 1,
            when
                + ": more than one live fake process for "
                + count.getKey()
                + " on "
                + thName(tid));
      }
    }
  }

  private void verifyHandedBatch(String when, String tid, String agent, String content) {
    assertTrue(
        ownerActs(tid),
        when + ": batch written to " + thName(tid) + " while owner cannot act: " + content);
    var parts = content.split("\n\n");
    var prevSeq = lastHandedSeq.get(tid).getOrDefault(agent, 0L);
    var joinedAt = modelJoinedAt.get(tid).getOrDefault(agent, Long.MAX_VALUE);
    var handedSet =
        handedWithoutRestart.get(tid).computeIfAbsent(agent, ignored -> new HashSet<>());
    var humanPieces = 0;
    for (var part : parts) {
      var matched = matchHumanMessage(tid, part);
      if (matched == null) {
        assertTrue(
            isOtherAgentReply(agent, part),
            when
                + ": batch piece did not match human or other-agent format on "
                + thName(tid)
                + " for "
                + agent
                + ": "
                + part);
        continue;
      }
      humanPieces++;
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
          handedSet.add(matched.seq()),
          when
              + ": message seq "
              + matched.seq()
              + " handed twice without restart to "
              + agent
              + " on "
              + thName(tid));
      prevSeq = matched.seq();
      assertTrue(
          hands(matched, tid, agent),
          when
              + ": batch on "
              + thName(tid)
              + " for "
              + agent
              + " held a message of someone who does not direct the agent, or a comment made"
              + " before its author did: "
              + part);
    }
    assertTrue(
        humanPieces > 0,
        when + ": batch to " + agent + " on " + thName(tid) + " had no directing human message");
    if ("codex".equals(agent)) {
      codexOwnerTurns++;
    }
    lastHandedSeq.get(tid).put(agent, prevSeq);
  }

  private static boolean isOtherAgentReply(String recipientAgent, String formatted) {
    for (var other : List.of("claude-code", "codex")) {
      if (other.equals(recipientAgent)) {
        continue;
      }
      var prefix = "@" + other + " (" + Harnesses.displayName(other) + "): ";
      if (formatted.startsWith(prefix)) {
        return true;
      }
    }
    return false;
  }

  private PostedHuman matchHumanMessage(String tid, String formatted) {
    for (var msg : humanMessages.get(tid)) {
      var header =
          "@" + msg.authorName().toLowerCase(Locale.ROOT) + " (" + msg.authorName() + "): ";
      if ((header + msg.text()).equals(formatted)) {
        return msg;
      }
    }
    return null;
  }

  int totalWrittenFor(String tid) {
    return tracks.entrySet().stream()
        .filter(e -> e.getValue().threadId.equals(tid))
        .mapToInt(e -> e.getKey().written.size())
        .sum();
  }

  int totalStartsFor(String tid) {
    return (int) tracks.values().stream().filter(t -> t.threadId.equals(tid)).count();
  }

  String thName(String tid) {
    return openThread.equals(tid) ? "open" : "restricted";
  }
}
