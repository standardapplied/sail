/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.WebauthnCredentialStore;
import ai.singlr.sail.webauthn.RegisteredCredential;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;

/** End-to-end API and stream tests for backend gaps I9, I10, I11, and I12. */
class TasksCompanyFoundationsTest {

  private static final Duration WAIT = Duration.ofSeconds(10);

  @Test
  void i9CrossChannelTasksAndTaskChangedCarryResolvedPeopleWhileBoardStaysUnchanged()
      throws Exception {
    var clock = new ManualClock(Instant.parse("2026-12-15T12:00:00Z"), Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPerson("ada", "Ada Lovelace", "member");
      var bob = fixture.addPerson("bob", "Bob Builder", "member");
      var carol = fixture.addPerson("carol", "   ", "member");

      var emptyTasks =
          YamlUtil.parseMap(fixture.send("GET", "/v1/tasks", ada.token(), null).body());
      assertEquals(List.of(), emptyTasks.get("cards"));
      assertEquals(List.of(), emptyTasks.get("people"));

      var ch1 = createChannel(fixture, ada, "c1", "alpha");
      var ch2 = createChannel(fixture, ada, "c2", "beta");
      fixture.send("POST", "/v1/channels/" + ch1 + "/members", ada.token(), Map.of("id", bob.id()));
      fixture.send(
          "POST", "/v1/channels/" + ch2 + "/members", ada.token(), Map.of("id", carol.id()));

      var t1 = createThread(fixture, ada, ch1, "t1", "Task 1");
      var t2 = createThread(fixture, carol, ch2, "t2", "Task 2");

      try (var stream = fixture.openStream("/v1/stream", ada.token())) {
        stream.live(WAIT);

        fixture.send("PUT", "/v1/threads/" + t1 + "/task", ada.token(), Map.of());
        var putFrame = stream.nextFrame(WAIT).json();
        assertEquals("task.changed", putFrame.get("type"));
        assertEquals(
            List.of(Map.of("id", ada.id(), "name", "Ada Lovelace")),
            asMap(putFrame.get("object")).get("people"));
        assertEquals("counts.changed", stream.nextFrame(WAIT).json().get("type"));

        fixture.send(
            "POST",
            "/v1/threads/" + t1 + "/task:claim",
            bob.token(),
            Map.of("client_id", "claim-1"));
        var claimFrame = stream.nextFrame(WAIT).json();
        assertEquals("task.changed", claimFrame.get("type"));
        var expectedAdaBob = sortedPeople(ada.id(), "Ada Lovelace", bob.id(), "Bob Builder");
        assertEquals(expectedAdaBob, asMap(claimFrame.get("object")).get("people"));

        fixture.send(
            "PUT", "/v1/threads/" + t2 + "/task", carol.token(), Map.of("needs", ada.id()));
        var needsFrame = stream.nextFrame(WAIT).json();
        assertEquals("task.changed", needsFrame.get("type"));
        assertEquals(
            sortedPeople(ada.id(), "Ada Lovelace", carol.id(), "carol"),
            asMap(needsFrame.get("object")).get("people"));
        assertEquals("inbox.added", stream.nextFrame(WAIT).json().get("type"));

        // Verify GET /v1/tasks resolves all three people across both channels.
        var tasksResponse = fixture.send("GET", "/v1/tasks", ada.token(), null);
        assertEquals(200, tasksResponse.statusCode());
        var tasksBody = YamlUtil.parseMap(tasksResponse.body());
        assertEquals(2, asList(tasksBody.get("cards")).size());
        var expectedAll =
            List.of(
                    Map.of("id", ada.id(), "name", "Ada Lovelace"),
                    Map.of("id", bob.id(), "name", "Bob Builder"),
                    Map.of("id", carol.id(), "name", "carol"))
                .stream()
                .sorted(java.util.Comparator.comparing(m -> m.get("id").toString()))
                .toList();
        assertEquals(expectedAll, tasksBody.get("people"));

        // Verify GET /v1/channels/{c}/board omits people (preserving wire/board.json).
        var boardBody =
            YamlUtil.parseMap(
                fixture.send("GET", "/v1/channels/" + ch1 + "/board", ada.token(), null).body());
        assertFalse(boardBody.containsKey("people"));

        // Consume the personal channel.changed emitted when t2 set needs = ada.
        assertEquals("channel.changed", stream.nextFrame(WAIT).json().get("type"));

        // Verify agent claim lapse emits task.changed with people.
        fixture.stores().tasks().claim(ada.id(), t2, "agent-claim", false, TaskStore.Claimer.AGENT);
        assertEquals("task.changed", stream.nextFrame(WAIT).json().get("type"));
        assertEquals("counts.changed", stream.nextFrame(WAIT).json().get("type"));
        // Clear needs so the agent claim can lapse.
        fixture.send(
            "PUT", "/v1/threads/" + t2 + "/task", carol.token(), Map.of("needs", "nobody"));
        assertEquals("task.changed", stream.nextFrame(WAIT).json().get("type"));
        assertEquals("inbox.removed", stream.nextFrame(WAIT).json().get("type"));
        assertEquals("channel.changed", stream.nextFrame(WAIT).json().get("type"));
        clock.advance(MessagingLimits.TASK_CLAIM_LAPSE);
        assertEquals(1, fixture.stores().tasks().lapse());
        assertEquals("message.added", stream.nextFrame(WAIT).json().get("type"));
        var lapseTask = stream.nextFrame(WAIT).json();
        assertEquals("task.changed", lapseTask.get("type"));
        assertEquals(
            List.of(Map.of("id", carol.id(), "name", "carol")),
            asMap(lapseTask.get("object")).get("people"));
        assertEquals("counts.changed", stream.nextFrame(WAIT).json().get("type"));

        // Disabled accountable and claimant people still resolve in GET /v1/tasks and task.changed.
        fixture.db().execute("UPDATE fdes SET status = 'disabled' WHERE id = ?", bob.id());
        fixture.db().execute("UPDATE fdes SET status = 'disabled' WHERE id = ?", carol.id());
        var tasksWithDisabled =
            YamlUtil.parseMap(fixture.send("GET", "/v1/tasks", ada.token(), null).body());
        assertEquals(expectedAll, tasksWithDisabled.get("people"));

        fixture.send("PUT", "/v1/threads/" + t1 + "/task", ada.token(), Map.of("needs", ada.id()));
        var changedWithDisabled = stream.nextFrame(WAIT).json();
        assertEquals("task.changed", changedWithDisabled.get("type"));
        assertEquals(expectedAdaBob, asMap(changedWithDisabled.get("object")).get("people"));
      }
    }
  }

