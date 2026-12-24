/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.push;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.api.MessagingRouter;
import ai.singlr.sail.config.ApnsConfig;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.DeviceStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.InboxItem;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.ThreadRename;
import ai.singlr.sail.store.ThreadStore;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.http.HttpClient;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.KeyPairGenerator;
import java.security.Signature;
import java.security.spec.ECGenParameterSpec;
import java.time.Instant;
import java.time.InstantSource;
import java.util.Base64;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import java.util.stream.Collectors;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end tests for {@link ApnsJwtSigner}, {@link ApnsClient}, {@link PushPayloads}, and {@link
 * PushNotificationDispatcher}.
 */
class ApnsAndPushDispatcherTest {

  private static final String TOKEN_1 =
      "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

  @Test
  void jwtSignerValidatesP256SignsEs256P1363CachesAndHandlesClockStepBack(@TempDir Path tmp)
      throws Exception {
    // Reject non-P-256 curve (P-384) at load time.
    var p384 = KeyPairGenerator.getInstance("EC");
    p384.initialize(new ECGenParameterSpec("secp384r1"));
    var p384Pem = toPkcs8Pem(p384.generateKeyPair().getPrivate().getEncoded());
    assertThrows(IOException.class, () -> ApnsJwtSigner.parsePkcs8Pem(p384Pem));

    var kpg = KeyPairGenerator.getInstance("EC");
    kpg.initialize(new ECGenParameterSpec("secp256r1"));
    var kp = kpg.generateKeyPair();

    var p8 = tmp.resolve("AuthKey_KEY1234567.p8");
    Files.writeString(p8, toPkcs8Pem(kp.getPrivate().getEncoded()));

    var now = new AtomicReference<>(Instant.parse("2026-12-21T12:00:00Z"));
    var signer = ApnsJwtSigner.fromPemFile("KEY1234567", ApnsConfig.DEFAULT_TEAM_ID, p8, now::get);

    var jwt1 = signer.token();
    var parts = jwt1.split("\\.");
    assertEquals(3, parts.length);

    var header =
        YamlUtil.parseMap(
            new String(Base64.getUrlDecoder().decode(parts[0]), StandardCharsets.UTF_8));
    assertEquals("ES256", header.get("alg"));
    assertEquals("KEY1234567", header.get("kid"));

    var claims =
        YamlUtil.parseMap(
            new String(Base64.getUrlDecoder().decode(parts[1]), StandardCharsets.UTF_8));
    assertEquals(ApnsConfig.DEFAULT_TEAM_ID, claims.get("iss"));
    assertEquals(now.get().getEpochSecond(), ((Number) claims.get("iat")).longValue());

    // Cryptographically verify P1363 ES256 64-byte signature with the EC public key.
    var sigBytes = Base64.getUrlDecoder().decode(parts[2]);
    assertEquals(64, sigBytes.length);
    var verifier = Signature.getInstance("SHA256withECDSAinP1363Format");
    verifier.initVerify(kp.getPublic());
    verifier.update((parts[0] + "." + parts[1]).getBytes(StandardCharsets.US_ASCII));
    assertTrue(verifier.verify(sigBytes));

    // Cached within 45 minutes.
    now.set(now.get().plusSeconds(44 * 60));
    assertEquals(jwt1, signer.token());

    // Refreshed at 45 minutes.
    now.set(now.get().plusSeconds(60));
    var jwt2 = signer.token();
    assertNotEquals(jwt1, jwt2);

    // Wall-clock step-back forces refresh instead of reusing future-dated token.
    now.set(now.get().minusSeconds(30));
    var jwt3 = signer.token();
    assertNotEquals(jwt2, jwt3);

    // invalidateIfMatches ignores mismatched token and invalidates matching token.
    now.set(now.get().plusSeconds(1));
    signer.invalidateIfMatches(jwt1);
    assertEquals(jwt3, signer.token());
    signer.invalidateIfMatches(jwt3);
    assertNotEquals(jwt3, signer.token());
  }

