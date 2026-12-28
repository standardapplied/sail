/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.access.baseline.GoldenFiles;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.StreamLog;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.SortedMap;
import java.util.TreeMap;
import java.util.regex.Pattern;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Recorded examples of the messaging wire contract ({@code WIRE.md} section 6), one run of one
 * scenario in the order of its cursor, in {@code ClientGoldensTest}'s JSON format; an answer's
 * {@code Seq} header is its {@code response.headers.seq}. Re-record on deliberate wire changes with
 * {@code -Dsail.access.baseline=record}.
 *
 * <p>Which folder holds an example is read from the folders, never listed here ({@link #place}):
 * {@code wire/} is what the apps' kit makes or decodes today, which its own test holds that folder
 * to, and {@code wire-next/} is everything else. A name in both is an example the server now sends
 * otherwise than the kit reads it: {@code wire-next/} holds it as sent and {@code wire/} is left as
 * the kit pins it, until the kit's pull request moves the one over the other. So an answer that
 * changes for an example the kit pins is recorded by first copying its file into {@code
 * wire-next/}, and a new example lands there.
 */
class WireGoldensTest {

  private static final Path GOLDENS = Path.of("..", "clients", "SailKit", "Tests", "Goldens");
  private static final Path WIRE = GOLDENS.resolve("wire");
  private static final Path NEXT = GOLDENS.resolve("wire-next");

  /** What each of the two folders must hold. */
  record Folders(SortedMap<String, String> wire, SortedMap<String, String> next) {}

  private static final Instant AT = Instant.parse("2026-11-11T09:00:00.656Z");
  private static final Pattern UUID =
      Pattern.compile("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}");
  private static final Pattern CHECKPOINT_SNAPSHOT = Pattern.compile("cp-(\\d{14})-[0-9a-f]{8}");
  private static final String ADA_ID = "fde_00000000000000000000000000000001";
  private static final String BOB_ID = "fde_00000000000000000000000000000002";
  private static final String SERVER_ID = "00000000000000000000000000000001";

  private Clock savedClock;
  @TempDir Path turnDir;

  @BeforeEach
  void pinClock() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
  }

  @AfterEach
  void restoreClock() {
    DateTimeUtils.clock = savedClock;
  }

  @Test
  void theMessagingRoutesAnswerAsTheWireGoldensSay() throws Exception {
    try (var fixture = MessagingServerFixture.start()) {
      fixture.skipDefaultRoutineSeed();
      var ada = fixture.addPinnedPerson(ADA_ID, "ada", "Ada Lovelace", "member");
      var bob = fixture.addPinnedPerson(BOB_ID, "bob", "Bob", "member");
      var recorder = new Recorder(fixture, new DatabaseCatalog(fixture.db()).id());

      var ch =
          recorder.record(
              "channel-created",
              "POST",
              "/v1/channels",
              ada.token(),
              Map.of("client_id", "ch-app", "name", "app"));
      var channelId = ch.get("id").toString();

      recorder.record(
          "channel-candidates",
          "GET",
          "/v1/channels/" + channelId + "/candidates",
          ada.token(),
          null);
      recorder.record(
          "channel-member-added",
          "POST",
          "/v1/channels/" + channelId + "/members",
          ada.token(),
          Map.of("id", bob.id()));
      recorder.record(
          "channel-members", "GET", "/v1/channels/" + channelId + "/members", ada.token(), null);

      var thread =
          recorder.record(
              "thread-created",
              "POST",
              "/v1/channels/" + channelId + "/threads",
              ada.token(),
              Map.of(
                  "client_id",
                  "th-1",
                  "title",
                  "Launch checklist",
                  "text",
                  "Ready to ship.",
                  "visibility",
                  "channel"));
      var threadId = thread.get("id").toString();

      recorder.record(
          "thread-participant-added",
          "POST",
          "/v1/threads/" + threadId + "/participants",
          ada.token(),
          Map.of("id", bob.id()));

      var msgBody =
          Map.<String, Object>of("client_id", "msg-2", "text", "Tests are green.", "when", "now");
      recorder.record(
          "message-posted", "POST", "/v1/threads/" + threadId + "/messages", ada.token(), msgBody);
      recorder.record(
          "message-posted-again",
          "POST",
          "/v1/threads/" + threadId + "/messages",
          ada.token(),
          msgBody);
      recorder.record(
          "refusal-client-id-reused",
          "POST",
          "/v1/threads/" + threadId + "/messages",
          ada.token(),
          Map.of("client_id", "msg-2", "text", "Different body.", "when", "now"));

      recorder.record(
          "thread-messages",
          "GET",
          "/v1/threads/" + threadId + "/messages?limit=50",
          bob.token(),
          null);
      recorder.record("me", "GET", "/v1/me", bob.token(), null);
      recorder.record(
          "channel-threads",
          "GET",
          "/v1/channels/" + channelId + "/threads?limit=50",
          bob.token(),
          null);
      recorder.record("thread", "GET", "/v1/threads/" + threadId, bob.token(), null);
      recorder.record(
          "thread-read",
          "POST",
          "/v1/threads/" + threadId + ":read",
          bob.token(),
          Map.of("seq", 1));
      recorder.record(
          "channel-read",
          "POST",
          "/v1/channels/" + channelId + ":read",
          bob.token(),
          Map.of("up_to", fixture.stores().streamLog().position()));

      recorder.record(
          "thread-participant-removed",
          "DELETE",
          "/v1/threads/" + threadId + "/participants/" + bob.id(),
          ada.token(),
          null);
      recorder.record(
          "channel-member-removed",
          "DELETE",
          "/v1/channels/" + channelId + "/members/" + bob.id(),
          ada.token(),
          null);
      recorder.record(
          "refusal-not-found", "GET", "/v1/channels/" + channelId + "/members", bob.token(), null);

      recordStreamFrames(fixture, recorder, ada, bob, channelId);

      fixture.send(
          "POST",
          "/v1/channels/" + channelId + "/threads",
          ada.token(),
          Map.of(
              "client_id",
              "th-2",
              "title",
              "Deploy notes",
              "text",
              "Tagged release.",
              "visibility",
              "channel"));
      var firstPage =
          recorder.record(
              "channel-threads-first-page",
              "GET",
              "/v1/channels/" + channelId + "/threads?limit=1",
              bob.token(),
              null);
      var nextToken = firstPage.get("next").toString();
      recorder.record(
          "channel-threads-next-page",
          "GET",
          "/v1/channels/" + channelId + "/threads?before=" + nextToken + "&limit=1",
          bob.token(),
          null);

      recordAgentExamples(fixture, recorder, ada, bob);
      TurnWireGoldens.record(turnDir, recorder, ADA_ID, BOB_ID);
      TaskWireGoldens.record(recorder, ADA_ID, BOB_ID);
      InboxWireGoldens.record(recorder, ADA_ID, BOB_ID);
      ComputerWireGoldens.record(turnDir.resolve("computers"), recorder, ADA_ID, BOB_ID);
      EnvironmentWireGoldens.record(recorder, ADA_ID, BOB_ID);
      ComputerWireGoldens.recordEnds(turnDir.resolve("computer-ends"), recorder, ADA_ID, BOB_ID);
      // Reserve UUID slots 0043..0045 formerly consumed by deleted SwitchWireGoldens so downstream
      // promoted wire/ goldens keep their canonical UUIDs stable.
      recorder.canonicalId("00000000-0000-7000-8000-removed-0043");
      recorder.canonicalId("00000000-0000-7000-8000-removed-0044");
      recorder.canonicalId("00000000-0000-7000-8000-removed-0045");
      ComputerWireGoldens.recordTerminals(turnDir.resolve("terminals"), recorder, ADA_ID, BOB_ID);
      recordServerChanged(recorder, ADA_ID);
      CompanyAndFoundationsWireGoldens.record(recorder, ADA_ID, BOB_ID);
      ChannelMenuWireGoldens.record(recorder, ADA_ID, BOB_ID);
      SharedRoomWireGoldens.record(recorder, ADA_ID, BOB_ID);
      AgentAuthWireGoldens.record(turnDir.resolve("agent-auth"), recorder, ADA_ID, BOB_ID);
      InboxApprovalsWireGoldens.record(
          turnDir.resolve("inbox-approvals"), recorder, ADA_ID, BOB_ID);
      ConfigureWireGoldens.record(turnDir.resolve("configure-k4"), recorder, ADA_ID, BOB_ID);
      ScaleWireGoldens.record(turnDir.resolve("scale-k5"), recorder, ADA_ID, BOB_ID);
      ConnectorWireGoldens.record(turnDir.resolve("connectors-c1"), recorder, ADA_ID, BOB_ID);
      CompanyAndFoundationsWireGoldens.recordRemoteRunnerComputer(recorder, ADA_ID);
      PushWireGoldens.record(recorder, ADA_ID);
      TerminalWsTicketWireGoldens.record(turnDir.resolve("ws-tickets"), recorder, ADA_ID, BOB_ID);
      CompanyAndFoundationsWireGoldens.recordCrossChannelScope(recorder, ADA_ID);
      ScaleWireGoldens.recordPhoneRows(turnDir.resolve("phone-n4-n5"), recorder, ADA_ID, BOB_ID);
      ScaleWireGoldens.recordStructuredRefs(
          turnDir.resolve("structured-refs-r2"), recorder, ADA_ID, BOB_ID);
      PeopleAgentsQuietWireGoldens.record(recorder, ADA_ID, BOB_ID);
      ThreadRenameWireGoldens.record(recorder, ADA_ID, BOB_ID);
      P2ToP4WireGoldens.record(turnDir.resolve("p2-p4"), recorder, ADA_ID, BOB_ID);
      P6WireGoldens.record(turnDir.resolve("p6-guided-sign-in"), recorder, ADA_ID, BOB_ID);
      HomeAndInboxQWireGoldens.record(turnDir.resolve("home-inbox-q"), recorder, ADA_ID, BOB_ID);
      ArtifactsWireGoldens.record(turnDir.resolve("artifacts-r"), recorder, ADA_ID, BOB_ID);
      CompanyAgentsSWireGoldens.record(
          turnDir.resolve("company-agents-s"), recorder, ADA_ID, BOB_ID);
      SearchTWireGoldens.record(turnDir.resolve("search-t"), recorder, ADA_ID, BOB_ID);
      ArtifactsWireGoldens.recordWidgets(turnDir.resolve("widgets-r1"), recorder, ADA_ID, BOB_ID);
      WPhoneEngineeringWireGoldens.record(turnDir.resolve("w-phone-eng"), recorder, ADA_ID, BOB_ID);
      XHomeCountsAndGoldens.record(turnDir.resolve("x-home-counts"), recorder, ADA_ID, BOB_ID);
      YKeptPointsWireGoldens.record(
          turnDir.resolve("y-kept-points"), fixture, recorder, ada, ADA_ID);
      KnowledgeWireGoldens.record(recorder, ADA_ID, BOB_ID);
      NamedTemplatesWireGoldens.record(recorder, ADA_ID);
      GreenfieldWave1WireGoldens.record(turnDir.resolve("greenfield-ae"), recorder, ADA_ID, BOB_ID);
      GreenfieldAgAhAiWireGoldens.record(
          turnDir.resolve("greenfield-ag-ah-ai"), recorder, ADA_ID, BOB_ID);

      var wireHolds = GoldenFiles.read(WIRE);
      var folders = place(recorder.goldens, wireHolds, GoldenFiles.read(NEXT).keySet());
      // Legacy integrations were deleted in Slice C (replaced by GET /v1/integrations empty shim,
      // recorded in wire-next/integrations-shim.json). Keep wire/integrations.json pinned untouched
      // until the Swift clients lane removes SailAPI.integrations in Wave 3.
      if (wireHolds.containsKey("integrations.json")) {
        folders.wire().putIfAbsent("integrations.json", wireHolds.get("integrations.json"));
      }
      GoldenFiles.check(WIRE, folders.wire());
      GoldenFiles.check(NEXT, folders.next());
    }
  }

  @Test
  void anExampleStaysWhereTheFoldersHoldItAndANewOneIsTheKitsToLearn() {
    var recorded = files("known", "now", "both", "now", "next", "now", "new", "now");
    var folders = place(recorded, files("known", "old", "both", "pinned"), Set.of("both", "next"));

    assertEquals(files("known", "now", "both", "pinned"), folders.wire());
    assertEquals(files("both", "now", "next", "now", "new", "now"), folders.next());
  }

  @Test
  void aFileNoScenarioProducesIsInNeitherFoldersAnswer() {
    var folders = place(files("made", "now"), files("made", "now", "stale", "old"), Set.of("gone"));

    assertEquals(files("made", "now"), folders.wire());
    assertEquals(files(), folders.next());

    var pinnedOnly = place(files(), files("both", "pinned"), Set.of("both"));
    assertEquals(files(), pinnedOnly.wire(), "the kit's copy of an example no longer produced");
  }

  /**
   * What the two folders must hold of {@code recorded}: an example stays in {@code wire/} while
   * only that folder holds it, and goes to {@code wire-next/} otherwise, with the kit's own copy
   * left in {@code wire/} as it is. A file no scenario produces is in neither answer, and an
   * example neither folder holds is in {@code wire-next/}'s, so the check of each folder fails.
   */
  static Folders place(
      SortedMap<String, String> recorded, SortedMap<String, String> wireHolds, Set<String> next) {
    var folders = new Folders(new TreeMap<>(), new TreeMap<>());
    recorded.forEach(
        (name, text) -> {
          var pinned = wireHolds.get(name);
          if (pinned != null && !next.contains(name)) {
            folders.wire().put(name, text);
            return;
          }
          folders.next().put(name, text);
          if (pinned != null) {
            folders.wire().put(name, pinned);
          }
        });
    return folders;
  }

  private static SortedMap<String, String> files(String... namesAndTexts) {
    var files = new TreeMap<String, String>();
    for (var i = 0; i < namesAndTexts.length; i += 2) {
      files.put(namesAndTexts[i], namesAndTexts[i + 1]);
    }
    return files;
  }

  private static void recordAgentExamples(
      MessagingServerFixture fixture,
      Recorder recorder,
      MessagingServerFixture.Caller ada,
      MessagingServerFixture.Caller bob)
      throws Exception {
    var wait = Duration.ofSeconds(10);
    fixture.addProject("studio", List.of("claude-code", "codex", "antigravity"));
    var studio =
        YamlUtil.parseMap(
            fixture
                .send(
                    "POST",
                    "/v1/channels",
                    ada.token(),
                    Map.of("client_id", "ch-studio", "name", "studio"))
                .body());
    var studioId = studio.get("id").toString();
    fixture.link(studioId, "studio");
    fixture.send(
        "POST", "/v1/channels/" + studioId + "/members", ada.token(), Map.of("id", bob.id()));
    recorder.record(
        "channel-members-agents",
        "GET",
        "/v1/channels/" + studioId + "/members",
        ada.token(),
        null);

    recorder.record(
        "thread-created-agent",
        "POST",
        "/v1/channels/" + studioId + "/threads",
        ada.token(),
        Map.of(
            "client_id",
            "th-agent-1",
            "title",
            "Review build",
            "text",
            "Take a look at the failing test.",
            "visibility",
            "channel",
            "mentions",
            List.of("claude-code")));

    var plain =
        YamlUtil.parseMap(
            fixture
                .send(
                    "POST",
                    "/v1/channels/" + studioId + "/threads",
                    ada.token(),
                    Map.of(
                        "client_id",
                        "th-agent-2",
                        "title",
                        "Release check",
                        "text",
                        "Starting checks.",
                        "visibility",
                        "channel"))
                .body());
    var plainId = plain.get("id").toString();

    try (var live = fixture.openStream("/v1/stream", ada.token())) {
      live.live(wait);

      recorder.record(
          "message-posted-mentions",
          "POST",
          "/v1/threads/" + plainId + "/messages",
          ada.token(),
          Map.of(
              "client_id",
              "msg-mentions",
              "text",
              "Check the build with Bob.",
              "when",
              "now",
              "mentions",
              List.of(bob.id(), "codex")));
      var messageAddedFrame = live.nextFrame(wait);
      var threadChangedFrame = live.nextFrame(wait);
      assertEquals("message.added", messageAddedFrame.json().get("type"));
      assertEquals("thread.changed", threadChangedFrame.json().get("type"));
      recorder.recordFrame("stream-message-added-mentions", messageAddedFrame);
      recorder.recordFrame("stream-thread-changed-agent", threadChangedFrame);

      recorder.record(
          "thread-messages-mentions",
          "GET",
          "/v1/threads/" + plainId + "/messages?limit=50",
          bob.token(),
          null);
      recorder.record(
          "thread-agent-removed",
          "DELETE",
          "/v1/threads/" + plainId + "/agents/codex",
          ada.token(),
          null);
      live.nextFrame(wait);

      recorder.record(
          "thread-agent-added",
          "POST",
          "/v1/threads/" + plainId + "/agents",
          ada.token(),
          Map.of("id", "claude-code"));
      live.nextFrame(wait);

      recorder.record(
          "thread-direct-set",
          "PUT",
          "/v1/threads/" + plainId + "/direct",
          ada.token(),
          Map.of("direct", "participants"));
      live.nextFrame(wait);

      recorder.record(
          "refusal-mention",
          "POST",
          "/v1/threads/" + plainId + "/messages",
          ada.token(),
          Map.of(
              "client_id",
              "msg-bad-mention",
              "text",
              "Hello nobody.",
              "when",
              "now",
              "mentions",
              List.of("fde_unknown")));
    }
  }

  private static void recordStreamFrames(
      MessagingServerFixture fixture,
      Recorder recorder,
      MessagingServerFixture.Caller ada,
      MessagingServerFixture.Caller bob,
      String channelId)
      throws Exception {
    var wait = Duration.ofSeconds(10);
    var recorded = new LinkedHashMap<String, MessagingServerFixture.SseFrame>();

    try (var adaReplay = fixture.openStream("/v1/stream?after=0", ada.token());
        var bobReplay = fixture.openStream("/v1/stream?after=0", bob.token());
        var resetStream = fixture.openStream("/v1/stream?after=999999", ada.token())) {
      var helloFrame = adaReplay.nextFrame(wait);
      recorder.pinId(
          helloFrame.json().get("stream_id").toString(), "str_00000000000000000000000000000001");
      recorder.recordFrame("stream-hello", helloFrame);
      resetStream.nextFrame(wait);
      recorder.recordFrame("stream-reset", resetStream.nextFrame(wait));

      var pos = fixture.stores().streamLog().position();
      collectUntil(adaReplay, pos, recorded, wait);
      var replayEnded = adaReplay.nextFrame(wait);
      assertEquals("live", replayEnded.event());
      recorder.recordFrame("stream-live", replayEnded);

      bobReplay.nextFrame(wait);
      var bobRemoved = bobReplay.nextFrame(wait);
      recorded.putIfAbsent(bobRemoved.json().get("type").toString(), bobRemoved);

      fixture.send(
          "POST", "/v1/channels/" + channelId + "/members", ada.token(), Map.of("id", bob.id()));
      var secret =
          YamlUtil.parseMap(
              fixture
                  .send(
                      "POST",
                      "/v1/channels/" + channelId + "/threads",
                      ada.token(),
                      Map.of(
                          "client_id",
                          "th-secret",
                          "title",
                          "Private sync",
                          "text",
                          "Restricted note.",
                          "visibility",
                          "restricted"))
                  .body());
      var secretId = secret.get("id").toString();
      fixture.send(
          "POST", "/v1/threads/" + secretId + "/participants", ada.token(), Map.of("id", bob.id()));
      fixture.send("POST", "/v1/threads/" + secretId + ":read", bob.token(), Map.of("seq", 1));
      fixture.send(
          "POST",
          "/v1/threads/" + secretId + "/messages",
          ada.token(),
          Map.of("client_id", "msg-s2", "text", "Second secret.", "when", "now"));
      fixture.send(
          "POST",
          "/v1/channels/" + channelId + ":read",
          bob.token(),
          Map.of("up_to", fixture.stores().streamLog().position()));
      collectUntil(bobReplay, fixture.stores().streamLog().position(), recorded, wait);

      fixture.send(
          "DELETE", "/v1/threads/" + secretId + "/participants/" + bob.id(), ada.token(), null);
      collectUntil(bobReplay, fixture.stores().streamLog().position(), recorded, wait);
    }

    for (var type : StreamLog.EventType.values()) {
      if (type == StreamLog.EventType.MESSAGE_CHANGED
          || type == StreamLog.EventType.TASK_CHANGED
          || type == StreamLog.EventType.TASK_REMOVED
          || type == StreamLog.EventType.COMPUTER_CHANGED
          || type == StreamLog.EventType.ENVIRONMENT_CHANGED
          || type == StreamLog.EventType.SERVER_CHANGED
          || type == StreamLog.EventType.TERMINAL_SESSIONS_CHANGED
          || type == StreamLog.EventType.AGENT_AUTH_CHANGED
          || type == StreamLog.EventType.COUNTS_CHANGED
          || type == StreamLog.EventType.BADGE_CHANGED
          || type == StreamLog.EventType.PERSON_CHANGED
          || type == StreamLog.EventType.FOUNDATIONS_CHANGED
          || type == StreamLog.EventType.ARTIFACT_PUBLISHED
          || type == StreamLog.EventType.ARTIFACT_DELETED
          || type == StreamLog.EventType.WIDGET_STATE_CHANGED
          || type == StreamLog.EventType.CHECKPOINTS_CHANGED
          || type == StreamLog.EventType.KNOWLEDGE_CHANGED
          || type.wire().startsWith("inbox.")
          || type.wire().startsWith("runner.")) {
        continue;
      }
      var frame = recorded.get(type.wire());
      if (frame == null) {
        throw new AssertionError("Missing stream golden for " + type.wire());
      }
      recorder.recordFrame("stream-" + type.wire().replace('.', '-'), frame);
    }
    var personalThreadAdded = recorded.get("thread.added.personal");
    if (personalThreadAdded == null) {
      throw new AssertionError("Missing stream golden for thread.added (personal)");
    }
    recorder.recordFrame("stream-thread-added-personal", personalThreadAdded);

    for (var shared :
        List.of(
            "message.added", "thread.added", "thread.changed", "member.added", "member.changed")) {
      var object = objectOf(recorded.get(shared));
      assertFalse(object.containsKey("last_read_seq"), shared + " must omit last_read_seq");
      assertFalse(object.containsKey("unread"), shared + " must omit unread");
    }
    assertTrue(
        objectOf(personalThreadAdded).containsKey("last_read_seq"),
        "personal thread.added must carry last_read_seq");
    assertEquals(
        Boolean.FALSE,
        objectOf(recorded.get("channel.changed")).get("unread"),
        "channel-read channel.changed carries unread: false");
  }

  private static void recordServerChanged(Recorder recorder, String adminPin) throws Exception {
    var wait = Duration.ofSeconds(10);
    var clock = new ManualClock(AT, Duration.ofDays(7));
    try (var serverFixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), clock)) {
      recorder.pinId(new DatabaseCatalog(serverFixture.db()).id(), SERVER_ID);
      var admin = serverFixture.addPinnedPerson(adminPin, "ada", "Ada Lovelace", "admin");
      try (var live = serverFixture.openStream("/v1/stream", admin.token())) {
        live.live(wait);
        serverFixture.send(
            "PATCH", "/v1/server", admin.token(), Map.of("name", "Standard Applied"));
        var frame = live.nextFrame(wait);
        assertEquals("server.changed", frame.json().get("type"));
        recorder.recordFrame("stream-server-changed", frame);
      }
    }
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> objectOf(MessagingServerFixture.SseFrame frame) {
    return (Map<String, Object>) frame.json().get("object");
  }

  private static void collectUntil(
      MessagingServerFixture.SseStream stream,
      long targetSeq,
      Map<String, MessagingServerFixture.SseFrame> recorded,
      Duration wait)
      throws InterruptedException {
    while (true) {
      var frame = stream.nextFrame(wait);
      assertFalse(frame.eof(), "stream ended before seq " + targetSeq);
      if ("change".equals(frame.event())) {
        var type = frame.json().get("type").toString();
        if ("thread.added".equals(type) && objectOf(frame).containsKey("last_read_seq")) {
          recorded.putIfAbsent("thread.added.personal", frame);
        } else {
          recorded.putIfAbsent(type, frame);
        }
        if (Long.parseLong(frame.id()) >= targetSeq) {
          return;
        }
      }
    }
  }

  @FunctionalInterface
  interface Sender {
    HttpResponse<String> send(String method, String path, String token, Map<String, Object> body)
        throws Exception;
  }

  static final class Recorder {

    private final MessagingServerFixture fixture;
    private final String realServerId;
    private final Map<String, String> pinned = new LinkedHashMap<>();
    private final Map<String, String> uuids = new LinkedHashMap<>();
    private final Map<String, String> snapshots = new LinkedHashMap<>();
    private final TreeMap<String, String> goldens = new TreeMap<>();

    private Recorder(MessagingServerFixture fixture, String realServerId) {
      this.fixture = fixture;
      this.realServerId = realServerId;
    }

    void pinId(String actual, String canonical) {
      pinned.put(actual, canonical);
    }

    /** Pins a newly generated secret/token both for future recordings and inside {@code name}. */
    void pinInGolden(String name, String actual, String canonical) {
      if (actual == null || actual.isEmpty()) {
        return;
      }
      pinned.put(actual, canonical);
      var key = name + ".json";
      var existing = goldens.get(key);
      if (existing != null) {
        goldens.put(key, existing.replace(actual, canonical));
      }
    }

    String canonicalId(String uuid) {
      return uuids.computeIfAbsent(
          uuid, id -> String.format("00000000-0000-7000-8000-%012d", uuids.size() + 1));
    }

    private Map<String, Object> record(
        String name, String method, String path, String token, Map<String, Object> body)
        throws Exception {
      return record(fixture::send, name, method, path, token, body);
    }

    Map<String, Object> record(
        Sender sender,
        String name,
        String method,
        String path,
        String token,
        Map<String, Object> body)
        throws Exception {
      var response = sender.send(method, path, token, body);
      var parsed =
          response.body().isEmpty() ? Map.<String, Object>of() : YamlUtil.parseMap(response.body());
      var request = new LinkedHashMap<String, Object>();
      request.put("method", method);
      request.put("path", path);
      if (body != null) {
        request.put("body", body);
      }
      var answer = new LinkedHashMap<String, Object>();
      answer.put("status", response.statusCode());
      response
          .headers()
          .firstValue(MessagingViews.SEQ_HEADER)
          .ifPresent(seq -> answer.put("headers", Map.of("seq", seq)));
      if (!response.body().isEmpty()) {
        answer.put("body", parsed);
      }
      var exchange = new LinkedHashMap<String, Object>();
      exchange.put("request", request);
      exchange.put("response", answer);
      goldens.put(name + ".json", YamlUtil.dumpJsonPretty(canonical(exchange)) + "\n");
      return parsed;
    }

    void recordDocument(String name, Map<String, Object> document) {
      goldens.put(name + ".json", YamlUtil.dumpJsonPretty(canonical(document)) + "\n");
    }

    void recordFrame(String name, MessagingServerFixture.SseFrame frame) {
      var map = new LinkedHashMap<String, Object>();
      map.put("event", frame.event());
      if (frame.id() != null) {
        map.put("id", Long.parseLong(frame.id()));
      }
      map.put("data", frame.json());
      goldens.put(name + ".json", YamlUtil.dumpJsonPretty(canonical(map)) + "\n");
    }

    @SuppressWarnings("unchecked")
    private Object canonical(Object value) {
      return switch (value) {
        case String text -> rename(text);
        case Map<?, ?> map -> {
          var sorted = new TreeMap<String, Object>();
          ((Map<String, Object>) map)
              .forEach((key, item) -> sorted.put(rename(key), canonical(item)));
          yield sorted;
        }
        case List<?> list -> list.stream().map(this::canonical).toList();
        case null, default -> value;
      };
    }

    private String rename(String text) {
      var scrubbed = text.equals(realServerId) ? SERVER_ID : text;
      for (var entry : pinned.entrySet()) {
        scrubbed = scrubbed.replace(entry.getKey(), entry.getValue());
      }
      var renamed =
          UUID.matcher(scrubbed)
              .replaceAll(
                  found ->
                      uuids.computeIfAbsent(
                          found.group(),
                          id -> String.format("00000000-0000-7000-8000-%012d", uuids.size() + 1)));
      for (var entry : uuids.entrySet()) {
        renamed =
            renamed.replace(
                ComputerRules.nameOf(entry.getKey()), ComputerRules.nameOf(entry.getValue()));
      }
      renamed =
          CHECKPOINT_SNAPSHOT
              .matcher(renamed)
              .replaceAll(
                  found ->
                      snapshots.computeIfAbsent(
                          found.group(),
                          s -> String.format("cp-%s-%08x", found.group(1), snapshots.size() + 1)));
      return renamed;
    }
  }
}
