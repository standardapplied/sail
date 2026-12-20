/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.connector.OAuthAppStore;
import ai.singlr.sail.connector.OAuthTokenClient;
import ai.singlr.sail.store.DatabaseCatalog;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;

/**
 * Deterministic wire-next golden recordings for C1: box OAuth app config ({@code
 * /v1/connectors/oauth-apps*}), org/channel/personal connectors ({@code /v1/connectors*}, {@code
 * /v1/channels/{c}/connectors}, {@code /v1/me/connectors*}), and personal/org OAuth start shape.
 */
final class ConnectorWireGoldens {

  private static final Instant AT = Instant.parse("2026-11-11T09:00:00.656Z");

  private ConnectorWireGoldens() {}

  static void record(Path dir, WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    Files.createDirectories(dir);
    var clock = new ManualClock(AT, Duration.ofMinutes(1));
    var secrets = IntegrationSecrets.at(dir.resolve("secrets.key"));
    try (var fixture =
        ConnectorsApiAndOAuthTest.startConnectorFixture(
            clock,
            stores ->
                new SailApiServer.Connectors(
                    new OAuthAppStore(stores.db(), secrets, stores.clock()),
                    new ConnectorStore(stores.db(), secrets, stores.clock()),
                    new OAuthTokenClient(stores.clock()),
                    new PendingOAuthStore(stores.clock()),
                    "https://sail.example.com"))) {
      fixture.skipDefaultRoutineSeed();
      recorder.pinId(new DatabaseCatalog(fixture.db()).id(), "00000000000000000000000000000001");
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");
      var ops =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-c1-ops", "name", "ops"))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          201,
          fixture
              .send("POST", "/v1/channels/" + ops + "/members", ada.token(), Map.of("id", bob.id()))
              .statusCode());
      // Pin channel UUID before recording any request/response containing it so canonical IDs are
      // independent of Map.of iteration order across JVM runs.
      recorder.canonicalId(ops);

      recorder.record(
          fixture::send,
          "connector-oauth-app-put",
          "PUT",
          "/v1/connectors/oauth-apps/google_workspace",
          ada.token(),
          Map.of(
              "client_id",
              "sail-google-client-id",
              "client_secret",
              "super-secret-never-echoed",
              "redirect_base_url",
              "https://sail.example.com"));
      recorder.record(
          fixture::send,
          "connector-oauth-apps",
          "GET",
          "/v1/connectors/oauth-apps",
          ada.token(),
          null);

      var orgConn =
          recorder.record(
              fixture::send,
              "connector-company-created",
              "POST",
              "/v1/connectors",
              ada.token(),
              Map.of(
                  "slug",
                  "stripe",
                  "name",
                  "Company Stripe",
                  "provider",
                  "http_api",
                  "config",
                  Map.of(
                      "allowed_hosts",
                      List.of("api.stripe.com"),
                      "auth_header",
                      "Authorization",
                      "auth_scheme",
                      "Bearer"),
                  "credentials",
                  Map.of("token", "sk_live_example_secret"),
                  "tool_policies",
                  Map.of("request:write", "ask_inbox")));
      var chConn =
          recorder.record(
              fixture::send,
              "connector-channel-created",
              "POST",
              "/v1/connectors",
              ada.token(),
              Map.of(
                  "slug",
                  "linear",
                  "name",
                  "Ops Linear",
                  "scope",
                  "channel",
                  "channel_id",
                  ops,
                  "provider",
                  "http_api",
                  "config",
                  Map.of("allowed_hosts", List.of("api.linear.app")),
                  "credentials",
                  Map.of("token", "lin_api_example_secret")));
      var meConn =
          recorder.record(
              fixture::send,
              "connector-personal-created",
              "POST",
              "/v1/me/connectors",
              bob.token(),
              Map.of(
                  "slug",
                  "github",
                  "name",
                  "Bob GitHub",
                  "provider",
                  "http_api",
                  "config",
                  Map.of("allowed_hosts", List.of("api.github.com")),
                  "credentials",
                  Map.of("token", "ghp_example_secret")));

      recorder.canonicalId(orgConn.get("id").toString());
      recorder.canonicalId(chConn.get("id").toString());
      recorder.canonicalId(meConn.get("id").toString());

      recorder.record(fixture::send, "connectors-list", "GET", "/v1/connectors", bob.token(), null);
      recorder.record(
          fixture::send,
          "channel-connectors",
          "GET",
          "/v1/channels/" + ops + "/connectors",
          bob.token(),
          null);
      recorder.record(
          fixture::send, "me-connectors", "GET", "/v1/me/connectors", bob.token(), null);
    }
  }
}
