/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.api.HostOperations;
import ai.singlr.sail.api.HostPty;
import ai.singlr.sail.api.MessagingRouter;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtySession;
import ai.singlr.sail.runner.RemoteTerminalRelay;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.store.ChannelComputers;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadRename;
import ai.singlr.sail.store.ThreadStore;
import java.lang.reflect.Proxy;
import java.net.InetSocketAddress;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.Executors;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;

/**
 * Deterministic unit tests for {@link TerminalAttentionCounter}, {@link TerminalAttentionService}
 * (M4 unified server-owned badge count, transient failure safety, remote runner handling, and live
 * {@code badge.changed} events), and {@link PtyHostAccess#sessionEnded}.
 */
class TerminalAttentionServiceTest {

  private static final Instant AT = Instant.parse("2026-12-22T06:00:00Z");

  @Test
  void countsUnattachedLocalAttentionWithZeroIoFastPathTransientSafetyAndDeduplicatedBadgeChanged()
      throws Exception {
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      var stores = MessagingRouter.Stores.open(db);
      var hub = stores.hub();
      var ada = stores.fdes().add("ada", "Ada", "ada@example.com", "member").id();
      var bob = stores.fdes().add("bob", "Bob", "bob@example.com", "member").id();

      var listCalls = new AtomicInteger();
      var sessions =
          new AtomicReference<Optional<List<PtyMessage.SessionInfo>>>(Optional.of(List.of()));
      var exec = Executors.newSingleThreadExecutor();

      try (var service =
          new TerminalAttentionService(
              stores,
              Optional.empty(),
              () -> {
                listCalls.incrementAndGet();
                return sessions.get();
              },
              exec)) {
        // 1. Zero running computers -> zero I/O fast path (localSessions never invoked).
        assertEquals(0L, service.countUnattachedAttention(ada));
        assertEquals(0, listCalls.get());

        // Set up an owned running Cloud thread computer for Ada.
        var channel = stores.channels().createChannel(ada, "c-ops", "ops").value();
        stores.channels().addMember(ada, channel.id(), bob);
        stores.environments().link(channel.id(), "acme");
        var thread =
            stores
                .threads()
                .createThread(
                    ada,
                    channel.id(),
                    "c-t1",
                    "Deploy",
                    "checking deploy",
                    ThreadStore.Visibility.CHANNEL,
                    List.of())
                .value();
        var begun = stores.computers().begin(ada, thread.id(), List.of("try"), 9, true);
        stores.computers().ran(thread.id(), begun.value().attempt(), "v1");

        var att =
            new PtyMessage.Attention(
                "blocked", "permission", "Claude Code", "trust this folder", AT.toEpochMilli());
        var liveAttending =
            new PtyMessage.SessionInfo("s1", "inst", true, 0, "", "", List.of("bash"))
                .placed("acme", "try", "ada")
                .alerting(att);
        var attachedSession =
            new PtyMessage.SessionInfo("s2", "inst", true, 1, "ada", "", List.of("bash"))
                .placed("acme", "try", "ada")
                .alerting(att);
        var deadSession =
            new PtyMessage.SessionInfo("s3", "inst", false, 0, "", "", List.of("bash"))
                .placed("acme", "try", "ada")
                .alerting(att);
        var signInSession =
            new PtyMessage.SessionInfo("s4", "inst", true, 0, "", "", List.of("claude"))
                .placed("acme", "try", "ada")
                .running(new PtyMessage.Agent("claude-code", "", true, true))
                .alerting(att);
        var otherOpener =
            new PtyMessage.SessionInfo("s5", "inst", true, 0, "", "", List.of("bash"))
                .placed("acme", "try", "bob")
                .alerting(att);
        var quietSession =
            new PtyMessage.SessionInfo("s6", "inst", true, 0, "", "", List.of("bash"))
                .placed("acme", "try", "ada")
                .alerting(PtyMessage.Attention.NONE);
        var otherPlace =
            new PtyMessage.SessionInfo("s7", "inst", true, 0, "", "", List.of("bash"))
                .placed("acme", "other", "ada")
                .alerting(att);

        sessions.set(
            Optional.of(
                List.of(
                    liveAttending,
                    attachedSession,
                    deadSession,
                    signInSession,
                    otherOpener,
                    quietSession,
                    otherPlace)));

        // Only liveAttending counts!
        assertEquals(1L, service.countUnattachedAttention(ada));
        assertEquals(1, listCalls.get());
        // Bob does not own the thread's computer -> 0 and no I/O.
        assertEquals(0L, service.countUnattachedAttention(bob));
        assertEquals(1, listCalls.get());

        // 2. Wire hub.setOnAppended -> observe badge.changed emissions asynchronously.
        BlockingQueue<Map<String, Object>> emitted = new LinkedBlockingQueue<>();
        hub.setOnAppended(
            (event, audience) -> {
              if (event.type() == StreamLog.EventType.BADGE_CHANGED) {
                var parsed = YamlUtil.parseMap(event.payload());
                @SuppressWarnings("unchecked")
                var obj = (Map<String, Object>) parsed.get("object");
                emitted.add(obj);
              } else {
                service.onStreamEvent(event, audience);
              }
            });

        // Add 1 open inbox needs_you item (mention from Bob) -> badge_count = 2 (1 + 1).
        stores
            .messages()
            .postMessage(
                bob,
                thread.id(),
                "c-m1",
                "@ada please check",
                ThreadMessages.ReplyWhen.NOW,
                List.of(ada));
        var e1 = emitted.poll(5, TimeUnit.SECONDS);
        assertEquals(2, ((Number) e1.get("badge_count")).intValue());
        assertEquals(1, ((Number) e1.get("inbox_needs_you")).intValue());
        assertEquals(1, ((Number) e1.get("terminals_attention")).intValue());

        // Repeat terminal event with unchanged count -> deduplicated (no duplicate frame).
        stores.notifyTerminalSessionsChanged(ada, thread.id());
        exec.submit(() -> {}).get(5, TimeUnit.SECONDS);
        assertTrue(emitted.isEmpty(), "unchanged count must not emit duplicate badge.changed");

        // Renaming the thread emits silent inbox.changed -> must NOT trigger badge reconciliation
        // or query local terminal sessions.
        var callsBeforeRename = listCalls.get();
        ThreadRename.rename(stores.threads(), ada, thread.id(), "Deploy v2");
        exec.submit(() -> {}).get(5, TimeUnit.SECONDS);
        assertEquals(
            callsBeforeRename,
            listCalls.get(),
            "silent thread-rename inbox refresh must not invoke terminal badge reconciliation");
        assertTrue(emitted.isEmpty(), "thread rename must not emit badge.changed");

        // Transient local host failure (Optional.empty()) MUST NOT emit a falsely lowered
        // badge.changed when inbox is unchanged, MUST NOT poison lastEmitted, and
        // countUnattachedAttention falls back to last known good count (1) instead of dropping to
        // 0.
        sessions.set(Optional.empty());
        assertEquals(1L, service.countUnattachedAttention(ada));
        stores.notifyTerminalSessionsChanged(ada, thread.id());
        exec.submit(() -> {}).get(5, TimeUnit.SECONDS);
        assertTrue(
            emitted.isEmpty(), "transient failure must not emit falsely lowered badge.changed");

        // Pure inbox changes MUST still emit badge.changed while a host/runner is transiently
        // unreachable, carrying the updated inbox_needs_you + preserved terminals_attention (1).
        var secondThread =
            stores
                .threads()
                .createThread(
                    bob,
                    channel.id(),
                    "c-t-offline-inbox",
                    "Follow-up",
                    "@ada second ping",
                    ThreadStore.Visibility.CHANNEL,
                    List.of(ada))
                .value();
        var eOfflineInbox = emitted.poll(5, TimeUnit.SECONDS);
        assertEquals(3, ((Number) eOfflineInbox.get("badge_count")).intValue());
        assertEquals(2, ((Number) eOfflineInbox.get("inbox_needs_you")).intValue());
        assertEquals(1, ((Number) eOfflineInbox.get("terminals_attention")).intValue());

        // Resolving that extra inbox item drops back to (1 inbox + 1 preserved terminal = 2).
        var extraItem =
            stores.inbox().page(ada, null, 10).value().items().stream()
                .filter(it -> it.threadId().equals(secondThread.id()))
                .findFirst()
                .orElseThrow();
        stores.inbox().done(ada, extraItem.id());
        var eOfflineInboxDone = emitted.poll(5, TimeUnit.SECONDS);
        assertEquals(2, ((Number) eOfflineInboxDone.get("badge_count")).intValue());
        assertEquals(1, ((Number) eOfflineInboxDone.get("inbox_needs_you")).intValue());
        assertEquals(1, ((Number) eOfflineInboxDone.get("terminals_attention")).intValue());

        // Recovery with unchanged count still deduplicates cleanly (lastEmitted preserved).
        sessions.set(Optional.of(List.of(liveAttending)));
        stores.notifyTerminalSessionsChanged(ada, thread.id());
        exec.submit(() -> {}).get(5, TimeUnit.SECONDS);
        assertTrue(emitted.isEmpty(), "recovery to same count must not re-emit");

        // Terminal attention clears -> badge_count drops to 1 (1 + 0).
        sessions.set(Optional.of(List.of(quietSession)));
        stores.notifyTerminalSessionsChanged(ada, thread.id());
        var e2 = emitted.poll(5, TimeUnit.SECONDS);
        assertEquals(1, ((Number) e2.get("badge_count")).intValue());
        assertEquals(1, ((Number) e2.get("inbox_needs_you")).intValue());
        assertEquals(0, ((Number) e2.get("terminals_attention")).intValue());

        // Mark inbox item done -> badge_count drops to 0 (0 + 0).
        var item = stores.inbox().page(ada, null, 10).value().items().getFirst();
        stores.inbox().done(ada, item.id());
        var e3 = emitted.poll(5, TimeUnit.SECONDS);
        assertEquals(0, ((Number) e3.get("badge_count")).intValue());
        assertEquals(0, ((Number) e3.get("inbox_needs_you")).intValue());
        assertEquals(0, ((Number) e3.get("terminals_attention")).intValue());

        // Restore terminal attention, then stop the computer -> COMPUTER_CHANGED drops badge to 0.
        sessions.set(Optional.of(List.of(liveAttending)));
        stores.notifyTerminalSessionsChanged(ada, thread.id());
        var e4 = emitted.poll(5, TimeUnit.SECONDS);
        assertEquals(1, ((Number) e4.get("badge_count")).intValue());

        stores
            .computers()
            .moved(thread.id(), ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
        var e5 = emitted.poll(5, TimeUnit.SECONDS);
        assertEquals(0, ((Number) e5.get("badge_count")).intValue());
        assertEquals(0, ((Number) e5.get("terminals_attention")).intValue());
      } finally {
        exec.shutdownNow();
      }
    }
  }

