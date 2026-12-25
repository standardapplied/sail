/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.IntegrationStore;
import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.PersonAuthBundle;
import ai.singlr.sail.engine.PersonAuthStore;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.mainloop.TurnLifecycle;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.store.AgentAuthStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.ThreadStore;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.FileTime;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end and unit regression tests for Section U (U1–U3):
 *
 * <ul>
 *   <li>U1: Guided sign-in never reports {@code completed} without verified durable credentials;
 *       attaches {@code sail-person-auth} before sign-in, re-seeds the target thread's running
 *       local/remote container and bounces stale chat sessions on completion, seeds local
 *       containers on every turn, and preserves millisecond {@code mtime_ms} in remote auth
 *       bundles.
 *   <li>U2: Guided harness {@code agent_signed_out} notes use short non-terminal copy.
 *   <li>U3: {@code agent_signed_out} notes carry {@code for_person} naming the thread owner.
 * </ul>
 */
class GuidedSignInHoldsTest {

  private static final Duration WAIT = Duration.ofSeconds(5);
  private static final String INIT =
      ChatBench.line("04b-set-permission-mode-and-background-task", 148);
  private static final String TEXT_STARTS = ChatBench.line("01-baseline-live-flags", 20);
  private static final String TEXT = ChatBench.line("01-baseline-live-flags", 21);
  private static final String ENDS = ChatBench.line("02b-relay-stdio", 138);
  private static final String NOT_LOGGED_IN = ChatBench.line("06c-signed-in-after-start", 4);
  private static final String SIGN_IN_REFUSED = ChatBench.line("06c-signed-in-after-start", 9);

