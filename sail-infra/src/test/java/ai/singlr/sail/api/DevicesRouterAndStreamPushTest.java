/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.DeviceStore;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TerminalSessionTitleStore;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.CopyOnWriteArrayList;
import org.junit.jupiter.api.Test;

/**
 * Covers {@link DevicesRouter} ({@code PUT}/{@code DELETE /v1/me/devices/{device_id}}) and {@link
 * StreamHub}'s active-viewer suppression + background push terminal relay hooks.
 */
class DevicesRouterAndStreamPushTest {

  private static final String TOKEN_HEX =
      "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

  @Test
  void registersUpdatesValidatesAndDeletesDevicesOverHttp() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var devices = new DeviceStore(fixture.db(), fixture.stores().clock());

      // Unauthenticated -> 401.
      assertEquals(
          401,
          fixture
              .send(
                  "PUT",
                  "/v1/me/devices/iphone-1",
                  null,
                  Map.of(
                      "platform",
                      "ios",
                      "token",
                      TOKEN_HEX,
                      "environment",
                      "production",
                      "app",
                      "sh.standardapplied.sail"))
              .statusCode());

      // Valid PUT -> 200 with metadata (no raw token echoed).
      var putRes =
          fixture.send(
              "PUT",
              "/v1/me/devices/iphone-1",
              ada.token(),
              Map.of(
                  "platform",
                  "ios",
                  "token",
                  TOKEN_HEX,
                  "environment",
                  "development",
                  "app",
                  "sh.standardapplied.sail"));
      assertEquals(200, putRes.statusCode());
      var body = YamlUtil.parseMap(putRes.body());
      var device = (Map<?, ?>) body.get("device");
      assertEquals("iphone-1", device.get("device_id"));
      assertEquals("ios", device.get("platform"));
      assertEquals("development", device.get("environment"));
      assertEquals("sh.standardapplied.sail", device.get("app"));
      assertNull(device.get("token"));
      assertEquals(1, devices.listForPerson(ada.id()).size());

      // Invalid body / non-string field -> 422 (DeviceStore rejects missing/invalid platform).
      assertEquals(
          422,
          fixture
              .send(
                  "PUT",
                  "/v1/me/devices/iphone-1",
                  ada.token(),
                  Map.of(
                      "platform",
                      123,
                      "token",
                      TOKEN_HEX,
                      "environment",
                      "production",
                      "app",
                      "sh.standardapplied.sail"))
              .statusCode());

      // Method not allowed & unknown sub-path.
      assertEquals(
          405, fixture.send("GET", "/v1/me/devices/iphone-1", ada.token(), null).statusCode());
      assertEquals(
          404,
          fixture.send("PUT", "/v1/me/devices/iphone-1/extra", ada.token(), Map.of()).statusCode());

