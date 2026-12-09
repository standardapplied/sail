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
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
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
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * Seeded, deterministic model test of agent turns in threads ({@link ThreadTurns}, {@link
 * ThreadTurnTap}, {@link ChatHost}, {@link TurnStore}, {@link StreamHub}) across 3 people (owner,
 * participant, channel member outside the restricted thread) with 2 devices each, a channel-visible
 * thread and a restricted thread, and random messaging, direction, membership, owner-disable,
 * harness, reconnect and server-restart operations. Every failure prints its seed and operations
 * ({@code -Dsail.thread-turns-model.seed=<seed>}).
 */
@Timeout(value = 180)
class ThreadTurnsModelTest {

  private static final String INIT = line("04b-set-permission-mode-and-background-task", 148);
  private static final String TEXT_STARTS = line("01-baseline-live-flags", 20);
  private static final String TEXT = line("01-baseline-live-flags", 21);
  private static final String CALLS = line("01-baseline-live-flags", 13);
  private static final String RETURNS = line("01-baseline-live-flags", 17);
  private static final String ENDS = line("02b-relay-stdio", 138);
  private static final String AGENT = "claude-code";
  private static final int OPS = 26;
  private static final List<Long> PINNED = LongStream.rangeClosed(1, 1_000).boxed().toList();