  @Test
  void i10PeopleListsActiveRosterWithPasskeyCountsAndEmitsPersonChangedEvents() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var admin = fixture.addPerson("boss", "zoe", "admin");
      var ada = fixture.addPerson("ada", "Ada", "member");
      var adaLower = fixture.addPerson("ada2", "ada", "viewer");
      var removed = fixture.addPerson("temp", "Temp User", "member");

      // Register passkeys: 2 for admin, 1 for ada, 0 for adaLower.
      var creds = new WebauthnCredentialStore(fixture.db());
      creds.save(
          new RegisteredCredential(new byte[] {1}, new byte[] {1}, -7, 0, null, true, true),
          admin.id(),
          "k1");
      creds.save(
          new RegisteredCredential(new byte[] {2}, new byte[] {2}, -7, 0, null, true, true),
          admin.id(),
          "k2");
      creds.save(
          new RegisteredCredential(new byte[] {3}, new byte[] {3}, -7, 0, null, true, true),
          ada.id(),
          "k3");

      // Unknown query parameter rejected with 422.
      assertEquals(422, fixture.send("GET", "/v1/people?bogus=1", ada.token(), null).statusCode());

      try (var stream = fixture.openStream("/v1/stream", ada.token())) {
        stream.live(WAIT);

        // Join emits person.changed (active=true).
        var joined = fixture.addPerson("ben", "Ben", "member");
        var joinedEvent = stream.nextFrame(WAIT).json();
        assertEquals("person.changed", joinedEvent.get("type"));
        assertEquals("", joinedEvent.get("channel_id"));
        assertEquals(
            Map.of(
                "person",
                Map.of(
                    "id", joined.id(),
                    "name", "Ben",
                    "handle", "ben",
                    "role", "member",
                    "active", true)),
            joinedEvent.get("object"));

        // Email-only update emits nothing; name/role change emits person.changed.
        var posBeforeEmail = fixture.stores().streamLog().position();
        fixture.fdes().update("ben", null, "ben2@example.com", null);
        assertEquals(posBeforeEmail, fixture.stores().streamLog().position());

        fixture.fdes().update("ben", "Benjamin", null, "admin");
        var updatedEvent = stream.nextFrame(WAIT).json();
        assertEquals("person.changed", updatedEvent.get("type"));
        assertEquals(
            Map.of(
                "person",
                Map.of(
                    "id", joined.id(),
                    "name", "Benjamin",
                    "handle", "ben",
                    "role", "admin",
                    "active", true)),
            updatedEvent.get("object"));

        // Removal emits person.changed (active=false).
        fixture.fdes().remove(removed.id());
        var removedEvent = stream.nextFrame(WAIT).json();
        assertEquals("person.changed", removedEvent.get("type"));
        assertEquals(
            Map.of(
                "person",
                Map.of(
                    "id", removed.id(),
                    "name", "Temp User",
                    "handle", "temp",
                    "role", "member",
                    "active", false)),
            removedEvent.get("object"));
      }