      // DELETE -> 204 (and idempotent on repeat).
      assertEquals(
          204, fixture.send("DELETE", "/v1/me/devices/iphone-1", ada.token(), null).statusCode());
      assertEquals(
          204, fixture.send("DELETE", "/v1/me/devices/iphone-1", ada.token(), null).statusCode());
      assertTrue(devices.listForPerson(ada.id()).isEmpty());
    }
  }

  @Test
  void enforcesConfiguredApnsTopicWhenMountedWithAllowedApp() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var messaging =
          SailApiServer.Messaging.of(fixture.stores()).withApnsTopic("sh.standardapplied.sail");
      assertEquals("sh.standardapplied.sail", messaging.apnsTopic());
      try (var server =
              new SailApiServer(
                  "127.0.0.1",
                  0,
                  new TestOperations() {},
                  TestAuth.sessions(fixture.db()),
                  null,
                  null,
                  new RateLimitGate(),
                  SailApiServer.PrivateNetwork.NONE,
                  Optional.of(messaging));
          var client = java.net.http.HttpClient.newHttpClient()) {
        server.start();
        var base = "http://127.0.0.1:" + server.port();

        // Mismatched app bundle ID -> 422.
        var badReq =
            java.net.http.HttpRequest.newBuilder(
                    java.net.URI.create(base + "/v1/me/devices/iphone-1"))
                .header("Authorization", "Bearer " + ada.token())
                .header("Content-Type", "application/json")
                .PUT(
                    java.net.http.HttpRequest.BodyPublishers.ofString(
                        YamlUtil.dumpJson(
                            Map.of(
                                "platform",
                                "ios",
                                "token",
                                TOKEN_HEX,
                                "environment",
                                "production",
                                "app",
                                "com.evil.other"))))
                .build();
        assertEquals(
            422,
            client.send(badReq, java.net.http.HttpResponse.BodyHandlers.ofString()).statusCode());

        // Matching app bundle ID -> 200.
        var okReq =
            java.net.http.HttpRequest.newBuilder(
                    java.net.URI.create(base + "/v1/me/devices/iphone-1"))
                .header("Authorization", "Bearer " + ada.token())
                .header("Content-Type", "application/json")
                .PUT(
                    java.net.http.HttpRequest.BodyPublishers.ofString(
                        YamlUtil.dumpJson(
                            Map.of(
                                "platform",
                                "ios",
                                "token",
                                TOKEN_HEX,
                                "environment",
                                "production",
                                "app",
                                "sh.standardapplied.sail"))))
                .build();
        assertEquals(
            200,
            client.send(okReq, java.net.http.HttpResponse.BodyHandlers.ofString()).statusCode());
      }
    }
  }

  @Test
  void streamHubTracksActiveViewerAndRelaysExternalTerminalEventsForPushSubscribers()
      throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var hub = fixture.stores().hub();
      var log = fixture.stores().streamLog();
      var threadId = "00000000-0000-7000-8000-000000000099";

      assertFalse(hub.isPersonViewingThread(ada.id(), threadId));

      var opened = hub.open(log, ada.id(), "cred-1", Optional.empty(), true);
      try {
        assertFalse(hub.isPersonViewingThread(ada.id(), threadId));
        assertTrue(hub.setFocus(opened.connection().streamId(), ada.id(), Set.of(threadId)));
        assertTrue(hub.isPersonViewingThread(ada.id(), threadId));
        assertFalse(hub.isPersonViewingThread(ada.id(), "00000000-0000-7000-8000-000000000098"));
      } finally {
        hub.unregister(opened.connection());
      }
      assertFalse(hub.isPersonViewingThread(ada.id(), threadId));

      // With zero live SSE connections, external terminal events still relay when push subscribers
      // exist.
      var observed = new CopyOnWriteArrayList<StreamLog.Event>();
      hub.setOnAppended((event, audience) -> observed.add(event));
      hub.setHasExternalPushSubscribers(() -> true);
      hub.externalRelay.resetTo(log.position());

      // Simulate another OS process (sail-pty-host) committing terminal.sessions.changed directly
      // to DB.
      new TerminalSessionTitleStore(
              fixture.db(),
              new StreamLog(fixture.db(), StreamLog.Listener.NONE),
              fixture.stores().clock())
          .notifySessionsChanged(ada.id(), threadId);

      assertEquals(1, hub.relayExternalTerminalSessions(log, 16));
      assertEquals(1, observed.size());
      assertEquals(StreamLog.EventType.TERMINAL_SESSIONS_CHANGED, observed.getFirst().type());

      // When no push subscribers and no SSE connections exist, relay skips DB cleanly.
      hub.setHasExternalPushSubscribers(() -> false);
      assertEquals(0, hub.relayExternalTerminalSessions(log, 16));

      // Historical events committed while idle MUST NOT be replayed when the first device
      // registers (false -> true transition resets the relay watermark).
      new TerminalSessionTitleStore(
              fixture.db(),
              new StreamLog(fixture.db(), StreamLog.Listener.NONE),
              fixture.stores().clock())
          .notifySessionsChanged(ada.id(), threadId);
      hub.setHasExternalPushSubscribers(() -> true);
      assertEquals(0, hub.relayExternalTerminalSessions(log, 16));
      assertEquals(1, observed.size());

      // Subsequent events after activation DO relay normally.
      new TerminalSessionTitleStore(
              fixture.db(),
              new StreamLog(fixture.db(), StreamLog.Listener.NONE),
              fixture.stores().clock())
          .notifySessionsChanged(ada.id(), threadId);
      assertEquals(1, hub.relayExternalTerminalSessions(log, 16));
      assertEquals(2, observed.size());
      assertTrue(fixture.stores().terminalSessionTitles(threadId).isEmpty());
    }
  }

  @Test
  void deviceRegisteredOverHttpIsBoundToCredentialAndDroppedOnRevoke() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var session = fixture.sessions().create(ada.id(), java.time.Duration.ofHours(1));
      var devices = new DeviceStore(fixture.db(), fixture.stores().clock());

      var put =
          fixture.send(
              "PUT",
              "/v1/me/devices/iphone-sess",
              session.token(),
              Map.of(
                  "platform",
                  "ios",
                  "token",
                  TOKEN_HEX,
                  "environment",
                  "production",
                  "app",
                  "sh.standardapplied.sail"));
      assertEquals(200, put.statusCode());
      assertEquals(1, devices.listForPerson(ada.id()).size());

      // Revoking the session that registered the device immediately drops the device row.
      assertTrue(fixture.sessions().revoke(session.token()));
      assertTrue(devices.listForPerson(ada.id()).isEmpty());
      assertFalse(devices.hasAnyDevices());
    }
  }

  @Test
  void meEndpointExposesUnifiedBadgeCountAndOmitsWhenZero() throws Exception {
    var attentionCount = new java.util.concurrent.atomic.AtomicLong(0L);
    var network =
        new SailApiServer.PrivateNetwork(
            Optional.empty(), Optional.empty(), Optional.empty(), personId -> attentionCount.get());
    // Cover 2-arg and 3-arg PrivateNetwork compatibility constructors.
    assertEquals(
        0L,
        new SailApiServer.PrivateNetwork(Optional.empty(), Optional.empty())
            .terminalAttentionCount()
            .applyAsLong("any"));
    assertEquals(
        0L,
        new SailApiServer.PrivateNetwork(Optional.empty(), Optional.empty(), Optional.empty())
            .terminalAttentionCount()
            .applyAsLong("any"));

    try (var fixture =
        MessagingServerFixture.start(
            java.time.InstantSource.system(),
            network,
            stores -> Environments.withoutEngine(stores))) {
      var ada = fixture.addPerson("ada", "Ada", "member");

      // 0 inbox + 0 terminal attention -> badge_count omitted (keeps wire/me.json compatible).
      var meZero = YamlUtil.parseMap(fixture.send("GET", "/v1/me", ada.token(), null).body());
      assertFalse(meZero.containsKey("badge_count"));
      assertEquals(0, ((Number) meZero.get("inbox_needs_you")).intValue());

      // 0 inbox + 2 terminal attention -> badge_count == 2 while inbox_needs_you stays 0.
      attentionCount.set(2L);
      var meTerm = YamlUtil.parseMap(fixture.send("GET", "/v1/me", ada.token(), null).body());
      assertEquals(0, ((Number) meTerm.get("inbox_needs_you")).intValue());
      assertEquals(2, ((Number) meTerm.get("badge_count")).intValue());
    }
  }
}
