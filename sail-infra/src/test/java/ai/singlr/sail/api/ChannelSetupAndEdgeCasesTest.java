/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.connector.OAuthAppStore;
import ai.singlr.sail.connector.OAuthTokenClient;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Verifies AE4 (atomic {@code Seq} headers on {@code /v1/channels/{c}/skills*}), AE5 (dedicated 422
 * mapping strictly for 4xx OAuth provider refusals without swallowing 5xx/internal errors), AE7
 * ({@code GET /v1/channels/{c}/setup} single-snapshot read, membership/viewer/archived gates, and
 * personal-resource isolation), and AE10 (trashed-file revision restore conflict precedence vs
 * trash-restore stale {@code expected_revision}).
 */
final class ChannelSetupAndEdgeCasesTest {

  @TempDir Path tempDir;

  @Test
  @SuppressWarnings("unchecked")
  void channelSetupEnforcesMembershipViewerArchivedAndPersonalIsolationWithAtomicSeq()
      throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-28T09:00:00Z"), Duration.ofSeconds(10));
    var secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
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
      var ada = fixture.addPerson("ada", "Ada", "admin");
      var bob = fixture.addPerson("bob", "Bob", "member");
      var viewer = fixture.addPerson("vic", "Vic", "viewer");

      var ops =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-setup-ops", "name", "ops"))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/channels/" + ops + "/members",
                  ada.token(),
                  Map.of("id", viewer.id()))
              .statusCode());

      // Non-member receives 404; unsupported method receives 405; unknown query receives 422.
      assertEquals(
          404,
          fixture.send("GET", "/v1/channels/" + ops + "/setup", bob.token(), null).statusCode());
      assertEquals(
          405,
          fixture
              .send("POST", "/v1/channels/" + ops + "/setup", ada.token(), Map.of())
              .statusCode());
      assertEquals(
          422,
          fixture
              .send("GET", "/v1/channels/" + ops + "/setup?bogus=1", ada.token(), null)
              .statusCode());

      // Read-only viewer who is a channel member receives 200 with Seq.
      var viewerResp = fixture.send("GET", "/v1/channels/" + ops + "/setup", viewer.token(), null);
      assertEquals(200, viewerResp.statusCode(), viewerResp.body());
      assertTrue(viewerResp.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
      var emptyBody = YamlUtil.parseMap(viewerResp.body());
      assertEquals(ops, emptyBody.get("channel_id"));
      assertNull(emptyBody.get("template"));
      assertNotNull(emptyBody.get("environment"));
      assertTrue(((List<?>) emptyBody.get("agents")).isEmpty());
      assertTrue(((List<?>) emptyBody.get("skills")).isEmpty());
      assertTrue(((List<?>) emptyBody.get("auto_attached_skills")).isEmpty());
      assertTrue(((List<?>) emptyBody.get("connectors")).isEmpty());

      // Populate template, agent, auto-attach skill, attached skill, channel connector, AND
      // personal skill + personal connector (which MUST NOT leak into channel setup!).
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/templates",
                  ada.token(),
                  Map.of("slug", "ops-tmpl", "name", "Ops Template"))
              .statusCode());
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/channels/" + ops + "/template",
                  ada.token(),
                  Map.of("template", "ops-tmpl"))
              .statusCode());
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/routines",
                  ada.token(),
                  Map.of(
                      "slug",
                      "ops-bot",
                      "name",
                      "Ops Bot",
                      "trigger_kind",
                      "manual",
                      "channel_id",
                      ops,
                      "agent",
                      "claude-code",
                      "prompt",
                      "Watch ops."))
              .statusCode());
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/skills",
                  ada.token(),
                  Map.of(
                      "slug",
                      "auto-skill",
                      "name",
                      "Auto Skill",
                      "content_md",
                      "# Auto",
                      "auto_attach",
                      true))
              .statusCode());
      var manualSkillId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/skills",
                          ada.token(),
                          Map.of(
                              "slug",
                              "manual-skill",
                              "name",
                              "Manual Skill",
                              "content_md",
                              "# Manual",
                              "auto_attach",
                              false))
                      .body())
              .get("id")
              .toString();
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/me/skills",
                  ada.token(),
                  Map.of("slug", "private-skill", "name", "Private", "content_md", "# Private"))
              .statusCode());

      // AE4: verify atomic Seq header present on attach, list, and detach.
      var attachResp =
          fixture.send(
              "PUT", "/v1/channels/" + ops + "/skills/" + manualSkillId, ada.token(), null);
      assertEquals(200, attachResp.statusCode());
      assertTrue(attachResp.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
      var listSkillsResp =
          fixture.send("GET", "/v1/channels/" + ops + "/skills", ada.token(), null);
      assertEquals(200, listSkillsResp.statusCode());
      assertTrue(listSkillsResp.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());

      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/connectors",
                  ada.token(),
                  Map.of(
                      "slug",
                      "ops-api",
                      "name",
                      "Ops API",
                      "scope",
                      "channel",
                      "channel_id",
                      ops,
                      "provider",
                      "http_api",
                      "config",
                      Map.of("allowed_hosts", List.of("api.ops.example")),
                      "credentials",
                      Map.of("token", "secret_ops_token")))
              .statusCode());
      assertEquals(
          201,
          fixture
              .send(
                  "POST",
                  "/v1/me/connectors",
                  ada.token(),
                  Map.of(
                      "slug",
                      "private-api",
                      "name",
                      "Private API",
                      "provider",
                      "http_api",
                      "config",
                      Map.of("allowed_hosts", List.of("private.example")),
                      "credentials",
                      Map.of("token", "secret_private_token")))
              .statusCode());

      var fullResp = fixture.send("GET", "/v1/channels/" + ops + "/setup", ada.token(), null);
      assertEquals(200, fullResp.statusCode(), fullResp.body());
      assertTrue(fullResp.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());
      var fullBody = YamlUtil.parseMap(fullResp.body());
      assertEquals("ops-tmpl", fullBody.get("template"));
      assertEquals(1, ((List<?>) fullBody.get("agents")).size());
      assertEquals(1, ((List<?>) fullBody.get("skills")).size());
      assertEquals(1, ((List<?>) fullBody.get("auto_attached_skills")).size());
      assertEquals(1, ((List<?>) fullBody.get("connectors")).size());

      var detachResp =
          fixture.send(
              "DELETE", "/v1/channels/" + ops + "/skills/" + manualSkillId, ada.token(), null);
      assertEquals(204, detachResp.statusCode());
      assertTrue(detachResp.headers().firstValue(MessagingViews.SEQ_HEADER).isPresent());

      // Archived channel MUST return 404 on GET /v1/channels/{c}/setup.
      assertEquals(
          204,
          fixture
              .send("POST", "/v1/channels/" + ops + ":archive", ada.token(), Map.of())
              .statusCode());
      assertEquals(
          404,
          fixture.send("GET", "/v1/channels/" + ops + "/setup", ada.token(), null).statusCode());
    }
  }

  @Test
  void oauthNativeCompleteMaps4xxProviderRefusalTo422AndKeeps5xxInternal() throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-28T09:00:00Z"), Duration.ofSeconds(10));
    var secrets = IntegrationSecrets.at(tempDir.resolve("oauth-secrets.key"));
    var providerStatus = new AtomicInteger(400);
    try (var fixture =
        ConnectorsApiAndOAuthTest.startConnectorFixture(
            clock,
            stores ->
                new SailApiServer.Connectors(
                    new OAuthAppStore(stores.db(), secrets, stores.clock()),
                    new ConnectorStore(stores.db(), secrets, stores.clock()),
                    new OAuthTokenClient(
                        (method, uri, headers, body) ->
                            new OAuthTokenClient.HttpTransport.Response(
                                providerStatus.get(),
                                "{\"error\":\"invalid_grant\",\"error_description\":\"secret-detail\"}"),
                        stores.clock()),
                    new PendingOAuthStore(stores.clock()),
                    "https://sail.example.com"))) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/connectors/oauth-apps/google_workspace",
                  ada.token(),
                  Map.of(
                      "client_id",
                      "cid",
                      "client_secret",
                      "csec",
                      "redirect_base_url",
                      "https://sail.example.com"))
              .statusCode());

      // 4xx provider refusal -> clean 422 invalid_request with sanitized error code (no raw desc).
      var state400 =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/connectors/oauth:start",
                          ada.token(),
                          Map.of("provider", "google_workspace", "native_callback", true))
                      .body())
              .get("state")
              .toString();
      var refused =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:complete",
              ada.token(),
              Map.of("state", state400, "code", "bad-code"));
      assertEquals(422, refused.statusCode(), refused.body());
      assertTrue(refused.body().contains("invalid_grant"), refused.body());
      assertTrue(!refused.body().contains("secret-detail"), refused.body());

      // 5xx provider outage -> NOT mapped to 422 (stays 500 internal).
      providerStatus.set(503);
      var state503 =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/connectors/oauth:start",
                          ada.token(),
                          Map.of("provider", "google_workspace", "native_callback", true))
                      .body())
              .get("state")
              .toString();
      var outage =
          fixture.send(
              "POST",
              "/v1/connectors/oauth:complete",
              ada.token(),
              Map.of("state", state503, "code", "code-503"));
      assertEquals(500, outage.statusCode(), outage.body());
    }
  }

  @Test
  void trashedKnowledgeFileRevisionRestoreRefusesWithTrashConflictWhileTrashRestoreHonorsCas()
      throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-28T09:00:00Z"), Duration.ofSeconds(10));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPerson("ada", "Ada", "admin");
      @SuppressWarnings("unchecked")
      var id =
          ((Map<String, Object>)
                  YamlUtil.parseMap(
                          fixture
                              .send(
                                  "PUT",
                                  "/v1/knowledge/file",
                                  ada.token(),
                                  Map.of(
                                      "scope",
                                      "company",
                                      "path",
                                      "doc.md",
                                      "expected_revision",
                                      0,
                                      "content",
                                      "v1\n"))
                              .body())
                      .get("file"))
              .get("id")
              .toString();
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/knowledge/file",
                  ada.token(),
                  Map.of(
                      "scope",
                      "company",
                      "path",
                      "doc.md",
                      "expected_revision",
                      1,
                      "content",
                      "v2\n"))
              .statusCode());
      assertEquals(
          200, fixture.send("DELETE", "/v1/knowledge/" + id, ada.token(), null).statusCode());

      // Stale expected_revision (1 vs 2) with targetRevision != null on trashed file -> trash 409.
      var revResp =
          fixture.send(
              "POST",
              "/v1/knowledge/" + id + ":restore",
              ada.token(),
              Map.of("revision", 1, "expected_revision", 1));
      assertEquals(409, revResp.statusCode(), revResp.body());
      assertTrue(revResp.body().contains("Restore the deleted file from trash"), revResp.body());

      // Stale expected_revision (1 vs 2) with targetRevision == null (restore from trash) -> CAS
      // 409.
      var trashCasResp =
          fixture.send(
              "POST",
              "/v1/knowledge/" + id + ":restore",
              ada.token(),
              Map.of("expected_revision", 1));
      assertEquals(409, trashCasResp.statusCode(), trashCasResp.body());
      var trashCasBody = YamlUtil.parseMap(trashCasResp.body());
      assertEquals(2, ((Number) trashCasBody.get("current_revision")).intValue());
    }
  }
}