  @Test
  @SuppressWarnings("unchecked")
  void signedOutThenGuidedSignInThenNextTurnStartsSignedIn(@TempDir Path dir) throws Exception {
    var captureCreds = new AtomicBoolean(false);
    var benchRef = new AtomicReference<ThreadBench>();
    var authStoreRef = new AtomicReference<PersonAuthStore>();
    var ownerIdRef = new AtomicReference<String>();
    var door =
        new TerminalTickets(
            new TerminalTickets.Host() {
              @Override
              public PtyMessage ticket(
                  String credential,
                  PtyMessage.TicketAction action,
                  String target,
                  String workspace) {
                return new PtyMessage.Ticket("tkt_u1");
              }

              @Override
              public PtyMessage sessions(String credential) {
                return new PtyMessage.Sessions(List.of(), "");
              }

              @Override
              public GuidedSignInPty.WireStream openSignInStream(String credential)
                  throws IOException {
                return P6WireGoldens.fakePtyStream(
                    (create, host) -> {
                      try {
                        host.output(
                            "Visit https://claude.ai/oauth/authorize?code=true&state=u1\r\n"
                                + "Paste code here if prompted > ");
                        var first = host.read();
                        if (first instanceof PtyMessage.Input) {
                          if (captureCreds.get()) {
                            var bench = benchRef.get();
                            var personDir = authStoreRef.get().personDir(ownerIdRef.get());
                            var credFile = personDir.resolve(".claude/.credentials.json");
                            Files.createDirectories(credFile.getParent());
                            Files.writeString(credFile, "{\"claudeAiOauth\":{\"token\":\"ok\"}}");
                            var freshAt = bench.stores.clock().instant().plusSeconds(2);
                            Files.setLastModifiedTime(credFile, FileTime.from(freshAt));
                            AgentAuthStore.recordCaptured(
                                bench.stores.db(),
                                bench.stores.streamLog(),
                                ownerIdRef.get(),
                                "claude-code",
                                bench.stores.fdes().logins(),
                                authStoreRef.get(),
                                freshAt);
                          }
                          host.write(new PtyMessage.SessionEnded("exited(0)"));
                        }
                      } catch (Exception ignored) {
                        var unused = ignored;
                      }
                    });
              }
            },
            new InetSocketAddress("127.0.0.1", 7070),
            null);

    try (var bench = new ThreadBench(dir);
        var http =
            new ThreadHttp(
                bench, new SailApiServer.PrivateNetwork(Optional.empty(), Optional.of(door)))) {
      benchRef.set(bench);
      ownerIdRef.set(bench.tomId);
      var authStore = PersonAuthStore.beside(bench.stores.db().path());
      authStoreRef.set(authStore);

      var shell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
      var integrations =
          new IntegrationStore(
              bench.stores.db(),
              IntegrationSecrets.at(dir.resolve("s.key")),
              TransportValidator.strict(),
              bench.stores.clock());
      var policy =
          new ChannelTurnPolicy(
              bench.stores.db(),
              new RoutineStore(bench.stores.db(), bench.stores.clock()),
              integrations,
              bench.stores.messages(),
              bench.stores.clock(),
              null,
              shell,
              TurnLifecycle.NOOP,
              bench.stores.runners(),
              null,
              authStore);
      bench.turns.asks().usePolicy(policy);

      Acting.system(
          () ->
              new ProjectStore(bench.stores.db())
                  .upsert(
                      TestDefinitions.yaml(
                          "name: acme\nagent:\n  type: claude-code\n"
                              + "  install: [claude-code]\n")));

      var tom = http.tokenFor("tom");
      var threadId =
          YamlUtil.parseMap(
                  http.send(
                          "POST",
                          "/v1/channels/" + bench.acmeChannel.id() + "/threads",
                          tom,
                          Map.of(
                              "client_id",
                              "u1-th-1",
                              "title",
                              "Stead check",
                              "text",
                              "Hello?",
                              "agent",
                              "claude-code"))
                      .body())
              .get("id")
              .toString();

      // Turn 1 hits Not logged in -> emits agent_signed_out note with U2 short text + U3 for_person
      // and bounces the broken signed-out ChatProcess session.
      bench.executor.quiesce();
      bench.chat.says(NOT_LOGGED_IN, SIGN_IN_REFUSED);
      bench.executor.quiesce();
      awaitTurnClosed(bench, bench.tomId, threadId);

      var messagesAfterOut =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(
                      http.send("GET", "/v1/threads/" + threadId + "/messages", tom, null).body())
                  .get("messages");
      var signedOutNote =
          messagesAfterOut.stream()
              .filter(m -> "agent_signed_out".equals(m.get("reason")))
              .findFirst()
              .orElseThrow();
      assertEquals("claude-code", signedOutNote.get("agent"));
      assertEquals(bench.tomId, signedOutNote.get("for_person"));
      assertEquals(
          "Claude Code is not signed in. Sign in, then send your next message.",
          signedOutNote.get("text"));
      assertFalse(
          Boolean.TRUE.equals(
              AgentAuthStore.resolve(
                      bench.stores.db(),
                      bench.tomId,
                      "claude-code",
                      bench.stores.fdes().logins(),
                      authStore)
                  .signedIn()));

      // Wait for signed-out session bounce queued by ThreadTurnTap.closed
      bench.executor.quiesce();
      assertTrue(
          bench.turns.runner().seam().openSessions(threadId).isEmpty(),
          "signed-out session must be ended so next turn starts fresh");

      // Negative U1 test: PTY exits 0 WITHOUT saving credentials -> MUST fail (409), NOT complete!
      var beforeFailSignIn = shell.invocations().size();
      var startFail =
          http.send("POST", "/v1/agents/claude-code/sign-in", tom, Map.of("thread_id", threadId));
      assertEquals(201, startFail.statusCode(), startFail.body());
      var afterFailSignIn =
          shell.invocations().subList(beforeFailSignIn, shell.invocations().size());
      assertTrue(
          afterFailSignIn.stream().anyMatch(c -> c.contains("incus config device show")),
          "prepareSignIn must attach sail-person-auth on local sign-in container: "
              + afterFailSignIn);
      assertTrue(
          afterFailSignIn.stream().anyMatch(c -> c.contains("sail-person-auth-seed")),
          "prepareSignIn must seed sail-person-auth on local sign-in container: "
              + afterFailSignIn);
      var failFlowId = YamlUtil.parseMap(startFail.body()).get("id").toString();
      var failSubmit =
          http.send(
              "POST",
              "/v1/agents/claude-code/sign-in/" + failFlowId + "/code",
              tom,
              Map.of("code", "badcapture#state1"));
      assertEquals(409, failSubmit.statusCode(), failSubmit.body());
      assertTrue(failSubmit.body().contains("credentials were not saved"), failSubmit.body());
      var failStatus =
          YamlUtil.parseMap(
              http.send("GET", "/v1/agents/claude-code/sign-in/" + failFlowId, tom, null).body());
      assertEquals("failed", failStatus.get("state"));

      // Positive U1 test: PTY writes credentials + captures -> completed, re-seeds target thread,
      // and the VERY NEXT message in the same thread succeeds cleanly!
      captureCreds.set(true);
      var startOk =
          http.send("POST", "/v1/agents/claude-code/sign-in", tom, Map.of("thread_id", threadId));
      assertEquals(201, startOk.statusCode(), startOk.body());
      var okFlowId = YamlUtil.parseMap(startOk.body()).get("id").toString();
      var okSubmit =
          http.send(
              "POST",
              "/v1/agents/claude-code/sign-in/" + okFlowId + "/code",
              tom,
              Map.of("code", "goodcode#state2"));
      assertEquals(200, okSubmit.statusCode(), okSubmit.body());
      assertEquals("completed", YamlUtil.parseMap(okSubmit.body()).get("state"));
      assertTrue(
          Boolean.TRUE.equals(
              AgentAuthStore.resolve(
                      bench.stores.db(),
                      bench.tomId,
                      "claude-code",
                      bench.stores.fdes().logins(),
                      authStore)
                  .signedIn()));

      // Next message in the SAME thread ("Howdy?") -> prepareTurn seeds local person auth and
      // starts a fresh signed-in turn with reply text!
      var beforeNextTurn = shell.invocations().size();
      var postNext =
          http.send(
              "POST",
              "/v1/threads/" + threadId + "/messages",
              tom,
              Map.of("client_id", "u1-howdy", "text", "Howdy?", "when", "now"));
      assertEquals(201, postNext.statusCode(), postNext.body());
      bench.executor.quiesce();
      bench.chat.says(INIT, TEXT_STARTS, TEXT, ENDS);
      bench.executor.quiesce();
      awaitTurnClosed(bench, bench.tomId, threadId);

      var turnInvocations = shell.invocations().subList(beforeNextTurn, shell.invocations().size());
      assertTrue(
          turnInvocations.stream().anyMatch(c -> c.contains("incus config device show")),
          "prepareLocalTurn must attach sail-person-auth on every turn: " + turnInvocations);
      assertTrue(
          turnInvocations.stream().anyMatch(c -> c.contains("sail-person-auth-seed")),
          "prepareLocalTurn must seed sail-person-auth on every turn: " + turnInvocations);
      var finalMsgs =
          (List<Map<String, Object>>)
              YamlUtil.parseMap(
                      http.send("GET", "/v1/threads/" + threadId + "/messages", tom, null).body())
                  .get("messages");
      assertTrue(
          finalMsgs.stream()
              .anyMatch(m -> "claude-code".equals(m.get("author")) && "text".equals(m.get("kind"))),
          "next turn after guided sign-in must reply cleanly: " + finalMsgs);
    }
  }