  @TempDir Path dir;
  private ChatBench chat;
  private Clock savedClock;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    chat = new ChatBench(dir);
    DateTimeUtils.clock = chat.clock.withZone(ZoneOffset.UTC);
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    chat.close();
  }

  @Test
  void everyInvariantHoldsAcrossAllPinnedSeeds() {
    PINNED.forEach(this::runSeed);
  }

  @Test
  void everyInvariantHoldsOnFreshRandomSeeds() {
    var seed = Long.getLong("sail.thread-turns-model.seed", new SecureRandom().nextLong());
    System.out.println("  [thread-turns-model] the random sequence's seed is " + seed);
    for (var round = 0; round < 100; round++) {
      runSeed(seed + round);
    }
  }

  private void runSeed(long seed) {
    var ops = new ArrayList<String>();
    var random = new Random(seed);
    var world = new ModelWorld(chat, ops);
    try {
      for (var step = 0; step < OPS; step++) {
        world.step(random, step);
      }
      world.verifyQuiescence();
    } catch (AssertionError | RuntimeException e) {
      throw new AssertionError(
          "seed " + seed + " after:\n  " + String.join("\n  ", ops) + "\n" + e.getMessage(), e);
    } finally {
      world.close();
      resetBench();
    }
  }

  private void resetBench() {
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
    private final Map<String, FakeAgentProcess.Fake> activeProcess = new HashMap<>();
    private final TurnModelOracle oracle;

    private ChatHost host;
    private ThreadTurns turns;
    private int opCounter;

    ModelWorld(ChatBench chat, List<String> ops) {
      this.ops = ops;
      this.chat = chat;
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
              ThreadWorkspaces.finder(new BoxInstances(chat.incus)),
              duration -> {
                throw new InterruptedException("model test flushes words synchronously");
              });
      targetHost.logs().setTap(built.tap());
      hub.onPersonEnded(built::settle);
      return built;
    }

    void step(Random random, int stepIndex) {
      var when = "step " + stepIndex;
      oracle.snapshotStoppedOwners();
      switch (random.nextInt(15)) {
        case 0, 1, 2 -> postMessage(random);
        case 3 -> addAgent(random);
        case 4 -> removeAgent(random);
        case 5 -> setDirect(random);
        case 6 -> addOrRemoveParticipant(random);
        case 7 -> leaveOrRejoinChannel(random);
        case 8 -> toggleOwnerActive();
        case 9 -> harnessText(random);
        case 10 -> harnessTool(random);
        case 11 -> harnessEnd(random);
        case 12 -> harnessDie(random);
        case 13 -> interruptThread(random);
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
          random.nextBoolean() ? ThreadStore.ReplyWhen.NOW : ThreadStore.ReplyWhen.AFTER_THIS_STEP;
      var mentionAgent = random.nextInt(3) == 0;
      var mentions = mentionAgent ? List.of(AGENT) : List.<String>of();
      var cid = "m" + (++opCounter);
      var text = "msg-" + opCounter + " by " + names.get(author);
      var mayDirectBefore = oracle.mayDirect(author, tid);
      var interruptsBefore = oracle.interruptsFor(tid);
      ops.add(
          names.get(author)
              + " post "
              + cid
              + " when="
              + when.wire()
              + " mention="
              + mentionAgent
              + " on "
              + oracle.thName(tid));
      var posted = stores.threads().postMessage(author, tid, cid, text, when, mentions);
      assertTrue(posted.created());
      var msg = posted.value();
      oracle.recordPost(
          tid,
          new TurnModelOracle.PostedHuman(
              msg.seq(), author, names.get(author), cid, text, when, mentions));
      if (mentionAgent && oracle.agent(tid) == null) {
        oracle.setAgent(tid, AGENT, msg.seq() - 1L);
      }
      var mayDirectNow = oracle.mayDirect(author, tid);
      turns.posted(tid, author, when == ThreadStore.ReplyWhen.NOW);
      settleAll();
      if (when == ThreadStore.ReplyWhen.NOW && !mayDirectBefore && !mayDirectNow) {
        assertEquals(
            interruptsBefore,
            oracle.interruptsFor(tid),
            "when:now by one who may not direct must write no interrupt");
      }
    }

    private void retryPost(String tid, String author, TurnModelOracle.PostedHuman retry) {
      var interruptsBefore = oracle.interruptsFor(tid);
      ops.add(names.get(author) + " retryPost " + retry.clientId() + " on " + oracle.thName(tid));
      var posted =
          stores
              .threads()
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
      if (oracle.agent(tid) != null) {
        return;
      }
      var visible = activeVisiblePeople(tid);
      if (visible.isEmpty()) {
        return;
      }
      var actor = pick(random, visible);
      ops.add(names.get(actor) + " addAgent on " + oracle.thName(tid));
      var updated = stores.threads().addAgent(actor, tid, AGENT);
      oracle.setAgent(tid, AGENT, updated.value().last().seq());
    }

    private void removeAgent(Random random) {
      var tid = pick(random, threadIds);
      if (oracle.agent(tid) == null || !oracle.ownerActs(tid)) {
        return;
      }
      ops.add("Sam removeAgent on " + oracle.thName(tid));
      stores.threads().removeAgent(ownerId, tid, AGENT);
      oracle.setAgent(tid, null, Long.MAX_VALUE);
      turns.settle();
    }

    private void setDirect(Random random) {
      var tid = pick(random, threadIds);
      if (!oracle.ownerActs(tid)) {
        return;
      }
      var direct =
          random.nextBoolean() ? ThreadStore.Direct.OWNER : ThreadStore.Direct.PARTICIPANTS;
      ops.add("Sam setDirect " + direct.wire() + " on " + oracle.thName(tid));
      stores.threads().setDirect(ownerId, tid, direct);
      oracle.setDirect(tid, direct);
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
      var fake = tid == null ? null : activeProcess.get(tid);
      if (fake == null) {
        return;
      }
      var track = oracle.track(fake);
      ops.add("harness text on " + oracle.thName(tid));
      chat.clock.advance(LiveMembers.DELTA_WINDOW);
      if (!track.initSent) {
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
      var fake = tid == null ? null : activeProcess.get(tid);
      if (fake == null) {
        return;
      }
      var track = oracle.track(fake);
      ops.add("harness tool on " + oracle.thName(tid));
      if (!track.initSent) {
        fake.says(INIT, CALLS, RETURNS);
        track.initSent = true;
      } else {
        fake.says(CALLS, RETURNS);
      }
      fake.settle();
    }

    private void harnessEnd(Random random) {
      var tid = pickOpenTurnThread(random);
      var fake = tid == null ? null : activeProcess.get(tid);
      if (fake == null) {
        return;
      }
      var track = oracle.track(fake);
      ops.add("harness end on " + oracle.thName(tid));
      if (!track.initSent) {
        fake.says(INIT, ENDS);
      } else {
        fake.says(ENDS);
      }
      track.initSent = false;
      fake.settle();
    }

    private void harnessDie(Random random) {
      var liveThreads =
          threadIds.stream()
              .filter(
                  tid -> activeProcess.get(tid) != null && !activeProcess.get(tid).stdinClosed())
              .toList();
      if (liveThreads.isEmpty()) {
        return;
      }
      var tid = pick(random, liveThreads);
      var fake = activeProcess.get(tid);
      ops.add("harness die on " + oracle.thName(tid));
      fake.exits(1);
      over(fake);
      activeProcess.remove(tid);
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
      if (oracle.agent(tid) != null && !oracle.mayDirect(actor, tid)) {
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
      activeProcess.clear();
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
        oracle.registerProcesses(chat, activeProcess);
        for (var tid : List.copyOf(activeProcess.keySet())) {
          var fake = activeProcess.get(tid);
          if (fake.stdinClosed() || !chat.processes.container().alive(fake.runId)) {
            over(fake);
            activeProcess.remove(tid);
          } else {
            fake.settle();
          }
        }
        executor.quiesce();
        oracle.registerProcesses(chat, activeProcess);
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

    private String pickOpenTurnThread(Random random) {
      var open =
          threadIds.stream()
              .filter(
                  tid ->
                      chat.db
                              .queryOne(
                                  "SELECT COUNT(*) FROM thread_turns"
                                      + " WHERE thread_id = ? AND ended_at IS NULL",
                                  row -> row.integer(0),
                                  tid)
                              .orElse(0L)
                          > 0L)
              .toList();
      return open.isEmpty() ? null : pick(random, open);
    }

    private static <T> T pick(Random random, List<T> from) {
      return from.get(random.nextInt(from.size()));
    }
  }
}