  @Test
  void apnsClientPinsConfiguredTopicRetriesExpiredJwtAndClassifiesResponses() throws Exception {
    var kpg = KeyPairGenerator.getInstance("EC");
    kpg.initialize(new ECGenParameterSpec("secp256r1"));
    var kp = kpg.generateKeyPair();
    var now = new AtomicReference<>(Instant.parse("2026-12-21T12:00:00Z"));
    var signer =
        new ApnsJwtSigner("KEY1234567", ApnsConfig.DEFAULT_TEAM_ID, kp.getPrivate(), now::get);

    var calls = new AtomicInteger();
    var lastPath = new AtomicReference<String>();
    var lastHeaders = new AtomicReference<Map<String, List<String>>>();
    var server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    server.createContext(
        "/3/device/",
        exchange -> {
          var n = calls.incrementAndGet();
          lastPath.set(exchange.getRequestURI().getPath());
          lastHeaders.set(
              exchange.getRequestHeaders().entrySet().stream()
                  .collect(
                      Collectors.toMap(
                          e -> e.getKey().toLowerCase(Locale.ROOT),
                          e -> List.copyOf(e.getValue()))));
          exchange.getRequestBody().readAllBytes();
          int status;
          String respBody;
          switch (n) {
            case 1 -> {
              status = 403;
              respBody = "{\"reason\":\"ExpiredProviderToken\"}";
            }
            case 2 -> {
              status = 200;
              respBody = "";
            }
            case 3 -> {
              status = 410;
              respBody = "{\"reason\":\"Unregistered\"}";
            }
            case 4 -> {
              status = 400;
              respBody = "{\"reason\":\"BadDeviceToken\"}";
            }
            case 5 -> {
              status = 400;
              respBody = "{\"reason\":\"DeviceTokenNotForTopic\"}";
            }
            default -> {
              status = 500;
              respBody = "{\"reason\":\"InternalServerError\"}";
            }
          }
          var bytes = respBody.getBytes(StandardCharsets.UTF_8);
          exchange.sendResponseHeaders(status, bytes.length == 0 ? -1 : bytes.length);
          if (bytes.length > 0) {
            try (var out = exchange.getResponseBody()) {
              out.write(bytes);
            }
          }
          exchange.close();
        });
    server.setExecutor(Executors.newVirtualThreadPerTaskExecutor());
    server.start();

    var origin = "http://127.0.0.1:" + server.getAddress().getPort();
    var http = HttpClient.newBuilder().version(HttpClient.Version.HTTP_1_1).build();
    try (var client = new ApnsClient(signer, ApnsConfig.DEFAULT_TOPIC, origin, origin, http)) {
      // Even if a stale DB row has a different app bundle ID, ApnsClient MUST pin the configured
      // server topic on the team-wide .p8 key.
      var device =
          new DeviceStore.Device(
              "fde_1",
              "dev-1",
              "ios",
              TOKEN_1,
              "production",
              "com.other.untrusted.app",
              now.get(),
              now.get());
      var msg =
          PushPayloads.inboxAlert(
              "inb-1",
              InboxItem.Kind.APPROVAL,
              "thr-1",
              "ch-1",
              "Deploy",
              "Approve push?",
              "thr-1.2",
              List.of("allow", "allow_always", "deny"),
              3L);

      // Call 1 returns 403 ExpiredProviderToken -> client invalidates & retries -> Call 2 returns
      // 200.
      assertEquals(PushSender.Outcome.DELIVERED, client.send(device, msg));
      assertEquals(2, calls.get());
      assertEquals("/3/device/" + TOKEN_1, lastPath.get());
      assertEquals("alert", lastHeaders.get().get("apns-push-type").getFirst());
      assertEquals("10", lastHeaders.get().get("apns-priority").getFirst());
      assertEquals("inbox:inb-1", lastHeaders.get().get("apns-collapse-id").getFirst());
      assertEquals(ApnsConfig.DEFAULT_TOPIC, lastHeaders.get().get("apns-topic").getFirst());
      assertTrue(lastHeaders.get().get("authorization").getFirst().startsWith("bearer "));

      // Call 3: 410 Unregistered -> INVALID_TOKEN.
      assertEquals(PushSender.Outcome.INVALID_TOKEN, client.send(device, msg));
      // Call 4: 400 BadDeviceToken -> INVALID_TOKEN.
      assertEquals(PushSender.Outcome.INVALID_TOKEN, client.send(device, msg));
      // Call 5: 400 DeviceTokenNotForTopic -> FAILED (must NOT wipe valid user devices).
      assertEquals(PushSender.Outcome.FAILED, client.send(device, msg));
      // Call 6: 500 -> FAILED.
      assertEquals(PushSender.Outcome.FAILED, client.send(device, msg));
    } finally {
      server.stop(0);
    }
  }