      // Disabled person excluded from GET /v1/people.
      fixture.fdes().disableUnlisted(List.of("boss", "ada", "ada2"), "ada");

      var resp = fixture.send("GET", "/v1/people", ada.token(), null);
      assertEquals(200, resp.statusCode());
      assertEquals(
          Long.toString(fixture.stores().streamLog().position()),
          resp.headers().firstValue(MessagingViews.SEQ_HEADER).orElseThrow());
      var body = YamlUtil.parseMap(resp.body());
      assertEquals(1, body.get("schema_version"));
      var people = asListOfMaps(body.get("people"));
      // Ordered by LOWER(name) ASC, name ASC, id ASC: "Ada" < "ada" < "zoe".
      assertEquals(List.of("Ada", "ada", "zoe"), people.stream().map(p -> p.get("name")).toList());
      assertEquals(
          List.of("member", "viewer", "admin"), people.stream().map(p -> p.get("role")).toList());
      assertEquals(List.of(1, 0, 2), people.stream().map(p -> p.get("passkeys")).toList());
    }
  }

  @Test
  void i11CompanyAgentsRespectsEnvironmentsDefaultFallbackAndNeverLeaksUnjoinedChannels()
      throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var ada = fixture.addPerson("ada", "Ada", "member");
      var bob = fixture.addPerson("bob", "Bob", "member");

      assertEquals(
          422, fixture.send("GET", "/v1/company/agents?foo=bar", ada.token(), null).statusCode());

      var emptyResp = fixture.send("GET", "/v1/company/agents", ada.token(), null);
      assertEquals(200, emptyResp.statusCode());
      assertEquals(List.of(), YamlUtil.parseMap(emptyResp.body()).get("agents"));

      fixture.addProject("proj-a", List.of("claude-code", "codex"));
      fixture.addProject("proj-secret", List.of("antigravity", "claude-code"));
      Acting.system(
          () ->
              new ProjectStore(fixture.db())
                  .upsert(
                      TestDefinitions.yaml(
                          "name: "
                              + DefaultCompanyTemplate.PROJECT
                              + "\nagent:\n  type: claude-code\n  install: [claude-code]\n")));
      DefaultCompanyTemplate.register(fixture.db(), DefaultCompanyTemplate.PROJECT, null);

      var chOwn = createChannel(fixture, ada, "c-own", "own");
      var chFallback = createChannel(fixture, ada, "c-fb", "fallback");
      var chLeft = createChannel(fixture, bob, "c-left", "left-ch");
      var chSecret = createChannel(fixture, bob, "c-secret", "secret");
      fixture.send(
          "POST", "/v1/channels/" + chLeft + "/members", bob.token(), Map.of("id", ada.id()));
      fixture.send("DELETE", "/v1/channels/" + chLeft + "/members/" + ada.id(), bob.token(), null);

      fixture
          .db()
          .execute(
              "INSERT INTO channel_environments (channel_id, project) VALUES (?, ?)",
              chOwn,
              "proj-a");
      fixture
          .db()
          .execute(
              "INSERT INTO channel_environments (channel_id, project) VALUES (?, ?)",
              chSecret,
              "proj-secret");

      var resp = fixture.send("GET", "/v1/company/agents", ada.token(), null);
      assertEquals(200, resp.statusCode());
      assertEquals(
          Long.toString(fixture.stores().streamLog().position()),
          resp.headers().firstValue(MessagingViews.SEQ_HEADER).orElseThrow());
      var body = YamlUtil.parseMap(resp.body());
      assertEquals(1, body.get("schema_version"));
      var agents = asListOfMaps(body.get("agents"));
      var expectedClaudeChannels = List.of(chOwn, chFallback).stream().sorted().toList();
      assertEquals(
          List.of(
              Map.of(
                  "id",
                  "claude-code",
                  "name",
                  "Claude Code",
                  "harness",
                  "claude-code",
                  "asks_first",
                  true,
                  "channels",
                  expectedClaudeChannels,
                  "sign_in_flow",
                  "paste_code",
                  "signed_in",
                  false),
              Map.of(
                  "id",
                  "codex",
                  "name",
                  "Codex CLI",
                  "harness",
                  "codex",
                  "asks_first",
                  false,
                  "channels",
                  List.of(chOwn),
                  "sign_in_flow",
                  "device_code",
                  "signed_in",
                  false)),
          agents);
      // Verify unjoined and left channels never leak.
      assertFalse(resp.body().contains(chSecret));
      assertFalse(resp.body().contains(chLeft));
      assertFalse(resp.body().contains("antigravity"));
    }
  }

  @Test
  void i12CronExprAliasAndScopedFoundationsChangedEventsWorkEndToEnd() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      var admin = fixture.addPerson("boss", "Boss", "admin");
      var ada = fixture.addPerson("ada", "Ada", "member");
      var outsider = fixture.addPerson("out", "Outsider", "member");

      var ch1 = createChannel(fixture, ada, "c-r1", "eng");
      var ch2 = createChannel(fixture, ada, "c-r2", "ops");
      // First channel creation auto-seeds Chief of Staff and emits channel-scoped
      // foundations.changed.
      var seedEvents =
          fixture
              .stores()
              .streamLog()
              .page(ada.id(), 0L, fixture.stores().streamLog().position())
              .stream()
              .filter(e -> e.type() == StreamLog.EventType.FOUNDATIONS_CHANGED)
              .toList();
      assertEquals(1, seedEvents.size(), "first channel seed emits foundations.changed");
      assertEquals(ch1, seedEvents.getFirst().channelId());
      assertEquals(
          "routine",
          asMap(YamlUtil.parseMap(seedEvents.getFirst().payload()).get("object")).get("kind"));

      fixture.send(
          "POST", "/v1/channels/" + ch2 + "/members", ada.token(), Map.of("id", outsider.id()));

      // Mismatched schedule_cron and cron_expr rejected with 422 on create.
      var mismatchCreate =
          fixture.send(
              "POST",
              "/v1/routines",
              ada.token(),
              Map.of(
                  "slug", "bad-cron",
                  "name", "Bad Cron",
                  "trigger_kind", "schedule",
                  "schedule_cron", "0 9 * * *",
                  "cron_expr", "0 10 * * *",
                  "channel_id", ch1,
                  "agent", "claude-code",
                  "prompt", "hi"));
      assertEquals(422, mismatchCreate.statusCode());

      var startCursor = fixture.stores().streamLog().position();
      try (var adaStream = fixture.openStream("/v1/stream", ada.token());
          var outsiderStream = fixture.openStream("/v1/stream", outsider.token())) {
        adaStream.live(WAIT);
        outsiderStream.live(WAIT);

        // Create routine using backward-compatible cron_expr alias.
        var createdRoutineResp =
            fixture.send(
                "POST",
                "/v1/routines",
                ada.token(),
                Map.of(
                    "slug", "daily-check",
                    "name", "Daily Check",
                    "trigger_kind", "schedule",
                    "cron_expr", "0 9 * * *",
                    "channel_id", ch1,
                    "agent", "claude-code",
                    "prompt", "Run checks."));
        assertEquals(201, createdRoutineResp.statusCode(), createdRoutineResp.body());
        var routineBody = YamlUtil.parseMap(createdRoutineResp.body());
        var routineId = routineBody.get("id").toString();
        assertEquals("0 9 * * *", routineBody.get("schedule_cron"));

        // Ada (member of ch1) receives channel-scoped foundations.changed; outsider does NOT.
        var routineCreatedEvent = adaStream.nextFrame(WAIT).json();
        assertEquals("foundations.changed", routineCreatedEvent.get("type"));
        assertEquals(ch1, routineCreatedEvent.get("channel_id"));
        assertEquals(Map.of("kind", "routine", "id", routineId), routineCreatedEvent.get("object"));

        // Mismatched schedule_cron and cron_expr rejected with 422 on update.
        assertEquals(
            422,
            fixture
                .send(
                    "PUT",
                    "/v1/routines/" + routineId,
                    ada.token(),
                    Map.of("schedule_cron", "0 8 * * *", "cron_expr", "0 9 * * *"))
                .statusCode());

        // Matching schedule_cron and cron_expr accepted on update; moving to ch2 notifies both ch2
        // and ch1.
        var updatedRoutine =
            fixture.send(
                "PUT",
                "/v1/routines/" + routineId,
                ada.token(),
                Map.of(
                    "schedule_cron", "0 8 * * *",
                    "cron_expr", "0 8 * * *",
                    "channel_id", ch2));
        assertEquals(200, updatedRoutine.statusCode(), updatedRoutine.body());
        assertEquals("0 8 * * *", YamlUtil.parseMap(updatedRoutine.body()).get("schedule_cron"));

        // Outsider (member of ch2, not ch1) receives ONLY the ch2 event, NEVER ch1's events!
        var outsiderMoved = outsiderStream.nextFrame(WAIT).json();
        assertEquals("foundations.changed", outsiderMoved.get("type"));
        assertEquals(ch2, outsiderMoved.get("channel_id"));
        assertEquals(Map.of("kind", "routine", "id", routineId), outsiderMoved.get("object"));

        // Ada (member of both ch1 and ch2) receives both move notifications.
        assertEquals("foundations.changed", adaStream.nextFrame(WAIT).json().get("type"));
        assertEquals("foundations.changed", adaStream.nextFrame(WAIT).json().get("type"));

        // No-op routine PUT skips write and emits no foundations.changed.
        var posBeforeNoopRoutine = fixture.stores().streamLog().position();
        assertEquals(
            200,
            fixture
                .send(
                    "PUT", "/v1/routines/" + routineId, ada.token(), Map.of("name", "Daily Check"))
                .statusCode());
        assertEquals(posBeforeNoopRoutine, fixture.stores().streamLog().position());

        // Verify outsider replay never saw ch1's routine create event.
        var outsiderReplay =
            fixture
                .stores()
                .streamLog()
                .page(outsider.id(), startCursor, fixture.stores().streamLog().position());
        assertTrue(
            outsiderReplay.stream().noneMatch(e -> ch1.equals(e.channelId())),
            "non-member must never see ch1 routine events on replay");

        // Delete routine emits channel-scoped foundations.changed.
        assertEquals(
            204,
            fixture.send("DELETE", "/v1/routines/" + routineId, ada.token(), null).statusCode());
        var routineDeleted = outsiderStream.nextFrame(WAIT).json();
        assertEquals("foundations.changed", routineDeleted.get("type"));
        assertEquals(ch2, routineDeleted.get("channel_id"));
        assertEquals(Map.of("kind", "routine", "id", routineId), routineDeleted.get("object"));
        assertEquals("foundations.changed", adaStream.nextFrame(WAIT).json().get("type"));

        // Skill create, update, delete emit company-wide foundations.changed.
        var createdSkill =
            fixture.send(
                "POST",
                "/v1/skills",
                admin.token(),
                Map.of(
                    "slug", "lint",
                    "name", "Lint",
                    "content_md", "# Lint\nRun linter."));
        assertEquals(201, createdSkill.statusCode(), createdSkill.body());
        var skillId = YamlUtil.parseMap(createdSkill.body()).get("id").toString();
        for (var s : List.of(adaStream, outsiderStream)) {
          var ev = s.nextFrame(WAIT).json();
          assertEquals("foundations.changed", ev.get("type"));
          assertEquals("", ev.get("channel_id"));
          assertEquals(Map.of("kind", "skill", "id", skillId), ev.get("object"));
        }

        assertEquals(
            200,
            fixture
                .send("PUT", "/v1/skills/" + skillId, admin.token(), Map.of("name", "Lint v2"))
                .statusCode());
        for (var s : List.of(adaStream, outsiderStream)) {
          var ev = s.nextFrame(WAIT).json();
          assertEquals("foundations.changed", ev.get("type"));
          assertEquals(Map.of("kind", "skill", "id", skillId), ev.get("object"));
        }

        // No-op skill PUT skips write and emits no foundations.changed.
        var posBeforeNoopSkill = fixture.stores().streamLog().position();
        assertEquals(
            200,
            fixture
                .send("PUT", "/v1/skills/" + skillId, admin.token(), Map.of("name", "Lint v2"))
                .statusCode());
        assertEquals(posBeforeNoopSkill, fixture.stores().streamLog().position());

        assertEquals(
            204, fixture.send("DELETE", "/v1/skills/" + skillId, admin.token(), null).statusCode());
        for (var s : List.of(adaStream, outsiderStream)) {
          var ev = s.nextFrame(WAIT).json();
          assertEquals("foundations.changed", ev.get("type"));
          assertEquals(Map.of("kind", "skill", "id", skillId), ev.get("object"));
        }

        // Integration create, update, delete emit company-wide foundations.changed.
        var createdIntegration =
            fixture.send(
                "POST",
                "/v1/integrations",
                admin.token(),
                Map.of(
                    "slug", "gh",
                    "name", "GitHub",
                    "kind", "mcp_stdio",
                    "transport", Map.of("command", "npx")));
        assertEquals(201, createdIntegration.statusCode(), createdIntegration.body());
        var intId = YamlUtil.parseMap(createdIntegration.body()).get("id").toString();
        for (var s : List.of(adaStream, outsiderStream)) {
          var ev = s.nextFrame(WAIT).json();
          assertEquals("foundations.changed", ev.get("type"));
          assertEquals("", ev.get("channel_id"));
          assertEquals(Map.of("kind", "integration", "id", intId), ev.get("object"));
        }

        assertEquals(
            200,
            fixture
                .send("PUT", "/v1/integrations/" + intId, admin.token(), Map.of("name", "GitHub 2"))
                .statusCode());
        for (var s : List.of(adaStream, outsiderStream)) {
          var ev = s.nextFrame(WAIT).json();
          assertEquals("foundations.changed", ev.get("type"));
          assertEquals(Map.of("kind", "integration", "id", intId), ev.get("object"));
        }

        // No-op integration PUT skips write and emits no foundations.changed.
        var posBeforeNoopInt = fixture.stores().streamLog().position();
        assertEquals(
            200,
            fixture
                .send("PUT", "/v1/integrations/" + intId, admin.token(), Map.of("name", "GitHub 2"))
                .statusCode());
        assertEquals(posBeforeNoopInt, fixture.stores().streamLog().position());

        assertEquals(
            204,
            fixture.send("DELETE", "/v1/integrations/" + intId, admin.token(), null).statusCode());
        for (var s : List.of(adaStream, outsiderStream)) {
          var ev = s.nextFrame(WAIT).json();
          assertEquals("foundations.changed", ev.get("type"));
          assertEquals(Map.of("kind", "integration", "id", intId), ev.get("object"));
        }
      }
    }
  }

  private static String createChannel(
      MessagingServerFixture fixture,
      MessagingServerFixture.Caller caller,
      String clientId,
      String name)
      throws Exception {
    return YamlUtil.parseMap(
            fixture
                .send(
                    "POST",
                    "/v1/channels",
                    caller.token(),
                    Map.of("client_id", clientId, "name", name))
                .body())
        .get("id")
        .toString();
  }

  private static String createThread(
      MessagingServerFixture fixture,
      MessagingServerFixture.Caller caller,
      String channelId,
      String clientId,
      String title)
      throws Exception {
    return YamlUtil.parseMap(
            fixture
                .send(
                    "POST",
                    "/v1/channels/" + channelId + "/threads",
                    caller.token(),
                    Map.of(
                        "client_id",
                        clientId,
                        "title",
                        title,
                        "text",
                        "Opening message.",
                        "visibility",
                        "channel"))
                .body())
        .get("id")
        .toString();
  }

  private static List<Map<String, String>> sortedPeople(
      String id1, String name1, String id2, String name2) {
    return List.of(Map.of("id", id1, "name", name1), Map.of("id", id2, "name", name2)).stream()
        .sorted(java.util.Comparator.comparing(m -> m.get("id")))
        .toList();
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> asMap(Object value) {
    return (Map<String, Object>) value;
  }

  @SuppressWarnings("unchecked")
  private static List<Object> asList(Object value) {
    return (List<Object>) value;
  }

  @SuppressWarnings("unchecked")
  private static List<Map<String, Object>> asListOfMaps(Object value) {
    return (List<Map<String, Object>>) value;
  }
}
