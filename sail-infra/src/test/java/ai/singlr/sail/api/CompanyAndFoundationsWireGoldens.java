/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.PageToken;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.WebauthnCredentialStore;
import ai.singlr.sail.webauthn.RegisteredCredential;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Records the cross-channel tasks, company directory ({@code /v1/people}, {@code
 * /v1/company/agents}), and foundations ({@code /v1/routines}, {@code /v1/skills}, {@code
 * /v1/integrations}, {@code /v1/runners}) wire-next goldens for {@link WireGoldensTest}.
 */
final class CompanyAndFoundationsWireGoldens {

  private static final Instant START = Instant.parse("2026-11-11T09:00:00.656Z");
  private static final Duration WAIT = Duration.ofSeconds(10);
  private static final String CAROL_ID = "fde_00000000000000000000000000000003";
  private static final String DISABLED_ID = "fde_00000000000000000000000000000004";

  private CompanyAndFoundationsWireGoldens() {}

  static void record(WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    recordTasks(recorder, adaPin, bobPin);
    recordCompanyAndFoundations(recorder, adaPin, bobPin);
  }

  private static void recordTasks(WireGoldensTest.Recorder recorder, String adaPin, String bobPin)
      throws Exception {
    var clock = new ManualClock(START, Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "member");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");
      var carol = fixture.addPinnedPerson(CAROL_ID, "carol", "Carol", "member");

      var appChannel =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-tasks-app", "name", "app"))
                      .body())
              .get("id")
              .toString();
      var opsChannel =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-tasks-ops", "name", "ops"))
                      .body())
              .get("id")
              .toString();
      fixture.send(
          "POST", "/v1/channels/" + appChannel + "/members", ada.token(), Map.of("id", bob.id()));
      fixture.send(
          "POST", "/v1/channels/" + opsChannel + "/members", ada.token(), Map.of("id", carol.id()));

      var t1 =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + appChannel + "/threads",
                          ada.token(),
                          Map.of(
                              "client_id",
                              "th-cross-1",
                              "title",
                              "Ship API",
                              "text",
                              "Implement cross-channel tasks.",
                              "visibility",
                              "channel"))
                      .body())
              .get("id")
              .toString();
      var t2 =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + appChannel + "/threads",
                          ada.token(),
                          Map.of(
                              "client_id",
                              "th-cross-2",
                              "title",
                              "Verify client",
                              "text",
                              "Blocked until API ships.",
                              "visibility",
                              "channel"))
                      .body())
              .get("id")
              .toString();
      var t3 =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + opsChannel + "/threads",
                          carol.token(),
                          Map.of(
                              "client_id",
                              "th-cross-3",
                              "title",
                              "Rotate keys",
                              "text",
                              "Quarterly key rotation.",
                              "visibility",
                              "channel"))
                      .body())
              .get("id")
              .toString();
      assertTrue(t2.compareTo(t1) > 0 && t3.compareTo(t2) > 0, "UUIDv7 ids increase monotonically");

      fixture.send(
          "PUT",
          "/v1/threads/" + t1 + "/task",
          ada.token(),
          Map.of("limit", Map.of("usd", 5.0, "seconds", 3600)));
      fixture.send(
          "POST",
          "/v1/threads/" + t1 + "/task:claim",
          bob.token(),
          Map.of("client_id", "claim-cross-1"));
      fixture.send(
          "PUT",
          "/v1/threads/" + t2 + "/task",
          ada.token(),
          Map.of("waits_for", List.of(t1), "needs", bob.id()));
      fixture.send("PUT", "/v1/threads/" + t3 + "/task", carol.token(), Map.of());

      var startMillis = DateTimeUtils.toMillis(START);
      // Pin canonical order so thread ids increase monotonically (t1 < t2 < t3), matching real
      // UUIDv7 order so same-millisecond board pages sort strictly by thread_id DESC (WIRE.md 4g).
      recorder.canonicalId(opsChannel);
      recorder.canonicalId(t1);
      recorder.canonicalId(appChannel);
      var canonicalT2 = recorder.canonicalId(t2);
      recorder.canonicalId(t3);
      recorder.pinId(
          PageToken.encodePosition(
              PageToken.Scope.TASKS, new PageToken.Position(3L, startMillis, t2)),
          PageToken.encodePosition(
              PageToken.Scope.TASKS, new PageToken.Position(3L, startMillis, canonicalT2)));

      var page1 =
          recorder.record(fixture::send, "tasks", "GET", "/v1/tasks?limit=2", ada.token(), null);
      var nextToken = page1.get("next").toString();
      recorder.record(
          fixture::send,
          "tasks-next-page",
          "GET",
          "/v1/tasks?before=" + nextToken + "&limit=2",
          ada.token(),
          null);
    }
  }

  private static void recordCompanyAndFoundations(
      WireGoldensTest.Recorder recorder, String adaPin, String bobPin) throws Exception {
    var clock = new ManualClock(START, Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var bob = fixture.addPinnedPerson(bobPin, "bob", "Bob", "member");
      fixture.addPinnedPerson(CAROL_ID, "carol", "Carol", "viewer");
      fixture
          .db()
          .execute(
              "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
                  + " VALUES (?, ?, ?, ?, ?, 'disabled', 1)",
              DISABLED_ID,
              "dan",
              "Dan Disabled",
              "dan@example.com",
              "member");

      var credentials = new WebauthnCredentialStore(fixture.db());
      credentials.save(
          new RegisteredCredential(
              new byte[] {1, 2, 3, 4}, new byte[] {10, 20}, -7, 0, null, true, true),
          ada.id(),
          "MacBook Touch ID");
      credentials.save(
          new RegisteredCredential(
              new byte[] {5, 6, 7, 8}, new byte[] {30, 40}, -7, 0, null, true, false),
          ada.id(),
          "YubiKey");
      credentials.save(
          new RegisteredCredential(
              new byte[] {9, 10, 11, 12}, new byte[] {50, 60}, -7, 0, null, true, true),
          bob.id(),
          "Bob Mac");

      recorder.record(fixture::send, "people", "GET", "/v1/people", bob.token(), null);

      // Empty lists for all 4 foundations (before any channel auto-seeds a routine).
      var emptyRoutines =
          recorder.record(
              fixture::send, "routines-empty", "GET", "/v1/routines", ada.token(), null);
      assertEquals(List.of(), emptyRoutines.get("routines"));
      var emptySkills =
          recorder.record(fixture::send, "skills-empty", "GET", "/v1/skills", ada.token(), null);
      assertEquals(List.of(), emptySkills.get("skills"));
      var emptyRunners =
          recorder.record(fixture::send, "runners-empty", "GET", "/v1/runners", ada.token(), null);
      assertEquals(List.of(), emptyRunners.get("runners"));

      fixture.addProject("app", List.of("claude-code", "codex"));
      Acting.system(
          () ->
              new ProjectStore(fixture.db())
                  .upsert(
                      TestDefinitions.yaml(
                          "name: "
                              + DefaultCompanyTemplate.PROJECT
                              + "\nagent:\n  type: claude-code\n  install: [claude-code]\n")));
      fixture.addProject("secret-proj", List.of("antigravity"));
      DefaultCompanyTemplate.register(fixture.db(), DefaultCompanyTemplate.PROJECT, null);

      var appChannel =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-co-app", "name", "app"))
                      .body())
              .get("id")
              .toString();
      var seededCosBody = new LinkedHashMap<String, Object>();
      seededCosBody.put("slug", "chief-of-staff");
      seededCosBody.put("name", "Chief of Staff");
      seededCosBody.put(
          "description",
          "Weekday morning operational briefing covering open tasks, pending approvals, and active"
              + " threads.");
      seededCosBody.put("trigger_kind", "schedule");
      seededCosBody.put("schedule_cron", "0 8 * * 1-5");
      seededCosBody.put("timezone", "UTC");
      seededCosBody.put("channel_id", appChannel);
      seededCosBody.put("agent", "claude-code");
      seededCosBody.put(
          "prompt",
          "Review open tasks, pending approvals, and recent channel activity. Post a concise"
              + " morning briefing highlighting blockers, priorities, and recommended next steps.");
      seededCosBody.put("thread_mode", "new_thread");
      assertEquals(
          201, fixture.send("POST", "/v1/routines", ada.token(), seededCosBody).statusCode());
      var opsChannel =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-co-ops", "name", "ops"))
                      .body())
              .get("id")
              .toString();
      var secretChannel =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          bob.token(),
                          Map.of("client_id", "ch-co-secret", "name", "secret"))
                      .body())
              .get("id")
              .toString();
      fixture
          .db()
          .execute(
              "INSERT INTO channel_environments (channel_id, project) VALUES (?, ?)",
              appChannel,
              "app");
      fixture
          .db()
          .execute(
              "INSERT INTO channel_environments (channel_id, project) VALUES (?, ?)",
              secretChannel,
              "secret-proj");

      recorder.record(
          fixture::send, "company-agents", "GET", "/v1/company/agents", ada.token(), null);

      // Populated routines.
      var triageBody = new LinkedHashMap<String, Object>();
      triageBody.put("slug", "morning-triage");
      triageBody.put("name", "Morning Triage");
      triageBody.put("description", "Summarize overnight errors.");
      triageBody.put("trigger_kind", "schedule");
      triageBody.put("schedule_cron", "0 9 * * 1-5");
      triageBody.put("timezone", "UTC");
      triageBody.put("channel_id", appChannel);
      triageBody.put("agent", "claude-code");
      triageBody.put("prompt", "Review overnight error logs and summarize top regressions.");
      triageBody.put("thread_mode", "new_thread");
      var createdRoutine = fixture.send("POST", "/v1/routines", ada.token(), triageBody);
      assertEquals(201, createdRoutine.statusCode(), createdRoutine.body());
      recorder.record(fixture::send, "routines", "GET", "/v1/routines", ada.token(), null);

      // Populated skills.
      var createdSkill =
          fixture.send(
              "POST",
              "/v1/skills",
              ada.token(),
              Map.of(
                  "slug",
                  "release-notes",
                  "name",
                  "Release Notes",
                  "description",
                  "Draft user-facing release notes from merged commits.",
                  "content_md",
                  "# Release Notes\n\nSummarize user-visible changes concisely.",
                  "auto_attach",
                  true));
      assertEquals(201, createdSkill.statusCode(), createdSkill.body());
      var skillId = YamlUtil.parseMap(createdSkill.body()).get("id").toString();
      recorder.record(fixture::send, "skills", "GET", "/v1/skills", ada.token(), null);

      recorder.canonicalId("00000000-0000-7000-8000-removed-0058");
      assertEquals(
          200,
          fixture
              .send(
                  "PUT",
                  "/v1/skills/" + skillId,
                  ada.token(),
                  Map.of(
                      "description", "Draft user-facing release notes from merged commits (v2)."))
              .statusCode());

      // Populated runners (cloud + personal mac).
      var cloudRunner =
          fixture.send(
              "POST",
              "/v1/runners/enroll",
              ada.token(),
              Map.of("name", "cloud-eu-1", "kind", "cloud_incus", "max_computers", 16));
      assertEquals(201, cloudRunner.statusCode(), cloudRunner.body());
      @SuppressWarnings("unchecked")
      var cloudId =
          ((Map<String, Object>) YamlUtil.parseMap(cloudRunner.body()).get("runner"))
              .get("id")
              .toString();
      recorder.pinId(cloudId, "run_00000000000070008000000000000001");

      var macRunner =
          fixture.send(
              "POST",
              "/v1/runners/enroll",
              ada.token(),
              Map.of("name", "ada-macbook", "kind", "personal_mac", "max_computers", 2));
      assertEquals(201, macRunner.statusCode(), macRunner.body());
      @SuppressWarnings("unchecked")
      var macId =
          ((Map<String, Object>) YamlUtil.parseMap(macRunner.body()).get("runner"))
              .get("id")
              .toString();
      recorder.pinId(macId, "run_00000000000070008000000000000002");

      recorder.record(fixture::send, "runners", "GET", "/v1/runners", ada.token(), null);

      try (var live = fixture.openStream("/v1/stream", ada.token())) {
        live.live(WAIT);

        var updatedSkill =
            fixture.send("PUT", "/v1/skills/" + skillId, ada.token(), Map.of("auto_attach", false));
        assertEquals(200, updatedSkill.statusCode(), updatedSkill.body());
        var foundationsFrame = live.nextFrame(WAIT);
        assertEquals("foundations.changed", foundationsFrame.json().get("type"));
        recorder.recordFrame("stream-foundations-changed", foundationsFrame);

        fixture.stores().runners().markOnline(cloudId, "linux", "amd64", "{}", 1);
        var runnerFrame = live.nextFrame(WAIT);
        assertEquals("runner.changed", runnerFrame.json().get("type"));
        recorder.recordFrame("stream-runner-changed", runnerFrame);

        fixture.fdes().remove(CAROL_ID);
        var personFrame = live.nextFrame(WAIT);
        assertEquals("person.changed", personFrame.json().get("type"));
        recorder.recordFrame("stream-person-changed", personFrame);
      }
    }
  }

  /**
   * Records a standalone {@code wire-next/} golden for a thread whose computer is assigned to a
   * remote runner (exposing additive {@code runner_id}, {@code runner_name}, {@code runner_kind}).
   * Invoked at the end of {@link WireGoldensTest} so earlier synthetic IDs remain untouched.
   */
  static void recordRemoteRunnerComputer(WireGoldensTest.Recorder recorder, String adaPin)
      throws Exception {
    var clock = new ManualClock(START, Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var chId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-remote-runner", "name", "eng"))
                      .body())
              .get("id")
              .toString();
      var cloudResp =
          fixture.send(
              "POST",
              "/v1/runners/enroll",
              ada.token(),
              Map.of("name", "cloud-eu-1", "kind", "cloud_incus", "max_computers", 16));
      assertEquals(201, cloudResp.statusCode(), cloudResp.body());
      @SuppressWarnings("unchecked")
      var cloudId =
          ((Map<String, Object>) YamlUtil.parseMap(cloudResp.body()).get("runner"))
              .get("id")
              .toString();
      recorder.pinId(cloudId, "run_00000000000070008000000000000001");
      var threadResp =
          fixture.send(
              "POST",
              "/v1/channels/" + chId + "/threads",
              ada.token(),
              Map.of(
                  "client_id",
                  "thr-remote-runner-1",
                  "title",
                  "Remote runner build",
                  "text",
                  "Run on cloud-eu-1"));
      assertEquals(201, threadResp.statusCode(), threadResp.body());
      var remoteThreadId = YamlUtil.parseMap(threadResp.body()).get("id").toString();
      fixture
          .db()
          .execute(
              "INSERT INTO thread_computers"
                  + " (thread_id, project, workspace, state, template_version, shared, since,"
                  + " attempt, runner_id)"
                  + " VALUES (?1, 'app', 't-remote-1', 'running', 'v1', 0, ?2, 1, ?3)",
              remoteThreadId,
              clock.instant(),
              cloudId);
      recorder.record(
          fixture::send,
          "thread-computer-remote-runner",
          "GET",
          "/v1/threads/" + remoteThreadId,
          ada.token(),
          null);
    }
  }

  /**
   * Records a standalone {@code wire-next/} golden for a private confined thread exposing {@code
   * cross_channel_scope: true} via {@code PUT /v1/threads/{t}/scope} (R3).
   */
  static void recordCrossChannelScope(WireGoldensTest.Recorder recorder, String adaPin)
      throws Exception {
    var clock = new ManualClock(START, Duration.ofDays(7));
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      var ada = fixture.addPinnedPerson(adaPin, "ada", "Ada Lovelace", "admin");
      var chId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels",
                          ada.token(),
                          Map.of("client_id", "ch-r3-scope", "name", "exec"))
                      .body())
              .get("id")
              .toString();
      var threadId =
          YamlUtil.parseMap(
                  fixture
                      .send(
                          "POST",
                          "/v1/channels/" + chId + "/threads",
                          ada.token(),
                          Map.of(
                              "client_id",
                              "thr-r3-scope-1",
                              "title",
                              "Weekly Executive Brief",
                              "text",
                              "Summarize open blockers across all channels.",
                              "visibility",
                              "restricted"))
                      .body())
              .get("id")
              .toString();
      recorder.record(
          fixture::send,
          "thread-cross-channel-scope",
          "PUT",
          "/v1/threads/" + threadId + "/scope",
          ada.token(),
          Map.of("cross_channel_scope", true));
    }
  }
}