  @Test
  void payloadsScopeTerminalCollapseIdsPreserveSurrogatePairsAndEnforce4KiBCap() {
    // Distinct threads with identical session names get distinct collapse IDs.
    var cidA = PushPayloads.terminalCollapseId("thr-alpha", "app-claude");
    var cidB = PushPayloads.terminalCollapseId("thr-beta", "app-claude");
    assertNotEquals(cidA, cidB);
    assertTrue(cidA.getBytes(StandardCharsets.UTF_8).length <= 64);

    // Code-point truncation never splits UTF-16 emoji surrogate pairs.
    var emojis = "🚀".repeat(300);
    var truncated = PushPayloads.truncate(emojis, 240);
    assertEquals(240, truncated.codePointCount(0, truncated.length()));
    assertFalse(Character.isHighSurrogate(truncated.charAt(truncated.length() - 2)));

    // Oversized JSON payload (e.g. huge options + multi-byte text) is shrunk to <= 4,096 UTF-8
    // bytes.
    var hugeOptions = List.of("a".repeat(2000), "b".repeat(2000), "c".repeat(2000));
    var msg =
        PushPayloads.inboxAlert(
            "inb-big",
            InboxItem.Kind.APPROVAL,
            "thr-1",
            "ch-1",
            "🔥".repeat(240),
            "🚀".repeat(240),
            "thr-1.2",
            hugeOptions,
            1L);
    var bytes = YamlUtil.dumpJson(msg.payload()).getBytes(StandardCharsets.UTF_8);
    assertTrue(
        bytes.length <= PushPayloads.MAX_APNS_PAYLOAD_BYTES,
        "APNs payload exceeded 4096 bytes: " + bytes.length);

    // M6.3: Strict two option shapes for iOS push categories; anything else carries no category.
    assertEquals(
        PushPayloads.CATEGORY_APPROVAL,
        PushPayloads.categoryFor(List.of("allow", "allow_always", "deny")));
    assertEquals(
        PushPayloads.CATEGORY_APPROVAL,
        PushPayloads.categoryFor(List.of("deny", "allow", "allow_always")));
    assertEquals(
        PushPayloads.CATEGORY_ASK_CHOICES, PushPayloads.categoryFor(List.of("allow", "deny")));
    assertEquals(
        PushPayloads.CATEGORY_ASK_CHOICES, PushPayloads.categoryFor(List.of("deny", "allow")));
    assertEquals(null, PushPayloads.categoryFor(List.of("Staging", "Production")));
    assertEquals(null, PushPayloads.categoryFor(List.of("allow")));
    assertEquals(null, PushPayloads.categoryFor(List.of("allow", "allow_always", "deny", "extra")));
    assertEquals(null, PushPayloads.categoryFor(List.of("allow", "allow", "deny")));
    assertEquals(null, PushPayloads.categoryFor(java.util.Arrays.asList("allow", null, "deny")));
    assertEquals(null, PushPayloads.categoryFor(List.of()));
    assertEquals(null, PushPayloads.categoryFor(null));

    var customChoicesMsg =
        PushPayloads.inboxAlert(
            "inb-custom",
            InboxItem.Kind.APPROVAL,
            "thr-1",
            "ch-1",
            "Pick target",
            "Deploy to which environment?",
            "thr-1.5",
            List.of("Staging", "Production"),
            1L);
    var customAps = (Map<?, ?>) customChoicesMsg.payload().get("aps");
    assertFalse(customAps.containsKey("category"), "custom labels must carry no aps.category");
  }

