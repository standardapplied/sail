/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static ai.singlr.sail.api.ChatBench.line;
import static ai.singlr.sail.api.ChatBench.over;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.nio.file.Path;
import java.security.SecureRandom;
import java.time.Clock;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.stream.LongStream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Seeded, deterministic model test of agent turns in threads ({@link ThreadTurns}, {@link
 * ThreadTurnTap}, {@link ChatHost}, {@link TurnStore}, {@link StreamHub}) across 3 people (owner,
 * participant, channel member outside the restricted thread) with 2 devices each, a channel-visible
 * thread and a restricted thread, both Claude Code (which asks) and Codex (which never asks and is
 * owner-directed alone regardless of {@code direct}), and random messaging, agent addition/removal/
 * swapping, direction, membership, owner-disable, harness, reconnect and server-restart operations.
 * The model disables {@link TurnWords}'s background window thread with a throwing delay so tests
 * never race a timer; instead, mid-turn words are flushed synchronously by advancing the manual
 * clock by {@link LiveMembers#DELTA_WINDOW} and calling {@link ThreadTurnTap#ending}, while closing
 * words are flushed by {@link ChatLog} immediately before {@link ThreadTurnTap#closed}. Every
 * failure prints its seed and operations ({@code -Dsail.thread-turns-model.seed=<seed>}).
 */
class ThreadTurnsModelTest {

  private static final String INIT = line("04b-set-permission-mode-and-background-task", 148);
  private static final String TEXT_STARTS = line("01-baseline-live-flags", 20);
  private static final String TEXT = line("01-baseline-live-flags", 21);
  private static final String CALLS = line("01-baseline-live-flags", 13);
  private static final String RETURNS = line("01-baseline-live-flags", 17);
  private static final String CANCELLABLE = line("04a-cancel-request-by-interrupt", 16);
  private static final String CANCELS = line("04a-cancel-request-by-interrupt", 20);
  private static final String ENDS = line("02b-relay-stdio", 138);
  private static final List<String> AGENTS = List.of("claude-code", "codex");
  private static final int OPS = 26;
  private static final List<Long> PINNED = LongStream.rangeClosed(1, 1_000).boxed().toList();

  @TempDir Path dir;
  private ChatBench chat;
  private CodexModelHarness codex;
  private Clock savedClock;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    chat = new ChatBench(dir);
    CodexModelHarness.install(chat);
    codex = new CodexModelHarness();
    codex.attachTo(chat);
    DateTimeUtils.clock = chat.clock.withZone(ZoneOffset.UTC);
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    chat.close();
  }

  @Test
  void everyInvariantHoldsAcrossAllPinnedSeeds() {
    var totals = new int[2];
    for (var seed : PINNED) {
      var counts = runSeed(seed);
      totals[0] += counts[0];
      totals[1] += counts[1];
    }
    System.out.println(
        "  [thread-turns-model] pinned seeds codexOwnerTurns="
            + totals[0]
            + " codexParticipantRefusals="
            + totals[1]);
    assertTrue(
        totals[0] > 0, "pinned seeds must start at least one Codex turn directed by the owner");
    assertTrue(
        totals[1] > 0, "pinned seeds must refuse at least one participant's message under Codex");
  }

  @Test
  void everyInvariantHoldsOnFreshRandomSeeds() {
    var seed = Long.getLong("sail.thread-turns-model.seed", new SecureRandom().nextLong());
    System.out.println("  [thread-turns-model] the random sequence's seed is " + seed);
    for (var round = 0; round < 100; round++) {
      runSeed(seed + round);
    }
  }

  private int[] runSeed(long seed) {
    var ops = new ArrayList<String>();
    var random = new Random(seed);
    var world = new ModelWorld(chat, codex, ops);
    try {
      for (var step = 0; step < OPS; step++) {
        world.step(random, step);
      }
      world.verifyQuiescence();
      return new int[] {world.codexOwnerTurns(), world.codexParticipantRefusals()};
    } catch (AssertionError | RuntimeException e) {
      throw new AssertionError(
          "seed " + seed + " after:\n  " + String.join("\n  ", ops) + "\n" + e.getMessage(), e);
    } finally {
      world.close();
      resetBench();
    }
  }

  private void resetBench() {
    codex.clear();
    chat.processes.starts.clear();
    chat.processes.processes.clear();
    Acting.system(() -> chat.fdes.replicate("sam", null, "Sam", null, "member", "active", null));
    chat.db.transaction(
        () -> {
          chat.db.execute("DELETE FROM chat_items");
          chat.db.execute("DELETE FROM chat_sessions");
          chat.db.execute("DELETE FROM thread_turns");
          chat.db.execute("DELETE FROM messages");
          chat.db.execute("DELETE FROM thread_reads");
          chat.db.execute("DELETE FROM thread_participants");
          chat.db.execute("DELETE FROM threads");
          chat.db.execute("DELETE FROM channel_members");
          chat.db.execute("DELETE FROM channels");
          chat.db.execute("DELETE FROM stream_events");
        });
  }

  private static final class ModelWorld {
    private final List<String> ops;
    private final ChatBench chat;
    private final CodexModelHarness codex;
    private final StreamHub hub;
    private final MessagingRouter.Stores stores;
    private final TurnStore turnStore;
    private final TurnTestExecutor executor;
    private final List<ChatHost> allHosts = new ArrayList<>();
    private final String ownerId;
    private final List<String> everyone;
    private final Map<String, String> names;
    private final String channelId;
    private final List<String> threadIds;
    private final List<TurnModelDevice> devices = new ArrayList<>();
    private final Map<String, Map<String, FakeAgentProcess.Fake>> activeProcesses = new HashMap<>();
    private final Map<String, List<String>> openRequests = new HashMap<>();
    private final Map<String, List<AnswerAttempt>> priorAnswers = new HashMap<>();
    private final TurnModelOracle oracle;

    private ChatHost host;
    private ThreadTurns turns;
    private int opCounter;
    private int codexParticipantRefusals;

    private static final class AnswerAttempt {
      final String askId;
      final String clientId;
      final ChatWire.Reply reply;

      AnswerAttempt(String askId, String clientId, ChatWire.Reply reply) {
        this.askId = askId;
        this.clientId = clientId;
        this.reply = reply;
      }
    }

    ModelWorld(ChatBench chat, CodexModelHarness codex, List<String> ops) {
      this.ops = ops;
      this.chat = chat;
      this.codex = codex;
      this.ownerId = chat.samId;
      var participantId = chat.fdes.byHandle("tom").orElseThrow().id();
      var outsiderId = chat.fdes.byHandle("ada").orElseThrow().id();
      this.everyone = List.of(ownerId, participantId, outsiderId);
      this.names = Map.of(ownerId, "Sam", participantId, "Tom", outsiderId, "Ada");
      this.hub = new StreamHub(StreamHub.Limits.DEFAULT);
      this.stores = MessagingRouter.Stores.open(chat.db, hub, chat.clock);
      this.turnStore = new TurnStore(chat.db, stores.streamLog());
      this.executor = new TurnTestExecutor();
      this.host = chat.restarted();
      this.allHosts.add(host);
      this.turns = buildTurns(host);

      var ch = stores.channels().createChannel(ownerId, "ch-acme", "acme").value();
      this.channelId = ch.id();
      stores.environments().link(channelId, "acme");
      stores.channels().addMember(ownerId, channelId, participantId);
      stores.channels().addMember(ownerId, channelId, outsiderId);

      var open =
          stores
              .threads()
              .createThread(
                  ownerId,
                  channelId,
                  "th-open",
                  "Open",
                  "Opening open",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      var secret =
          stores
              .threads()
              .createThread(
                  ownerId,
                  channelId,
                  "th-secret",
                  "Secret",
                  "Opening secret",
                  ThreadStore.Visibility.RESTRICTED,
                  List.of())
              .value();
      stores.threads().addParticipant(ownerId, secret.id(), participantId);
      BenchComputers.share(chat.db, open.id(), "try");
      BenchComputers.share(chat.db, secret.id(), "try");

      this.threadIds = List.of(open.id(), secret.id());
      this.oracle = new TurnModelOracle(ownerId, participantId, everyone, open.id(), secret.id());

      for (var person : everyone) {
        for (var d = 0; d < 2; d++) {
          var dev = new TurnModelDevice(names.get(person) + "-d" + d, person);
          devices.add(dev);
          if (d == 0) {
            dev.connect(stores, turns);
          }
        }
      }
    }

    private ThreadTurns buildTurns(ChatHost targetHost) {
      var built =
          new ThreadTurns(
              stores,
              turnStore,
              targetHost.forThreads(),
              executor,
              ThreadWorkspaces.holder(new BoxInstances(chat.incus)),
              new FakeComputers().machines(),
              duration -> {
                throw new InterruptedException("model test flushes words synchronously");
              },
              (pass, interval) -> () -> {});
      targetHost.logs().setTap(built.tap());
      hub.onPersonEnded(built::settle);
      return built;
    }

    int codexOwnerTurns() {
      return oracle.codexOwnerTurns();
    }

    int codexParticipantRefusals() {
      return codexParticipantRefusals;
    }

    void step(Random random, int stepIndex) {
      var when = "step " + stepIndex;
      oracle.snapshotStoppedOwners();
      switch (random.nextInt(19)) {
        case 0, 1, 2 -> postMessage(random);
        case 3 -> addAgent(random);
        case 4 -> removeAgent(random);
        case 5 -> swapAgent(random);
        case 6 -> setDirect(random);
        case 7 -> addOrRemoveParticipant(random);
        case 8 -> leaveOrRejoinChannel(random);
        case 9 -> toggleOwnerActive();
        case 10 -> harnessText(random);
        case 11 -> harnessTool(random);
        case 12 -> harnessAsk(random);
        case 13 -> answerAsk(random);
        case 14 -> harnessWithdraw(random);
        case 15 -> harnessEnd(random);
        case 16 -> harnessDie(random);
        case 17 -> interruptThread(random);
        default -> {
          if (random.nextInt(3) == 0) {
            restartServer();
          } else {
            toggleDevice(random);
          }
        }
      }
      settleAll();
      oracle.checkStoppedOwners(when);
      oracle.inspectAllWritten(when);
      drainAndVerifyAll(when);
      oracle.verifyStoreAndProcessInvariants(when, chat);
    }

    void verifyQuiescence() {
      for (var dev : devices) {
        if (!dev.connected() && canConnect(dev.personId())) {
          ops.add("quiescence connect " + dev.label());
          dev.connect(stores, turns);
        }
      }
      drainAndVerifyAll("quiescence");
      oracle.verifyStoreAndProcessInvariants("quiescence", chat);
    }

    void close() {
      for (var dev : devices) {
        dev.disconnect(hub);
      }
      turns.close();
      executor.close();
      hub.close();
      for (var h : allHosts) {
        h.logs().setTap(ChatLog.Tap.NONE);
        h.close();
      }
    }

    private void postMessage(Random random) {
      var tid = pick(random, threadIds);
      var visible = activeVisiblePeople(tid);
      if (visible.isEmpty()) {
        return;
      }
      var author = pick(random, visible);
      var retry = random.nextInt(5) == 0 ? oracle.lastPostBy(tid, author) : null;
      if (retry != null) {
        retryPost(tid, author, retry);
        return;
      }
      var when =
          random.nextBoolean()
              ? ThreadMessages.ReplyWhen.NOW
              : ThreadMessages.ReplyWhen.AFTER_THIS_STEP;
      var mentioned = random.nextInt(3) == 0 ? pick(random, AGENTS) : null;
      var mentions = mentioned != null ? List.of(mentioned) : List.<String>of();
      var cid = "m" + (++opCounter);
      var text = "msg-" + opCounter + " by " + names.get(author);
      var openAgentBefore = openTurnAgent(tid);
      var mayDirectOpenBefore =
          oracle.mayDirect(
              author, tid, openAgentBefore != null ? openAgentBefore : oracle.agent(tid));
      var interruptsBefore = oracle.interruptsFor(tid);
      var startsBefore = oracle.totalStartsFor(tid);
      var writtenBefore = oracle.totalWrittenFor(tid);
      var openBefore = openAgentBefore != null;
      var ownerWaitsBefore = ownerWaits(tid);
      ops.add(
          names.get(author)
              + " post "
              + cid
              + " when="
              + when.wire()
              + " mention="
              + mentioned
              + " on "
              + oracle.thName(tid));
      var joins =
          mentioned != null
              && !oracle.agents(tid).contains(mentioned)
              && oracle.mayAdd(author, tid, mentioned);
      var posted = stores.messages().postMessage(author, tid, cid, text, when, mentions);
      assertTrue(posted.created());
      var msg = posted.value();
      oracle.recordPost(
          tid,
          new TurnModelOracle.PostedHuman(
              msg.seq(), author, names.get(author), cid, text, when, mentions));
      if (joins) {
        oracle.addAgent(tid, mentioned, msg.seq() - 1L);
      } else if (mentioned != null
          && oracle.agents(tid).contains(mentioned)
          && oracle.mayDirect(author, tid, mentioned)) {
        oracle.setActiveAgent(tid, mentioned);
      }
      var targetAgentNow =
          mentioned != null && oracle.agents(tid).contains(mentioned)
              ? mentioned
              : oracle.agent(tid);
      var mayDirectTargetNow = oracle.mayDirect(author, tid, targetAgentNow);
      var mayDirectOpenNow =
          oracle.mayDirect(
              author, tid, openAgentBefore != null ? openAgentBefore : oracle.agent(tid));
      turns.posted(tid, author, when == ThreadMessages.ReplyWhen.NOW);
      settleAll();
      if (when == ThreadMessages.ReplyWhen.NOW && !mayDirectOpenBefore && !mayDirectOpenNow) {
        assertEquals(
            interruptsBefore,
            oracle.interruptsFor(tid),
            "when:now by one who may not direct must write no interrupt");
      }
      if (!author.equals(ownerId)
          && "codex".equals(targetAgentNow)
          && oracle.ownerActs(tid)
          && !openBefore
          && !ownerWaitsBefore) {
        assertFalse(mayDirectTargetNow, "non-owner must never direct Codex");
        assertEquals(
            startsBefore,
            oracle.totalStartsFor(tid),
            "participant post under Codex must not start a process");
        assertEquals(
            writtenBefore,
            oracle.totalWrittenFor(tid),
            "participant post under Codex must not start a turn");
        assertFalse(hasOpenTurn(tid), "participant post under Codex must not open a turn");
        codexParticipantRefusals++;
      }
    }

    private void retryPost(String tid, String author, TurnModelOracle.PostedHuman retry) {
      var interruptsBefore = oracle.interruptsFor(tid);
      ops.add(names.get(author) + " retryPost " + retry.clientId() + " on " + oracle.thName(tid));
      var posted =
          stores
              .messages()
              .postMessage(
                  author, tid, retry.clientId(), retry.text(), retry.when(), retry.mentions());
      assertFalse(posted.created(), "retried client_id must return created=false");
      turns.posted(tid, author, false);
      settleAll();
      assertEquals(
          interruptsBefore,
          oracle.interruptsFor(tid),
          "retried client_id must never write an interrupt");
    }

    private void addAgent(Random random) {
      var tid = pick(random, threadIds);
      var available =
          AGENTS.stream().filter(candidate -> !oracle.agents(tid).contains(candidate)).toList();
      if (available.isEmpty()) {
        return;
      }
      var visible = activeVisiblePeople(tid);
      if (visible.isEmpty()) {
        return;
      }
      var actor = pick(random, visible);
      var agent = pick(random, available);
      ops.add(names.get(actor) + " addAgent " + agent + " on " + oracle.thName(tid));
      if (!oracle.mayAdd(actor, tid, agent)) {
        assertThrows(
            MessagingRefusedException.class, () -> stores.agents().addAgent(actor, tid, agent));
        return;
      }
      var updated = stores.agents().addAgent(actor, tid, agent);
      oracle.addAgent(tid, agent, updated.value().last().seq());
    }

    private void removeAgent(Random random) {
      var tid = pick(random, threadIds);
      var currentAgents = oracle.agents(tid);
      if (currentAgents.isEmpty() || !oracle.ownerActs(tid)) {
        return;
      }
      var target = pick(random, currentAgents);
      ops.add("Sam removeAgent " + target + " on " + oracle.thName(tid));
      stores.agents().removeAgent(ownerId, tid, target);
      oracle.removeAgent(tid, target);
      turns.settle();
    }

    private void swapAgent(Random random) {
      var tid = pick(random, threadIds);
      var current = oracle.agent(tid);
      if (current == null || !oracle.ownerActs(tid)) {
        return;
      }
      var other = "claude-code".equals(current) ? "codex" : "claude-code";
      ops.add("Sam swapAgent " + current + "->" + other + " on " + oracle.thName(tid));
      stores.agents().removeAgent(ownerId, tid, current);
      oracle.removeAgent(tid, current);
      turns.settle();
      settleAll();
      var updated = stores.agents().addAgent(ownerId, tid, other);
      oracle.addAgent(tid, other, updated.value().last().seq());
    }

    private void setDirect(Random random) {
      var tid = pick(random, threadIds);
      if (!oracle.ownerActs(tid)) {
        return;
      }
      var direct =
          random.nextBoolean() ? ThreadAgents.Direct.OWNER : ThreadAgents.Direct.PARTICIPANTS;
      ops.add("Sam setDirect " + direct.wire() + " on " + oracle.thName(tid));
      var set = stores.agents().setDirect(ownerId, tid, direct);
      oracle.setDirect(tid, direct, set.value().last().seq());
    }

    private void addOrRemoveParticipant(Random random) {
      var tid = pick(random, threadIds);
      var visible = activeVisiblePeople(tid);
      if (visible.isEmpty()) {
        return;
      }
      var actor = pick(random, visible);
      if (random.nextBoolean()) {
        var candidates =
            oracle.channelMembers().stream()
                .filter(m -> !oracle.participants(tid).contains(m))
                .toList();
        if (candidates.isEmpty()) {
          return;
        }
        var target = pick(random, candidates);
        ops.add(
            names.get(actor)
                + " addParticipant "
                + names.get(target)
                + " on "
                + oracle.thName(tid));
        stores.threads().addParticipant(actor, tid, target);
        oracle.participants(tid).add(target);
      } else {
        var removable = oracle.participants(tid).stream().filter(p -> !p.equals(ownerId)).toList();
        if (removable.isEmpty()) {
          return;
        }
        var target = pick(random, removable);
        ops.add(
            names.get(actor)
                + " removeParticipant "
                + names.get(target)
                + " on "
                + oracle.thName(tid));
        stores.threads().removeParticipant(actor, tid, target);
        oracle.participants(tid).remove(target);
      }
    }

    private void leaveOrRejoinChannel(Random random) {
      var outside =
          everyone.stream()
              .filter(p -> !oracle.channelMembers().contains(p) && canConnect(p))
              .toList();
      if (!outside.isEmpty() && (oracle.channelMembers().size() <= 1 || random.nextBoolean())) {
        var activeInside = oracle.channelMembers().stream().filter(this::canConnect).toList();
        if (activeInside.isEmpty()) {
          return;
        }
        var actor = pick(random, activeInside);
        var target = pick(random, outside);
        ops.add(names.get(actor) + " addMember " + names.get(target));
        stores.channels().addMember(actor, channelId, target);
        oracle.channelMembers().add(target);
        return;
      }
      var leavers = oracle.channelMembers().stream().filter(this::canConnect).toList();
      if (oracle.channelMembers().size() <= 1 || leavers.isEmpty()) {
        return;
      }
      var target = pick(random, leavers);
      ops.add(names.get(target) + " leaveChannel");
      stores.channels().removeMember(target, channelId, target);
      oracle.leaveChannel(target);
      turns.settle();
    }

    private void toggleOwnerActive() {
      if (oracle.ownerActive()) {
        ops.add("disable Sam");
        Acting.system(
            () -> chat.fdes.replicate("sam", null, "Sam", null, "member", "disabled", null));
        oracle.setOwnerActive(false);
        for (var dev : devices) {
          if (dev.personId().equals(ownerId)) {
            dev.expectEndedByHub("disable Sam");
          }
        }
      } else {
        ops.add("enable Sam");
        Acting.system(
            () -> chat.fdes.replicate("sam", null, "Sam", null, "member", "active", null));
        oracle.setOwnerActive(true);
      }
    }

    private void harnessText(Random random) {
      var tid = pickOpenTurnThread(random);
      var openAgent = tid == null ? null : openTurnAgent(tid);
      var fake =
          openAgent == null ? null : activeProcesses.getOrDefault(tid, Map.of()).get(openAgent);
      if (fake == null) {
        return;
      }
      var track = oracle.track(fake);
      ops.add("harness text (" + track.agent + ") on " + oracle.thName(tid));
      chat.clock.advance(LiveMembers.DELTA_WINDOW);
      if ("codex".equals(track.agent)) {
        fake.says(codex.textLine(++opCounter));
      } else if (!track.initSent) {
        fake.says(INIT, TEXT_STARTS, TEXT);
        track.initSent = true;
      } else {
        fake.says(TEXT_STARTS, TEXT);
      }
      fake.settle();
      turns.tap().ending(track.session);
    }

    private void harnessTool(Random random) {
      var tid = pickOpenTurnThread(random);
      var openAgent = tid == null ? null : openTurnAgent(tid);
      var fake =
          openAgent == null ? null : activeProcesses.getOrDefault(tid, Map.of()).get(openAgent);
      if (fake == null) {
        return;
      }
      var track = oracle.track(fake);
      ops.add("harness tool (" + track.agent + ") on " + oracle.thName(tid));
      if ("codex".equals(track.agent)) {
        fake.says(codex.toolLines(++opCounter));
      } else if (!track.initSent) {
        fake.says(INIT, CALLS, RETURNS);
        track.initSent = true;
      } else {
        fake.says(CALLS, RETURNS);
      }
      fake.settle();
    }

    private void harnessEnd(Random random) {
      var tid = pickOpenTurnThread(random);
      var openAgent = tid == null ? null : openTurnAgent(tid);
      var fake =
          openAgent == null ? null : activeProcesses.getOrDefault(tid, Map.of()).get(openAgent);
      if (fake == null) {
        return;
      }
      var track = oracle.track(fake);
      ops.add("harness end (" + track.agent + ") on " + oracle.thName(tid));
      if ("codex".equals(track.agent)) {
        fake.says(codex.endLine(fake));
      } else if (!track.initSent) {
        fake.says(INIT, ENDS);
      } else {
        fake.says(ENDS);
      }
      track.initSent = false;
      openRequests.remove(tid);
      fake.settle();
    }

    private void harnessAsk(Random random) {
      var tid = pickOpenTurnThread(random);
      var openAgent = tid == null ? null : openTurnAgent(tid);
      var fake =
          openAgent == null ? null : activeProcesses.getOrDefault(tid, Map.of()).get(openAgent);
      if (fake == null) {
        return;
      }
      var track = oracle.track(fake);
      if ("codex".equals(track.agent)) {
        return;
      }
      var reqId = "req-" + (++opCounter);
      var askLine = CANCELLABLE.replace("dc0b76a9-43c6-4484-a47b-1b7c1e5a4b10", reqId);
      ops.add("harness ask " + reqId + " on " + oracle.thName(tid));
      if (!track.initSent) {
        fake.says(INIT, askLine);
        track.initSent = true;
      } else {
        fake.says(askLine);
      }
      openRequests.computeIfAbsent(tid, ignored -> new ArrayList<>()).add(reqId);
      fake.settle();
    }

    private void harnessWithdraw(Random random) {
      var withAsk =
          threadIds.stream()
              .filter(
                  tid -> {
                    var openAgent = openTurnAgent(tid);
                    return openAgent != null
                        && activeProcesses.getOrDefault(tid, Map.of()).get(openAgent) != null
                        && !openRequests.getOrDefault(tid, List.of()).isEmpty();
                  })
              .toList();
      if (withAsk.isEmpty()) {
        return;
      }
      var tid = pick(random, withAsk);
      var fake = activeProcesses.getOrDefault(tid, Map.of()).get(openTurnAgent(tid));
      var list = openRequests.get(tid);
      var reqId = list.remove(random.nextInt(list.size()));
      var cancelLine = CANCELS.replace("dc0b76a9-43c6-4484-a47b-1b7c1e5a4b10", reqId);
      ops.add("harness withdraw " + reqId + " on " + oracle.thName(tid));
      fake.says(cancelLine);
      fake.settle();
    }

    private void answerAsk(Random random) {
      var asks =
          chat.db.query(
              "SELECT thread_id, seq, json_extract(detail, '$.ask.request_id') FROM messages"
                  + " WHERE kind = 'ask' ORDER BY thread_id, seq",
              row -> List.of(row.text(0), Long.toString(row.integer(1)), row.text(2)));
      if (asks.isEmpty()) {
        return;
      }
      var picked = pick(random, asks);
      var tid = picked.get(0);
      var askId = tid + "." + picked.get(1);
      var reqId = picked.get(2);
      var activePeople = everyone.stream().filter(this::canConnect).toList();
      var actor = pick(random, activePeople);
      var linesBefore = oracle.answerLinesFor(tid);

      if (!oracle.seesThread(actor, tid)) {
        ops.add(names.get(actor) + " answer(invisible) " + askId);
        assertThrows(
            MessagingNotFoundException.class,
            () ->
                turns.answer(
                    actor,
                    tid,
                    askId,
                    "a-" + (++opCounter),
                    new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of())));
        assertEquals(linesBefore, oracle.answerLinesFor(tid));
        return;
      }
      if (!actor.equals(ownerId)) {
        ops.add(names.get(actor) + " answer(non-owner) " + askId);
        assertThrows(
            MessagingRefusedException.class,
            () ->
                turns.answer(
                    actor,
                    tid,
                    askId,
                    "a-" + (++opCounter),
                    new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of())));
        assertEquals(linesBefore, oracle.answerLinesFor(tid));
        return;
      }

      var prior = priorAnswers.getOrDefault(tid, List.of());
      if (!prior.isEmpty() && random.nextInt(3) == 0) {
        var attempt = pick(random, prior);
        ops.add("Sam retryAnswer " + attempt.clientId + " on " + attempt.askId);
        var repeated = turns.answer(ownerId, tid, attempt.askId, attempt.clientId, attempt.reply);
        assertFalse(
            repeated.answer().created(), "retried answer client_id must return created=false");
        assertEquals(linesBefore, oracle.answerLinesFor(tid));
        return;
      }

      var decision = random.nextBoolean() ? ChatWire.Decision.ALLOW : ChatWire.Decision.DENY;
      var reply =
          decision == ChatWire.Decision.DENY
              ? new ChatWire.Reply(decision, "no", List.of())
              : new ChatWire.Reply(decision, null, List.of());
      var cid = "a-" + (++opCounter);
      ops.add("Sam answer " + decision.wire() + " " + reqId + " cid=" + cid);
      oracle.allowOwnerAnswer(reqId);
      try {
        var created = turns.answer(ownerId, tid, askId, cid, reply);
        assertTrue(created.answer().created());
        priorAnswers
            .computeIfAbsent(tid, ignored -> new ArrayList<>())
            .add(new AnswerAttempt(askId, cid, reply));
        var list = openRequests.get(tid);
        if (list != null) {
          list.remove(reqId);
        }
      } catch (MessagingConflictException expected) {
        assertTrue(expected.getMessage() != null && !expected.getMessage().isBlank());
      }
    }

    private void harnessDie(Random random) {
      var liveThreads = new ArrayList<String>();
      var liveHarnesses = new ArrayList<String>();
      for (var tid : threadIds) {
        var byHarness = activeProcesses.getOrDefault(tid, Map.of());
        for (var harness : byHarness.keySet()) {
          if (!byHarness.get(harness).stdinClosed()) {
            liveThreads.add(tid);
            liveHarnesses.add(harness);
          }
        }
      }
      if (liveThreads.isEmpty()) {
        return;
      }
      var idx = random.nextInt(liveThreads.size());
      var tid = liveThreads.get(idx);
      var harness = liveHarnesses.get(idx);
      var fake = activeProcesses.get(tid).get(harness);
      ops.add("harness die (" + harness + ") on " + oracle.thName(tid));
      fake.exits(1);
      over(fake);
      activeProcesses.get(tid).remove(harness);
      if ("claude-code".equals(harness)) {
        openRequests.remove(tid);
      }
    }

    private void interruptThread(Random random) {
      var tid = pick(random, threadIds);
      var activePeople = everyone.stream().filter(this::canConnect).toList();
      var actor = pick(random, activePeople);
      var interruptsBefore = oracle.interruptsFor(tid);
      ops.add(names.get(actor) + " :interrupt on " + oracle.thName(tid));
      if (!oracle.seesThread(actor, tid)) {
        assertThrows(MessagingNotFoundException.class, () -> turns.interrupt(actor, tid));
        settleAll();
        assertEquals(interruptsBefore, oracle.interruptsFor(tid));
        return;
      }
      var openAgent = openTurnAgent(tid);
      var interruptTarget = openAgent != null ? openAgent : oracle.agent(tid);
      if (interruptTarget != null && !oracle.mayDirect(actor, tid, interruptTarget)) {
        assertThrows(MessagingRefusedException.class, () -> turns.interrupt(actor, tid));
        settleAll();
        assertEquals(interruptsBefore, oracle.interruptsFor(tid));
        return;
      }
      turns.interrupt(actor, tid);
    }

    private void toggleDevice(Random random) {
      var dev = pick(random, devices);
      if (dev.connected()) {
        ops.add("disconnect " + dev.label());
        dev.disconnect(hub);
      } else if (canConnect(dev.personId())) {
        ops.add("reconnect " + dev.label());
        dev.connect(stores, turns);
      }
    }

    private void restartServer() {
      ops.add("restart server");
      turns.close();
      activeProcesses.clear();
      openRequests.clear();
      oracle.onRestart();
      var nextHost = chat.restarted();
      allHosts.add(nextHost);
      var nextTurns = buildTurns(nextHost);
      this.host = nextHost;
      this.turns = nextTurns;
      host.reclaim();
      try {
        assertTrue(host.deliverWaiting().join(ChatBench.PATIENCE), "deliverWaiting timed out");
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
        throw new AssertionError("Interrupted waiting for deliverWaiting", interrupted);
      }
      turns.recover();
    }

    private void settleAll() {
      var settledCount = -1;
      while (true) {
        executor.quiesce();
        oracle.registerProcesses(chat, activeProcesses);
        for (var tid : List.copyOf(activeProcesses.keySet())) {
          var byHarness = activeProcesses.get(tid);
          for (var harness : List.copyOf(byHarness.keySet())) {
            var fake = byHarness.get(harness);
            if (fake.stdinClosed() || !chat.processes.container().alive(fake.runId)) {
              over(fake);
              byHarness.remove(harness);
            } else {
              codex.awaitReady(fake, chat.processes.container());
              fake.settle();
            }
          }
        }
        executor.quiesce();
        oracle.registerProcesses(chat, activeProcesses);
        if (chat.processes.processes.size() == settledCount && executor.pendingCount() == 0) {
          return;
        }
        settledCount = chat.processes.processes.size();
      }
    }

    private void drainAndVerifyAll(String when) {
      for (var dev : devices) {
        if (dev.connected()) {
          dev.drain(when, stores, turns);
          dev.verifyAgainstStores(when, stores, turns);
        }
      }
    }

    private List<String> activeVisiblePeople(String tid) {
      return everyone.stream().filter(p -> canConnect(p) && oracle.seesThread(p, tid)).toList();
    }

    private boolean canConnect(String personId) {
      return !personId.equals(ownerId) || oracle.ownerActive();
    }

    /**
     * Whether a message of the owner's still waits to be handed: it starts the next turn whoever
     * posts next, since the agent is handed everything since its last turn once someone who may
     * direct is among those waiting.
     */
    private boolean ownerWaits(String tid) {
      return chat.db
              .queryOne(
                  "SELECT COUNT(*) FROM messages m JOIN thread_agents ta"
                      + " ON ta.thread_id = m.thread_id"
                      + " WHERE m.thread_id = ? AND m.author_id = ? AND m.kind = 'text'"
                      + " AND m.turn IS NULL AND m.seq > ta.handed",
                  row -> row.integer(0),
                  tid,
                  ownerId)
              .orElse(0L)
          > 0L;
    }

    private String openTurnAgent(String tid) {
      return chat.db
          .queryOne(
              "SELECT agent FROM thread_turns WHERE thread_id = ? AND ended_at IS NULL",
              row -> row.text(0),
              tid)
          .orElse(null);
    }

    private boolean hasOpenTurn(String tid) {
      return openTurnAgent(tid) != null;
    }

    private String pickOpenTurnThread(Random random) {
      var open = threadIds.stream().filter(this::hasOpenTurn).toList();
      return open.isEmpty() ? null : pick(random, open);
    }

    private static <T> T pick(Random random, List<T> from) {
      return from.get(random.nextInt(from.size()));
    }
  }
}
