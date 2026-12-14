/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class RunnerRouterTest {

  @TempDir Path tempDir;
  private Sqlite db;
  private SailApiServer server;
  private HttpClient http;
  private List<String> disconnected;
  private String adaToken;
  private String bobToken;
  private String adminToken;
  private String viewerToken;
  private String adaId;

  @BeforeEach
  void setUp() throws Exception {
    db = Sqlite.open(tempDir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    var fdes = new FdeStore(db);
    var tokens = new TokenStore(db);
    adaId = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    var bobId = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    var adminId = fdes.add("admin", "Admin", "admin@example.com", "admin").id();
    var viewerId = fdes.add("viewer", "Viewer", "viewer@example.com", "viewer").id();
    adaToken = tokens.create("ada-tok", "member", adaId, null).token();
    bobToken = tokens.create("bob-tok", "member", bobId, null).token();
    adminToken = tokens.create("admin-tok", "admin", adminId, null).token();
    viewerToken = tokens.create("viewer-tok", "viewer", viewerId, null).token();

    disconnected = new ArrayList<>();
    var stores = MessagingRouter.Stores.open(db);
    var tunnel =
        new RunnerRouter.Tunnel() {
          @Override
          public void disconnect(String runnerId) {
            disconnected.add(runnerId);
          }

          @Override
          public Optional<String> connectUrl() {
            return Optional.of("wss://runners.example.test/v1/runner/connect");
          }
        };
    var messaging =
        SailApiServer.Messaging.of(
            stores, MessagingRouter.Turns.none(stores), Environments.withoutEngine(stores), tunnel);
    server =
        new SailApiServer(
            "127.0.0.1",
            0,
            new TestOperations(),
            TestAuth.tokens(db),
            null,
            null,
            new RateLimitGate(),
            SailApiServer.PrivateNetwork.NONE,
            Optional.of(messaging));
    server.start();
    http = HttpClient.newHttpClient();
  }

  @AfterEach
  void tearDown() {
    http.close();
    server.close();
    db.close();
  }

  @Test
  void enrollListAndRevokeEnforceStrictPersonalMacOwnerOnlyAndCloudIncusAdminOnly()
      throws Exception {
    var adaEnroll =
        request(
            "POST",
            "/v1/runners/enroll",
            adaToken,
            Map.of("name", "Ada Mac", "kind", "personal_mac", "max_computers", 4));
    assertEquals(201, adaEnroll.statusCode());
    assertTrue(adaEnroll.headers().firstValue("Seq").isPresent());
    var adaBody = YamlUtil.parseMap(adaEnroll.body());
    assertEquals("wss://runners.example.test/v1/runner/connect", adaBody.get("connect_url"));
    assertTrue(adaBody.get("runner_token").toString().startsWith("sail_run_"));
    @SuppressWarnings("unchecked")
    var adaRunner = (Map<String, Object>) adaBody.get("runner");
    var adaRunnerId = adaRunner.get("id").toString();
    assertEquals(adaId, adaRunner.get("owner_id"));

    var memberCloudAttempt =
        request(
            "POST",
            "/v1/runners/enroll",
            adaToken,
            Map.of("name", "illegal-cloud", "kind", "cloud_incus"));
    assertEquals(403, memberCloudAttempt.statusCode());

    var viewerAttempt =
        request(
            "POST",
            "/v1/runners/enroll",
            viewerToken,
            Map.of("name", "viewer-mac", "kind", "personal_mac"));
    assertEquals(403, viewerAttempt.statusCode());

    var adminCloud =
        request(
            "POST",
            "/v1/runners/enroll",
            adminToken,
            Map.of("name", "hetzner-1", "kind", "cloud_incus", "max_computers", 32));
    assertEquals(201, adminCloud.statusCode());
    @SuppressWarnings("unchecked")
    var cloudRunner = (Map<String, Object>) YamlUtil.parseMap(adminCloud.body()).get("runner");
    var cloudId = cloudRunner.get("id").toString();
    assertEquals(32, cloudRunner.get("max_computers"));

    assertEquals(List.of(adaRunnerId, cloudId), listIds(adaToken));
    assertEquals(List.of(cloudId), listIds(bobToken));
    assertEquals(
        List.of(cloudId),
        listIds(adminToken),
        "admin listing omits other users' personal_mac runners");
    assertEquals(List.of(cloudId), listIds(viewerToken));

    assertEquals(404, request("DELETE", "/v1/runners/" + adaRunnerId, bobToken, null).statusCode());
    assertEquals(
        404,
        request("DELETE", "/v1/runners/" + adaRunnerId, adminToken, null).statusCode(),
        "admin gets 404 deleting another person's personal_mac runner");
    assertEquals(403, request("DELETE", "/v1/runners/" + cloudId, adaToken, null).statusCode());

    var ownerDelete = request("DELETE", "/v1/runners/" + adaRunnerId, adaToken, null);
    assertEquals(204, ownerDelete.statusCode());
    assertTrue(ownerDelete.headers().firstValue("Seq").isPresent());
    assertEquals(List.of(adaRunnerId), disconnected);

    assertEquals(404, request("DELETE", "/v1/runners/" + adaRunnerId, adaToken, null).statusCode());

    var adminDelete = request("DELETE", "/v1/runners/" + cloudId, adminToken, null);
    assertEquals(204, adminDelete.statusCode());
    assertEquals(List.of(adaRunnerId, cloudId), disconnected);
  }

  @Test
  void validationRoutingAndDefaultConnectUrlWorkEndToEnd() throws Exception {
    assertEquals(404, request("GET", "/v1/runners/unknown/extra", adaToken, null).statusCode());
    assertEquals(405, request("PUT", "/v1/runners", adaToken, Map.of()).statusCode());
    assertEquals(
        422,
        request("POST", "/v1/runners/enroll", adaToken, Map.of("kind", "personal_mac"))
            .statusCode());
    assertEquals(
        422,
        request("POST", "/v1/runners/enroll", adaToken, Map.of("name", " ", "kind", "personal_mac"))
            .statusCode());
    assertEquals(
        422,
        request("POST", "/v1/runners/enroll", adaToken, Map.of("name", "bad", "kind", "bogus"))
            .statusCode());
    assertEquals(
        422,
        request(
                "POST",
                "/v1/runners/enroll",
                adaToken,
                Map.of("name", "bad", "kind", "personal_mac", "max_computers", "not-an-int"))
            .statusCode());
    assertEquals(
        422,
        request(
                "POST",
                "/v1/runners/enroll",
                adaToken,
                Map.of("name", "bad", "kind", "personal_mac", "max_computers", 1.5))
            .statusCode());
    assertEquals(
        422,
        request(
                "POST",
                "/v1/runners/enroll",
                adaToken,
                Map.of("name", "bad", "kind", "personal_mac", "max_computers", 4294967300L))
            .statusCode(),
        "integer overflow in max_computers must be rejected");
    assertEquals(422, request("GET", "/v1/runners?extra=1", adaToken, null).statusCode());

    var stores = MessagingRouter.Stores.open(db);
    try (var disabledTunnelServer =
        new SailApiServer(
            "127.0.0.1",
            0,
            new TestOperations(),
            TestAuth.tokens(db),
            null,
            null,
            new RateLimitGate(),
            SailApiServer.PrivateNetwork.NONE,
            Optional.of(SailApiServer.Messaging.of(stores)))) {
      disabledTunnelServer.start();
      var req =
          HttpRequest.newBuilder(
                  URI.create(
                      "http://127.0.0.1:" + disabledTunnelServer.port() + "/v1/runners/enroll"))
              .header("Authorization", "Bearer " + adaToken)
              .header("Content-Type", "application/json")
              .POST(
                  HttpRequest.BodyPublishers.ofString(
                      YamlUtil.dumpJson(Map.of("name", "No Tunnel Mac", "kind", "personal_mac"))))
              .build();
      var res = http.send(req, HttpResponse.BodyHandlers.ofString());
      assertEquals(201, res.statusCode());
      var body = YamlUtil.parseMap(res.body());
      assertFalse(
          body.containsKey("connect_url"),
          "connect_url must be omitted when runner tunnel is disabled");
      @SuppressWarnings("unchecked")
      var runnerId = ((Map<String, Object>) body.get("runner")).get("id").toString();
      var del =
          HttpRequest.newBuilder(
                  URI.create(
                      "http://127.0.0.1:"
                          + disabledTunnelServer.port()
                          + "/v1/runners/"
                          + runnerId))
              .header("Authorization", "Bearer " + adaToken)
              .DELETE()
              .build();
      assertEquals(204, http.send(del, HttpResponse.BodyHandlers.ofString()).statusCode());
    }
  }

  @SuppressWarnings("unchecked")
  private List<String> listIds(String token) throws Exception {
    var response = request("GET", "/v1/runners", token, null);
    assertEquals(200, response.statusCode());
    assertTrue(response.headers().firstValue("Seq").isPresent());
    var body = YamlUtil.parseMap(response.body());
    var items = (List<Map<String, Object>>) body.get("runners");
    return items.stream().map(item -> item.get("id").toString()).toList();
  }

  private HttpResponse<String> request(
      String method, String path, String token, Map<String, Object> body) throws Exception {
    var builder =
        HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + server.port() + path))
            .header("Authorization", "Bearer " + token);
    if (body != null) {
      builder.header("Content-Type", "application/json");
      builder.method(method, HttpRequest.BodyPublishers.ofString(YamlUtil.dumpJson(body)));
    } else {
      builder.method(method, HttpRequest.BodyPublishers.noBody());
    }
    return http.send(builder.build(), HttpResponse.BodyHandlers.ofString());
  }
}