  @Test
  void dispatcherHandlesInboxSuppressesActiveViewerTracksTerminalAttentionAndDropsDeadTokens() {
    var now = Instant.parse("2026-12-21T12:00:00Z");
    InstantSource clock = () -> now;
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      var log = new StreamLog(db, StreamLog.Listener.NONE);
      var fdes = new FdeStore(db);
      var ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
      var channels = new ChannelStore(db, log);
      var threads = new ThreadStore(db, log);
      var ch = channels.createChannel(ada, "c-ch1", "ops").value();
      var thr =
          threads
              .createThread(
                  ada,
                  ch.id(),
                  "c-t1",
                  "Release",
                  "deploy?",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      var devices = new DeviceStore(db, clock);
      var inbox = new InboxStore(db, log, clock);
      var alertItem = inbox.postAlert(ada, thr.id(), "Approve deploy?").orElseThrow();
      devices.upsert(ada, "iphone-1", "ios", TOKEN_1, "production", "sh.standardapplied.sail");

      var sent = new CopyOnWriteArrayList<PushSender.Message>();
      var nextOutcome = new AtomicReference<>(PushSender.Outcome.DELIVERED);
      PushSender fakeSender =
          (device, message) -> {
            sent.add(message);
            return nextOutcome.get();
          };
      var viewing = new AtomicBoolean(false);
      var terminalSnapshots =
          new AtomicReference<Optional<List<PushNotificationDispatcher.TerminalSnapshot>>>(
              Optional.of(List.of()));

      try (var dispatcher =
          new PushNotificationDispatcher(
              devices,
              inbox,
              fakeSender,
              (p, t) -> viewing.get(),
              (p, t) -> terminalSnapshots.get(),
              Runnable::run)) {
        assertTrue(dispatcher.hasRegisteredDevices());
        assertEquals(0L, dispatcher.droppedCount());

        // 1. Approval inbox item -> fires alert with SAIL_APPROVAL category.
        var approvalEvent =
            eventOf(
                1L,
                "ch-1",
                "thr-1",
                ada,
                StreamLog.EventType.INBOX_ADDED,
                Map.of(
                    "id",
                    "inb-1",
                    "kind",
                    "approval",
                    "thread_id",
                    "thr-1",
                    "channel_id",
                    "ch-1",
                    "thread_title",
                    "Release",
                    "text",
                    "Approve deploy?",
                    "message",
                    "thr-1.2",
                    "options",
                    List.of("allow", "allow_always", "deny"),
                    "state",
                    "open",
                    "inbox_needs_you",
                    1L),
                now);
        dispatcher.onStreamEvent(approvalEvent, StreamLog.Audience.person("ch-1", "thr-1", ada));
        assertEquals(1, sent.size());
        var first = sent.getFirst();
        assertEquals("alert", first.pushType());
        assertEquals(10, first.priority());
        assertEquals("inbox:inb-1", first.collapseId());
        var aps = (Map<?, ?>) first.payload().get("aps");
        assertEquals(PushPayloads.CATEGORY_APPROVAL, aps.get("category"));
        assertEquals(1L, aps.get("badge"));

        // 2. Review item (!needsYou) -> no push.
        var reviewEvent =
            eventOf(
                2L,
                "ch-1",
                "thr-1",
                ada,
                StreamLog.EventType.INBOX_ADDED,
                Map.of("id", "inb-rev", "kind", "review", "thread_id", "thr-1", "state", "open"),
                now);
        dispatcher.onStreamEvent(reviewEvent, StreamLog.Audience.person("ch-1", "thr-1", ada));
        assertEquals(1, sent.size());

        // 3. Active viewer suppresses alert push.
        viewing.set(true);
        dispatcher.onStreamEvent(approvalEvent, StreamLog.Audience.person("ch-1", "thr-1", ada));
        assertEquals(1, sent.size());

        // Terminal attention raised while actively viewing -> suppressed AND never emits a spurious
        // withdraw when attention later clears!
        var att =
            new PtyMessage.Attention(
                "blocked", "permission", "Claude Code", "trust this folder", now.toEpochMilli());
        terminalSnapshots.set(
            Optional.of(
                List.of(
                    new PushNotificationDispatcher.TerminalSnapshot(
                        "Fix bug", "app-claude", "API server", 0, att))));
        var termEvent =
            eventOf(
                4L,
                "",
                "thr-1",
                ada,
                StreamLog.EventType.TERMINAL_SESSIONS_CHANGED,
                Map.of("thread_id", "thr-1"),
                now);
        dispatcher.onStreamEvent(termEvent, StreamLog.Audience.personOnly(ada));
        assertEquals(1, sent.size());
        terminalSnapshots.set(Optional.of(List.of()));
        dispatcher.onStreamEvent(termEvent, StreamLog.Audience.personOnly(ada));
        assertEquals(1, sent.size());
        viewing.set(false);

        // 4. Inbox removed -> fires silent background withdrawal with updated badge 0.
        inbox.done(ada, alertItem.id());
        var removedEvent =
            eventOf(
                3L,
                "ch-1",
                "thr-1",
                ada,
                StreamLog.EventType.INBOX_REMOVED,
                Map.of("id", "inb-1", "inbox_needs_you", 0L),
                now);
        dispatcher.onStreamEvent(removedEvent, StreamLog.Audience.person("ch-1", "thr-1", ada));
        assertEquals(2, sent.size());
        assertEquals("background", sent.get(1).pushType());
        assertEquals(5, sent.get(1).priority());
        assertEquals("inbox:inb-1", sent.get(1).collapseId());

        // 5. Terminal attention raised (attached == 0, not viewing) -> fires once, dedupes repeat.
        var expectedCollapse = PushPayloads.terminalCollapseId("thr-1", "app-claude");
        terminalSnapshots.set(
            Optional.of(
                List.of(
                    new PushNotificationDispatcher.TerminalSnapshot(
                        "Fix bug", "app-claude", "API server", 0, att))));
        dispatcher.onStreamEvent(termEvent, StreamLog.Audience.personOnly(ada));
        dispatcher.onStreamEvent(termEvent, StreamLog.Audience.personOnly(ada));
        assertEquals(3, sent.size());
        assertEquals(expectedCollapse, sent.get(2).collapseId());

        // Transient reader failure (Optional.empty()) MUST NOT withdraw or wipe dedup state!
        terminalSnapshots.set(Optional.empty());
        dispatcher.onStreamEvent(termEvent, StreamLog.Audience.personOnly(ada));
        assertEquals(3, sent.size());
        // Recovery with unchanged attention MUST NOT re-alert!
        terminalSnapshots.set(
            Optional.of(
                List.of(
                    new PushNotificationDispatcher.TerminalSnapshot(
                        "Fix bug", "app-claude", "API server", 0, att))));
        dispatcher.onStreamEvent(termEvent, StreamLog.Audience.personOnly(ada));
        assertEquals(3, sent.size());

        // Attention clears -> silent withdraw push.
        terminalSnapshots.set(
            Optional.of(
                List.of(
                    new PushNotificationDispatcher.TerminalSnapshot(
                        "Fix bug", "app-claude", "API server", 0, PtyMessage.Attention.NONE))));
        dispatcher.onStreamEvent(termEvent, StreamLog.Audience.personOnly(ada));
        assertEquals(4, sent.size());
        assertEquals("background", sent.get(3).pushType());
        assertEquals(expectedCollapse, sent.get(3).collapseId());

        // 6. INVALID_TOKEN automatically deletes the device from DeviceStore.
        nextOutcome.set(PushSender.Outcome.INVALID_TOKEN);
        dispatcher.onStreamEvent(approvalEvent, StreamLog.Audience.person("ch-1", "thr-1", ada));
        assertFalse(devices.hasAnyDevices());
      }
    }
  }