  @Test
  void completionFallbackCaptureAndTurnPersonAuthBranchesAndSubSecondBundleWork(@TempDir Path dir)
      throws Exception {
    // Sub-second mtime_ms in PersonAuthBundle + parseMtimeMillis (U1 same-second capture fix)
    assertEquals(0L, PersonAuthBundle.parseMtimeMillis(null));
    assertEquals(0L, PersonAuthBundle.parseMtimeMillis(""));
    assertEquals(0L, PersonAuthBundle.parseMtimeMillis("not-a-number"));
    assertEquals(0L, PersonAuthBundle.parseMtimeMillis("-0.500"));
    assertEquals(0L, PersonAuthBundle.parseMtimeMillis("1700000000.-5"));
    assertEquals(0L, PersonAuthBundle.parseMtimeMillis("1700000000.+5"));
    assertEquals(0L, PersonAuthBundle.parseMtimeMillis("1700000000.123abc"));
    assertEquals(0L, PersonAuthBundle.parseMtimeMillis("1700000000."));
    assertEquals(1_700_000_000_000L, PersonAuthBundle.parseMtimeMillis("1700000000"));
    assertEquals(1_700_000_000_250L, PersonAuthBundle.parseMtimeMillis("1700000000.25"));
    assertEquals(1_700_000_000_987L, PersonAuthBundle.parseMtimeMillis("1700000000.987654"));

    var srcDir = Files.createDirectories(dir.resolve("src-auth"));
    var dstDir = Files.createDirectories(dir.resolve("dst-auth"));
    var srcCred = Files.createDirectories(srcDir.resolve(".claude")).resolve(".credentials.json");
    var dstCred = Files.createDirectories(dstDir.resolve(".claude")).resolve(".credentials.json");
    var baseSec = Instant.ofEpochSecond(1_735_140_000L);
    Files.writeString(dstCred, "{\"old\":true}");
    Files.setLastModifiedTime(dstCred, FileTime.from(baseSec.plusMillis(100)));
    Files.writeString(srcCred, "{\"fresh\":true}");
    Files.setLastModifiedTime(srcCred, FileTime.from(baseSec.plusMillis(600)));

    var packed = PersonAuthBundle.pack(srcDir);
    assertEquals(
        baseSec.plusMillis(600).toEpochMilli(),
        packed.get(".claude/.credentials.json").get("mtime_ms"));
    assertEquals(1, PersonAuthBundle.unpack(dstDir, packed), "same-second +500ms must overwrite");
    assertEquals("{\"fresh\":true}", Files.readString(dstCred));
    // Re-unpacking same mtime_ms is a no-op; legacy seconds-only bundle older than dst is skipped
    assertEquals(0, PersonAuthBundle.unpack(dstDir, packed));
    var legacyOlder =
        Map.of(
            ".claude/.credentials.json",
            Map.of(
                "b64",
                packed.get(".claude/.credentials.json").get("b64"),
                "mtime",
                baseSec.getEpochSecond()));
    assertEquals(0, PersonAuthBundle.unpack(dstDir, legacyOlder));
    // MAJOR #4: overflow mtime, invalid mtime_ms (-1 with positive mtime), and float timestamps
    // are safely rejected without throwing or falling back to mtime.
    var b64Cred = packed.get(".claude/.credentials.json").get("b64");
    var hostileBundle =
        Map.of(
            ".claude/.credentials.json",
            Map.of("b64", b64Cred, "mtime", Long.MAX_VALUE),
            ".claude.json",
            Map.of("b64", b64Cred, "mtime_ms", -1L, "mtime", baseSec.getEpochSecond() + 999),
            ".codex/auth.json",
            Map.of("b64", b64Cred, "mtime_ms", 1_735_140_999_000.5));
    assertEquals(0, PersonAuthBundle.unpack(dstDir, hostileBundle));

    // TurnPersonAuth + GuidedSignInCompletion branch coverage (100% JaCoCo)
    try (var bench = new ThreadBench(dir)) {
      var authStore = new PersonAuthStore(dir.resolve("p-auth"));
      var now = bench.stores.clock().instant();
      AgentAuthStore.recordSignedOutInTx(
          bench.stores.db(), bench.stores.streamLog(), bench.tomId, "claude-code", now);

      var okShell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
      var failShell =
          new ShellExec() {
            @Override
            public boolean isDryRun() {
              return false;
            }

            @Override
            public Result exec(List<String> command) throws IOException {
              throw new IOException("shell failure");
            }

            @Override
            public Result exec(List<String> command, Path workingDir, Duration timeout)
                throws IOException {
              throw new IOException("shell failure");
            }
          };

      // Null/blank guards
      assertNull(TurnPersonAuth.threadOwner(bench.stores.db(), null));
      assertNull(TurnPersonAuth.threadOwner(bench.stores.db(), " "));
      TurnPersonAuth.seedLocal(null, authStore, "acme-ws", bench.samId);
      TurnPersonAuth.seedLocal(okShell, authStore, "", bench.samId);
      TurnPersonAuth.seedLocal(okShell, authStore, "acme-ws", "");
      TurnPersonAuth.seedLocal(failShell, authStore, "acme-ws", bench.samId);
      TurnPersonAuth.seedThread(bench.stores.db(), okShell, null, null, authStore, null);
      TurnPersonAuth.seedThread(bench.stores.db(), okShell, null, null, authStore, "no-such-t");
      assertFalse(
          TurnPersonAuth.captureLocal(
              bench.stores.db(), null, authStore, "acme-ws", bench.samId, "claude-code", now));
      assertFalse(
          TurnPersonAuth.captureLocal(
              bench.stores.db(), okShell, null, "acme-ws", bench.samId, "claude-code", now));
      assertFalse(
          TurnPersonAuth.captureLocal(
              bench.stores.db(),
              okShell,
              PersonAuthStore.EMPTY,
              "acme-ws",
              bench.samId,
              "claude-code",
              now));
      assertFalse(
          TurnPersonAuth.captureLocal(
              bench.stores.db(), okShell, authStore, "", bench.samId, "claude-code", now));
      assertFalse(
          TurnPersonAuth.captureLocal(
              bench.stores.db(), okShell, authStore, "acme-ws", "", "claude-code", now));
      assertFalse(
          TurnPersonAuth.captureLocal(
              bench.stores.db(), okShell, authStore, "acme-ws", bench.samId, "", now));
      var exitFailShell = new ScriptedShellExecutor(new ShellExec.Result(1, "", "err"));
      assertFalse(
          TurnPersonAuth.captureLocal(
              bench.stores.db(),
              exitFailShell,
              authStore,
              "acme-ws",
              bench.samId,
              "claude-code",
              now));

      // Local fallback capture: before capture, no credential file exists on host; the capture
      // shell writes the fresh credential file into host person-auth, proving
      // GuidedSignInCompletion
      // runs fallback captureLocalSignInAuth + drainExternalRelay and then confirms signedIn!
      var personDir = authStore.personDir(bench.tomId);
      var credFile =
          Files.createDirectories(personDir.resolve(".claude")).resolve(".credentials.json");
      var capturingShell =
          new ShellExec() {
            @Override
            public boolean isDryRun() {
              return false;
            }

            @Override
            public Result exec(List<String> command) throws IOException {
              return exec(command, null, Duration.ofSeconds(5));
            }

            @Override
            public Result exec(List<String> command, Path workingDir, Duration timeout)
                throws IOException {
              Files.writeString(credFile, "{\"fallback\":true}");
              Files.setLastModifiedTime(credFile, FileTime.from(now.plusSeconds(5)));
              return new Result(0, "", "");
            }
          };

      var integrations =
          new IntegrationStore(
              bench.stores.db(),
              IntegrationSecrets.at(dir.resolve("s.key")),
              TransportValidator.strict(),
              bench.stores.clock());
      var policy =
          new ChannelTurnPolicy(
              bench.stores.db(),
              new RoutineStore(bench.stores.db(), bench.stores.clock()),
              integrations,
              bench.stores.messages(),
              bench.stores.clock(),
              null,
              capturingShell,
              TurnLifecycle.NOOP,
              bench.stores.runners(),
              null,
              authStore);
      bench.turns.asks().usePolicy(policy);

      var completion = new GuidedSignInCompletion(bench.stores, bench.turns, authStore);
      assertNull(completion.beforeStart(bench.tomId, "claude-code"));
      assertNull(completion.beforeStart(bench.tomId, "unknown-harness"));
      assertNull(completion.beforeStart("../bad", "claude-code"));
      assertNull(
          new GuidedSignInCompletion(bench.stores, bench.turns, PersonAuthStore.EMPTY)
              .beforeStart(bench.tomId, "claude-code"));
      var place = new ComputerDoors.SignInPlace("acme", "ws", 1L, null);
      assertTrue(
          completion.onCompleted(bench.tomId, "claude-code", null, place, true, null).isEmpty(),
          "fallback local capture must record fresh credentials and succeed");

      // MAJOR #2: stale credentials on disk with signed_out_at == null during interactive sign-in
      // must NOT report completed unless credentials are updated after beforeStart watermark!
      var staleWatermark = completion.beforeStart(bench.tomId, "claude-code");
      assertTrue(staleWatermark != null);
      var noopShell = new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
      var stalePolicy =
          new ChannelTurnPolicy(
              bench.stores.db(),
              new RoutineStore(bench.stores.db(), bench.stores.clock()),
              integrations,
              bench.stores.messages(),
              bench.stores.clock(),
              null,
              noopShell,
              TurnLifecycle.NOOP,
              bench.stores.runners(),
              null,
              authStore);
      bench.turns.asks().usePolicy(stalePolicy);
      assertEquals(
          Optional.of(GuidedSignInCompletion.CREDENTIALS_NOT_SAVED),
          completion.onCompleted(bench.tomId, "claude-code", null, place, true, staleWatermark),
          "interactive sign-in with stale creds and signed_out_at=null must fail");
      // Non-interactive ("already signed in" exit 0 during STARTING) succeeds on existing creds
      assertTrue(
          completion
              .onCompleted(bench.tomId, "claude-code", null, place, false, staleWatermark)
              .isEmpty());
      // API-key owner (sam) succeeds even during interactive sign-in
      assertTrue(
          completion
              .onCompleted(bench.samId, "claude-code", null, place, true, staleWatermark)
              .isEmpty());

      // MAJOR #1: transient exception during onSignInCompletedForThread after verified capture must
      // NOT mark an already-verified sign-in as FAILED.
      var throwingTurns =
          new MessagingRouter.Turns() {
            @Override
            public void posted(String threadId, String authorId, boolean nowArg) {}

            @Override
            public void settle() {}

            @Override
            public ai.singlr.sail.store.Positioned<ThreadStore.Thread> interrupt(
                String personId, String threadId) {
              throw new UnsupportedOperationException();
            }

            @Override
            public Map<String, Object> turnOf(ThreadStore.Thread thread) {
              return Map.of();
            }

            @Override
            public ThreadTurns.Steps steps(
                String personId, String threadId, String messageId, long after) {
              throw new UnsupportedOperationException();
            }

            @Override
            public ai.singlr.sail.store.ChannelStore.Flagged<
                    ai.singlr.sail.store.Created<ai.singlr.sail.store.ThreadMessages.Message>>
                answer(
                    String personId,
                    String threadId,
                    String messageId,
                    String clientId,
                    ai.singlr.sail.engine.ChatWire.Reply reply) {
              throw new UnsupportedOperationException();
            }

            @Override
            public boolean holds(
                String ownerId, String project, String workspace, String threadId) {
              return false;
            }

            @Override
            public ComputerDoors computers() {
              return ComputerDoors.none(bench.stores);
            }

            @Override
            public void onSignInCompletedForThread(String threadId, String harness) {
              throw new RuntimeException("transient remote end failure");
            }
          };
      var resilientCompletion = new GuidedSignInCompletion(bench.stores, throwingTurns, authStore);
      assertTrue(
          resilientCompletion
              .onCompleted(bench.tomId, "claude-code", "th-any", place, false, staleWatermark)
              .isEmpty(),
          "transient post-verification propagation failure must not fail verified sign-in");

      // Restore policy with okShell for remaining TurnPersonAuth checks
      bench.turns.asks().usePolicy(policy);

      // InterruptedException branch in TurnPersonAuth.seedLocal restores interrupt flag
      var interruptingShell =
          new ShellExec() {
            @Override
            public boolean isDryRun() {
              return false;
            }

            @Override
            public Result exec(List<String> command) throws InterruptedException {
              throw new InterruptedException("stop");
            }

            @Override
            public Result exec(List<String> command, Path workingDir, Duration timeout)
                throws InterruptedException {
              throw new InterruptedException("stop");
            }
          };
      TurnPersonAuth.seedLocal(interruptingShell, authStore, "acme-ws", bench.tomId);
      assertTrue(Thread.interrupted(), "seedLocal must preserve thread interrupt status");

      // seedThread for local running computer + remote CLOUD_INCUS + PERSONAL_MAC
      var thread =
          bench
              .stores
              .threads()
              .createThread(
                  bench.tomId,
                  bench.acmeChannel.id(),
                  "u1-seed-th",
                  "Seed",
                  "hi",
                  ThreadStore.Visibility.CHANNEL,
                  List.of(),
                  "claude-code")
              .value();
      bench
          .stores
          .db()
          .execute(
              "INSERT INTO thread_computers (thread_id, project, workspace, state, since, shared)"
                  + " VALUES (?1, 'acme', 'ws1', 'running', ?2, 0)",
              thread.id(),
              DateTimeUtils.toMillis(now));
      TurnPersonAuth.seedThread(bench.stores.db(), okShell, null, null, authStore, thread.id());

      var remoteRunner =
          bench
              .stores
              .runners()
              .enroll("cloud-u1", RunnerStore.Kind.CLOUD_INCUS, null, 8, bench.samId)
              .value()
              .runner();
      var macRunner =
          bench
              .stores
              .runners()
              .enroll("mac-u1", RunnerStore.Kind.PERSONAL_MAC, bench.samId, 4, bench.samId)
              .value()
              .runner();
      var registry = new RunnerRegistry((id, ev) -> {}, (id, fr) -> {}, id -> {});
      bench
          .stores
          .db()
          .execute(
              "UPDATE thread_computers SET runner_id = ?1 WHERE thread_id = ?2",
              remoteRunner.id(),
              thread.id());
      // Disconnected remote runner -> non-fatal log path
      TurnPersonAuth.seedThread(
          bench.stores.db(), okShell, bench.stores.runners(), registry, authStore, thread.id());
      // Empty personAuth store -> early return
      TurnPersonAuth.seedRemote(
          bench.stores.runners(),
          registry,
          PersonAuthStore.EMPTY,
          remoteRunner,
          thread.id(),
          "acme",
          "ws1");
      // Missing thread owner -> early return
      TurnPersonAuth.seedRemote(
          bench.stores.runners(), registry, authStore, remoteRunner, "no-thread", "acme", "ws1");
      // Empty person directory -> early return
      TurnPersonAuth.seedRemote(
          bench.stores.runners(),
          registry,
          new PersonAuthStore(dir.resolve("empty-p-auth")),
          remoteRunner,
          thread.id(),
          "acme",
          "ws1");
      // PERSONAL_MAC runner -> skipped (not CLOUD_INCUS)
      bench
          .stores
          .db()
          .execute(
              "UPDATE thread_computers SET runner_id = ?1 WHERE thread_id = ?2",
              macRunner.id(),
              thread.id());
      TurnPersonAuth.seedThread(
          bench.stores.db(), okShell, bench.stores.runners(), registry, authStore, thread.id());
      // Revoked runner -> skipped (findById returns empty after revoke)
      bench
          .stores
          .db()
          .execute(
              "UPDATE thread_computers SET runner_id = ?1 WHERE thread_id = ?2",
              remoteRunner.id(),
              thread.id());
      bench.stores.runners().revoke(remoteRunner.id());
      TurnPersonAuth.seedThread(
          bench.stores.db(), okShell, bench.stores.runners(), registry, authStore, thread.id());

      // endSessionsForHarness null guards + no-turns default methods
      bench.turns.onSignInCompletedForThread(null, "claude-code");
      bench.turns.runner().endSessionsForHarness(null, "claude-code");
      bench.turns.runner().endSessionsForHarness(thread.id(), null);
      var noTurns = MessagingRouter.Turns.none(bench.stores);
      noTurns.ensureLocalSignInAuthMount("acme-ws", bench.samId);
      assertFalse(noTurns.captureLocalSignInAuth("acme-ws", bench.samId, "claude-code"));
      noTurns.onSignInCompletedForThread(thread.id(), "claude-code");

      // Company Agent routine session bounce: open.harness() == "claude-code" while
      // open.logicalAgent() == routineId -> onSignInCompletedForThread bounces it cleanly!
      var routineId = "rt_00000000000000000000000000000001";
      var routineSess =
          bench
              .turns
              .runner()
              .seam()
              .open(thread.id(), bench.tomId, "acme", "tom", "claude-code", routineId, false);
      assertFalse(bench.turns.runner().seam().openSessions(thread.id()).isEmpty());
      bench.turns.onSignInCompletedForThread(thread.id(), "claude-code");
      assertTrue(
          bench.turns.runner().seam().openSessions(thread.id()).stream()
              .noneMatch(s -> s.id().equals(routineSess)),
          "Company Agent routine session using claude-code must be bounced after sign-in");

      // direct = 'participants' local turn still seeds the thread owner's person auth!
      bench
          .stores
          .db()
          .execute("UPDATE threads SET direct = 'participants' WHERE id = ?1", thread.id());
      var beforeDirectChannel = okShell.invocations().size();
      stalePolicy.prepareTurn(
          thread.id(), bench.acmeChannel.id(), "acme", "ws1", "claude-code", false);
      assertTrue(
          noopShell.invocations().stream().anyMatch(c -> c.contains("sail-person-auth-seed")),
          "direct=participants local turn must still seed thread owner person auth");
      assertEquals(beforeDirectChannel, okShell.invocations().size());

      // Remote target in GuidedSignInCompletion does not attempt local capture
      AgentAuthStore.recordSignedOutInTx(
          bench.stores.db(),
          bench.stores.streamLog(),
          bench.tomId,
          "claude-code",
          now.plusSeconds(60));
      var remotePlace = new ComputerDoors.SignInPlace("acme", "ws", 1L, remoteRunner.id());
      assertEquals(
          Optional.of(GuidedSignInCompletion.CREDENTIALS_NOT_SAVED),
          completion.onCompleted(bench.tomId, "claude-code", thread.id(), remotePlace, true, null));
      assertEquals(
          Optional.of(GuidedSignInCompletion.CREDENTIALS_NOT_SAVED),
          completion.onCompleted(bench.tomId, "claude-code", thread.id(), null, true, null));

      // TurnPolicy.DEFAULT U1 default methods
      assertFalse(
          TurnPolicy.DEFAULT.prepareTurn(
              thread.id(), bench.acmeChannel.id(), "acme", "ws", "claude-code", false));
      TurnPolicy.DEFAULT.seedThreadPersonAuth(thread.id());
      TurnPolicy.DEFAULT.ensureLocalSignInAuthMount("acme-ws", bench.tomId);
      assertFalse(TurnPolicy.DEFAULT.captureLocalSignInAuth("acme-ws", bench.tomId, "claude-code"));

      // GuidedSignInManager fail-closed when CompletionHook throws RuntimeException
      GuidedSignInPty throwingHookPty =
          (target, credential, handle, sessionName, harnessName) ->
              new GuidedSignInPty.Session() {
                private int step;

                @Override
                public PtyMessage read() {
                  return step++ == 0 ? new PtyMessage.SessionEnded("exited(0)") : null;
                }

                @Override
                public void sendInput(long seq, byte[] data) {}

                @Override
                public void kill() {}

                @Override
                public void close() {}
              };
      var manager =
          new GuidedSignInManager(
              throwingHookPty,
              bench.stores.clock(),
              (p, h, t, signInPlace, interactive, prev) -> {
                throw new IllegalStateException("hook failed");
              },
              Duration.ofMinutes(5),
              Duration.ofMinutes(5),
              Duration.ofSeconds(5),
              Duration.ofSeconds(5),
              4);
      var thrownHook =
          org.junit.jupiter.api.Assertions.assertThrows(
              ApiException.class,
              () ->
                  manager.start(
                      bench.tomId,
                      "cred",
                      "tom",
                      ai.singlr.sail.harness.Harnesses.of("claude-code"),
                      thread.id(),
                      new ComputerDoors.SignInPlace("acme", "tom", 1L)));
      assertEquals(GuidedSignInCompletion.CREDENTIALS_NOT_SAVED, thrownHook.getMessage());
    }

    // Closed database triggers GuidedSignInCompletion.drainQuietly catch path cleanly
    var closedDir = Files.createDirectories(dir.resolve("closed-drain"));
    try (var closedBench = new ThreadBench(closedDir)) {
      closedBench.stores.hub().setHasExternalPushSubscribers(() -> true);
      var closedCompletion =
          new GuidedSignInCompletion(closedBench.stores, closedBench.turns, null);
      closedBench.stores.db().close();
      org.junit.jupiter.api.Assertions.assertThrows(
          RuntimeException.class,
          () ->
              closedCompletion.onCompleted(
                  closedBench.tomId, "claude-code", null, null, true, null));
    }
  }

  private static void awaitTurnClosed(ThreadBench bench, String personId, String threadId)
      throws Exception {
    var deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(WAIT.toSeconds());
    while (System.nanoTime() < deadline) {
      if (!bench.stores.threads().thread(personId, threadId).value().turnOpen()) {
        return;
      }
      Thread.sleep(20);
    }
    throw new AssertionError("Turn did not close within timeout for thread " + threadId);
  }
}