  @Test
  void handlesMainWorkspaceSharedDedupAndUnreachableRemoteRunnerSafely() {
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      var stores = MessagingRouter.Stores.open(db);
      var ada = stores.fdes().add("ada", "Ada", "ada@example.com", "member").id();
      var channel = stores.channels().createChannel(ada, "c-main", "ops").value();
      stores.environments().link(channel.id(), "acme");
      var tMain1 =
          stores
              .threads()
              .createThread(
                  ada,
                  channel.id(),
                  "c-tm1",
                  "Main 1",
                  "hi",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      var tMain2 =
          stores
              .threads()
              .createThread(
                  ada,
                  channel.id(),
                  "c-tm2",
                  "Main 2",
                  "hi",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      // Converted shared 'main' workspace backing two threads.
      db.execute(
          "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
              + " VALUES (?, 'acme', 'main', 'running', 1, 1)",
          tMain1.id());
      db.execute(
          "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
              + " VALUES (?, 'acme', 'main', 'running', 1, 1)",
          tMain2.id());

      // ChannelComputers.threadsFor maps blank workspace -> 'main' for converted workspaces.
      var matched = new ChannelComputers(db).threadsFor("ada", "acme", "");
      assertEquals(2, matched.size());

      var att =
          new PtyMessage.Attention(
              "blocked", "question", "Codex", "choose option", AT.toEpochMilli());
      var mainSession =
          new PtyMessage.SessionInfo("s-main", "acme", true, 0, "", "", List.of("bash"))
              .placed("acme", "", "ada")
              .alerting(att);

      // Shared workspace deduplicated to 1 physical attending session (complete == true).
      var counter =
          new TerminalAttentionCounter(
              stores, Optional.empty(), () -> Optional.of(List.of(mainSession)));
      var localRes = counter.countUnattachedAttention(ada);
      assertEquals(1L, localRes.count());
      assertTrue(localRes.complete());

      // Offline remote runners mark result incomplete (never misreports authoritative 0),
      // exercising both single-runner and multi-runner parallel fan-out paths.
      var runnerA =
          stores
              .runners()
              .enroll("runner-a", RunnerStore.Kind.CLOUD_INCUS, null, 4, ada)
              .value()
              .runner()
              .id();
      var runnerB =
          stores
              .runners()
              .enroll("runner-b", RunnerStore.Kind.CLOUD_INCUS, null, 4, ada)
              .value()
              .runner()
              .id();
      var tRemoteA =
          stores
              .threads()
              .createThread(
                  ada,
                  channel.id(),
                  "c-tr1",
                  "Remote A",
                  "hi",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      db.execute(
          "INSERT INTO thread_computers"
              + " (thread_id, project, workspace, state, shared, runner_id, since)"
              + " VALUES (?, 'acme', 'rem-a', 'running', 0, ?, 1)",
          tRemoteA.id(),
          runnerA);
      var relay =
          new RemoteTerminalRelay(
              new RunnerRegistry((id, ev) -> {}, (id, frame) -> {}, id -> {}),
              new InetSocketAddress("127.0.0.1", 0));
      var remoteCounter =
          new TerminalAttentionCounter(
              stores, Optional.of(relay), () -> Optional.of(List.of(mainSession)));
      var singleRemoteRes = remoteCounter.countUnattachedAttention(ada);
      assertEquals(1L, singleRemoteRes.count());
      assertEquals(false, singleRemoteRes.complete());

      var tRemoteB =
          stores
              .threads()
              .createThread(
                  ada,
                  channel.id(),
                  "c-tr2",
                  "Remote B",
                  "hi",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      db.execute(
          "INSERT INTO thread_computers"
              + " (thread_id, project, workspace, state, shared, runner_id, since)"
              + " VALUES (?, 'acme', 'rem-b', 'running', 0, ?, 1)",
          tRemoteB.id(),
          runnerB);
      var multiRemoteRes = remoteCounter.countUnattachedAttention(ada);
      assertEquals(1L, multiRemoteRes.count());
      assertEquals(false, multiRemoteRes.complete());
    }
  }

  @Test
  void ptyHostAccessSessionEndedEmitsForCloudAndMainWorkspaceAndSkipsSignInAndTemplate() {
    var notified = new CopyOnWriteArrayList<String>();
    var pty =
        (HostPty)
            Proxy.newProxyInstance(
                HostPty.class.getClassLoader(),
                new Class<?>[] {HostPty.class},
                (proxy, method, args) -> {
                  if ("notifyTerminalSessionsChanged".equals(method.getName())) {
                    notified.add(args[0] + ":" + args[1] + ":" + args[2]);
                  }
                  return null;
                });
    var ops =
        (HostOperations)
            Proxy.newProxyInstance(
                HostOperations.class.getClassLoader(),
                new Class<?>[] {HostOperations.class},
                (proxy, method, args) -> "pty".equals(method.getName()) ? pty : null);
    try (var access = new PtyHostAccess(() -> ops)) {
      // Sign-in session -> skipped.
      access.sessionEnded(
          new PtySession.Origin(
              "s-sign",
              "inst",
              "ada",
              "acme",
              "",
              List.of("claude"),
              "try",
              new PtyMessage.Agent("claude-code", "", true, true)),
          "exited(0)");
      // Template session -> skipped.
      access.sessionEnded(
          new PtySession.Origin(
              "s-tpl",
              "inst",
              "ada",
              "acme",
              "",
              List.of("bash"),
              PtyMessage.TEMPLATE_PLACE,
              PtyMessage.Agent.NONE),
          "exited(0)");
      // Non-workspace local session -> skipped.
      access.sessionEnded(
          new PtySession.Origin("s-local", "inst", "ada", "", "", List.of("bash")), "exited(0)");
      assertTrue(notified.isEmpty());

      // Normal Cloud thread shell session -> emits terminal.sessions.changed.
      access.sessionEnded(
          new PtySession.Origin(
              "s-real", "inst", "ada", "acme", "", List.of("bash"), "try", PtyMessage.Agent.NONE),
          "exited(0)");
      // Converted 'main' workspace session (origin.workspace() == "") -> normalizes to 'main'.
      access.sessionEnded(
          new PtySession.Origin(
              "s-main", "acme", "ada", "acme", "", List.of("bash"), "", PtyMessage.Agent.NONE),
          "exited(0)");
      assertEquals(List.of("acme:try:ada", "acme:main:ada"), notified);
    }
  }
}