  @Test
  void dispatcherSendsUnifiedBadgeCountAcrossInboxAlertsTerminalAlertsAndWithdraws() {
    var now = Instant.parse("2026-12-21T12:00:00Z");
    InstantSource clock = () -> now;
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      var log = new StreamLog(db, StreamLog.Listener.NONE);
      var fdes = new FdeStore(db);
      var ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
      var channels = new ChannelStore(db, log);
      var threads = new ThreadStore(db, log);
      var ch = channels.createChannel(ada, "c-ch-u", "ops").value();
      var thr =
          threads
              .createThread(
                  ada,
                  ch.id(),
                  "c-t-u",
                  "Release",
                  "deploy?",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      var devices = new DeviceStore(db, clock);
      var inbox = new InboxStore(db, log, clock);
      var alertItem = inbox.postAlert(ada, thr.id(), "Approve deploy?").orElseThrow();
      devices.upsert(ada, "iphone-1", "ios", TOKEN_1, "production", "sh.standardapplied.sail");

      var sent = new CopyOnWriteArrayList<PushSender.Message>();
      var terminalSnapshots =
          new AtomicReference<Optional<List<PushNotificationDispatcher.TerminalSnapshot>>>(
              Optional.of(List.of()));
      var terminalAttention = new AtomicInteger(0);

      try (var dispatcher =
          new PushNotificationDispatcher(
              devices,
              inbox,
              (device, message) -> {
                sent.add(message);
                return PushSender.Outcome.DELIVERED;
              },
              (p, t) -> false,
              (p, t) -> terminalSnapshots.get(),
              personId -> terminalAttention.get(),
              tid -> Optional.of(ada),
              Runnable::run)) {
        // 1. 1 inbox item + 2 unattached attending terminals -> inbox alert carries badge 3.
        terminalAttention.set(2);
        var approvalEvent =
            eventOf(
                1L,
                ch.id(),
                thr.id(),
                ada,
                StreamLog.EventType.INBOX_ADDED,
                Map.of(
                    "id",
                    "inb-1",
                    "kind",
                    "approval",
                    "thread_id",
                    thr.id(),
                    "channel_id",
                    ch.id(),
                    "thread_title",
                    "Release",
                    "text",
                    "Approve deploy?",
                    "message",
                    thr.id() + ".2",
                    "options",
                    List.of("allow", "deny"),
                    "state",
                    "open",
                    "inbox_needs_you",
                    1L),
                now);
        dispatcher.onStreamEvent(approvalEvent, StreamLog.Audience.person(ch.id(), thr.id(), ada));
        assertEquals(1, sent.size());
        assertEquals(3L, ((Map<?, ?>) sent.get(0).payload().get("aps")).get("badge"));
        assertEquals(
            PushPayloads.CATEGORY_ASK_CHOICES,
            ((Map<?, ?>) sent.get(0).payload().get("aps")).get("category"));

        // 2. Inbox item removed while 2 terminals still attend -> withdraw carries badge 2.
        inbox.done(ada, alertItem.id());
        var removedEvent =
            eventOf(
                2L,
                ch.id(),
                thr.id(),
                ada,
                StreamLog.EventType.INBOX_REMOVED,
                Map.of("id", "inb-1", "inbox_needs_you", 0L),
                now);
        dispatcher.onStreamEvent(removedEvent, StreamLog.Audience.person(ch.id(), thr.id(), ada));
        assertEquals(2, sent.size());
        assertEquals("background", sent.get(1).pushType());
        assertEquals(2L, ((Map<?, ?>) sent.get(1).payload().get("aps")).get("badge"));

        // 3. Terminal attention raised with 0 inbox + 1 terminal -> alert carries badge 1.
        var att =
            new PtyMessage.Attention(
                "blocked", "permission", "Claude Code", "trust this folder", now.toEpochMilli());
        terminalAttention.set(1);
        terminalSnapshots.set(
            Optional.of(
                List.of(
                    new PushNotificationDispatcher.TerminalSnapshot(
                        "Fix bug", "app-claude", "API server", 0, att))));
        var termEvent =
            eventOf(
                3L,
                "",
                thr.id(),
                ada,
                StreamLog.EventType.TERMINAL_SESSIONS_CHANGED,
                Map.of("thread_id", thr.id()),
                now);
        dispatcher.onStreamEvent(termEvent, StreamLog.Audience.personOnly(ada));
        assertEquals(3, sent.size());
        assertEquals("alert", sent.get(2).pushType());
        assertEquals(1L, ((Map<?, ?>) sent.get(2).payload().get("aps")).get("badge"));

        // 4. Client attaches shown (attached == 1) -> silent withdraw carries badge 0.
        terminalAttention.set(0);
        terminalSnapshots.set(
            Optional.of(
                List.of(
                    new PushNotificationDispatcher.TerminalSnapshot(
                        "Fix bug", "app-claude", "API server", 1, att))));
        dispatcher.onStreamEvent(termEvent, StreamLog.Audience.personOnly(ada));
        assertEquals(4, sent.size());
        assertEquals("background", sent.get(3).pushType());
        assertEquals(0L, ((Map<?, ?>) sent.get(3).payload().get("aps")).get("badge"));

        // 5. COMPUTER_CHANGED (stopped) withdraws previously pushed terminal_attention.
        terminalAttention.set(1);
        terminalSnapshots.set(
            Optional.of(
                List.of(
                    new PushNotificationDispatcher.TerminalSnapshot(
                        "Fix bug", "app-claude", "API server", 0, att))));
        dispatcher.onStreamEvent(termEvent, StreamLog.Audience.personOnly(ada));
        assertEquals(5, sent.size());
        terminalAttention.set(0);
        var compStopped =
            eventOf(
                5L,
                ch.id(),
                thr.id(),
                null,
                StreamLog.EventType.COMPUTER_CHANGED,
                Map.of("kind", "workspace", "state", "stopped"),
                now);
        dispatcher.onStreamEvent(compStopped, StreamLog.Audience.thread(ch.id(), thr.id(), null));
        assertEquals(6, sent.size());
        assertEquals("background", sent.get(5).pushType());
        assertEquals(0L, ((Map<?, ?>) sent.get(5).payload().get("aps")).get("badge"));
        assertEquals(
            PushPayloads.terminalCollapseId(thr.id(), "app-claude"), sent.get(5).collapseId());

        // 6. THREAD_REMOVED withdraws tracked terminal_attention.
        terminalAttention.set(1);
        dispatcher.onStreamEvent(termEvent, StreamLog.Audience.personOnly(ada));
        assertEquals(7, sent.size());
        terminalAttention.set(0);
        var thrRemoved =
            eventOf(
                6L,
                ch.id(),
                thr.id(),
                ada,
                StreamLog.EventType.THREAD_REMOVED,
                Map.of("id", thr.id()),
                now);
        dispatcher.onStreamEvent(thrRemoved, StreamLog.Audience.person(ch.id(), thr.id(), ada));
        assertEquals(8, sent.size());
        assertEquals("background", sent.get(7).pushType());
        assertEquals(0L, ((Map<?, ?>) sent.get(7).payload().get("aps")).get("badge"));

        // 7. CHANNEL_REMOVED reconciles tracked threads and withdraws inaccessible terminal alerts.
        terminalAttention.set(1);
        dispatcher.onStreamEvent(termEvent, StreamLog.Audience.personOnly(ada));
        assertEquals(9, sent.size());
        terminalAttention.set(0);
        terminalSnapshots.set(Optional.of(List.of()));
        var chRemoved =
            eventOf(
                7L,
                ch.id(),
                null,
                ada,
                StreamLog.EventType.CHANNEL_REMOVED,
                Map.of("id", ch.id()),
                now);
        dispatcher.onStreamEvent(chRemoved, StreamLog.Audience.person(ch.id(), null, ada));
        assertEquals(10, sent.size());
        assertEquals("background", sent.get(9).pushType());
        assertEquals(0L, ((Map<?, ?>) sent.get(9).payload().get("aps")).get("badge"));
      }
    }
  }

  @Test
  void threadRenameRefreshesInboxStreamWithoutReAlertingOrWithdrawingSnoozedApnsPushes() {
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      var stores = MessagingRouter.Stores.open(db);
      var clock = stores.clock();
      var now = clock.instant();
      var observedEvents = new CopyOnWriteArrayList<StreamLog.Event>();
      var sent = new CopyOnWriteArrayList<PushSender.Message>();
      var owner = stores.fdes().add("owen", "Owen", "owen@example.com", "admin").id();
      var ada = stores.fdes().add("ada", "Ada", "ada@example.com", "member").id();
      stores
          .devices()
          .upsert(ada, "iphone-ada", "ios", TOKEN_1, "production", "sh.standardapplied.sail");

      var ch = stores.channels().createChannel(owner, "c-rename-push", "ops").value();
      stores.channels().addMember(owner, ch.id(), ada);
      var thr =
          stores
              .threads()
              .createThread(
                  owner,
                  ch.id(),
                  "th-rename-push",
                  "Initial title",
                  "@ada please check",
                  ThreadStore.Visibility.CHANNEL,
                  List.of(ada))
              .value();
      // Add a second active needs_you item (task wait) and snooze Ada's mention item so we verify
      // BOTH an open needs_you item and a snoozed needs_you item during rename.
      stores.tasks().put(owner, thr.id(), new TaskStore.Change(null, null, ada, null, null, null));
      var mentionItem =
          stores.inbox().page(ada, null, 20).value().items().stream()
              .filter(it -> it.kind() == InboxItem.Kind.MENTION)
              .findFirst()
              .orElseThrow();
      stores.inbox().snooze(ada, mentionItem.id(), new InboxItem.Until(now.plusSeconds(3600)));

      // Also create a routine desk thread with an open mention for Ada to cover desk renames.
      var routines = new RoutineStore(db, clock);
      var deskRoutine =
          routines
              .create(
                  owner,
                  new RoutineTypes.CreateSpec(
                      "push-chief",
                      "Push Chief",
                      "Daily check",
                      true,
                      RoutineTypes.TriggerKind.SCHEDULE,
                      "0 8 * * 1-5",
                      "UTC",
                      ch.id(),
                      owner,
                      "claude-code",
                      "Check.",
                      RoutineTypes.ThreadMode.REUSE_THREAD,
                      500L,
                      RoutineTypes.ApprovalPolicy.ASK_OUTBOUND,
                      null,
                      true,
                      RoutineTypes.RuntimeKind.HARNESS,
                      null,
                      RoutineTypes.CloakMode.INHERIT,
                      null,
                      0L),
                  true)
              .value()
              .routine();
      stores.inbox().postAlert(ada, deskRoutine.threadId(), "Desk needs attention");

      try (var dispatcher =
          new PushNotificationDispatcher(
              stores.devices(),
              stores.inbox(),
              (device, message) -> {
                sent.add(message);
                return PushSender.Outcome.DELIVERED;
              },
              (p, t) -> false,
              (p, t) -> Optional.of(List.of()),
              Runnable::run)) {
        stores
            .hub()
            .setOnAppended(
                (event, audience) -> {
                  observedEvents.add(event);
                  dispatcher.onStreamEvent(event, audience);
                });

        // Renaming the thread emits silent inbox.changed for both open + snoozed items on the
        // stream, with ZERO APNs alerts and ZERO spurious snoozed withdrawals.
        ThreadRename.rename(stores.threads(), owner, thr.id(), "Renamed launch");
        var inboxChanged =
            observedEvents.stream()
                .filter(e -> e.type() == StreamLog.EventType.INBOX_CHANGED)
                .toList();
        assertEquals(2, inboxChanged.size());
        assertTrue(inboxChanged.stream().allMatch(StreamLog.Event::silent));
        assertTrue(sent.isEmpty(), "thread rename must not re-alert or withdraw APNs pushes");

        // Renaming the routine desk thread also refreshes inbox silently with ZERO APNs pushes.
        observedEvents.clear();
        routines.update(
            owner,
            deskRoutine.id(),
            new RoutineTypes.UpdateSpec(
                "Push Chief v2",
                null,
                null,
                null,
                null,
                null,
                null,
                null,
                null,
                null,
                null,
                null,
                null),
            true);
        var deskInboxChanged =
            observedEvents.stream()
                .filter(e -> e.type() == StreamLog.EventType.INBOX_CHANGED)
                .toList();
        assertEquals(1, deskInboxChanged.size());
        assertTrue(deskInboxChanged.getFirst().silent());
        assertTrue(sent.isEmpty(), "routine desk rename must not re-alert APNs pushes");

        // Real state transitions (e.g., reopening the snoozed mention) MUST still trigger APNs.
        stores.inbox().reopen(ada, mentionItem.id());
        assertEquals(1, sent.size());
        assertEquals("alert", sent.getFirst().pushType());
      }
    }
  }

  private static String toPkcs8Pem(byte[] encoded) {
    return "-----BEGIN PRIVATE KEY-----\n"
        + Base64.getMimeEncoder(64, "\n".getBytes(StandardCharsets.US_ASCII))
            .encodeToString(encoded)
        + "\n-----END PRIVATE KEY-----\n";
  }

  private static StreamLog.Event eventOf(
      long seq,
      String channelId,
      String threadId,
      String personId,
      StreamLog.EventType type,
      Map<String, Object> object,
      Instant at) {
    var envelope = Map.of("schema_version", 1, "type", type.wire(), "object", object);
    return new StreamLog.Event(
        seq, channelId, threadId, personId, type, YamlUtil.dumpJson(envelope), at);
  }
}
