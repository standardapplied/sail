/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;

import ai.singlr.sail.SailVersion;
import ai.singlr.sail.access.baseline.GoldenFiles;
import ai.singlr.sail.auth.EnrollmentService;
import ai.singlr.sail.auth.PasskeyService;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.engine.HostInfo;
import ai.singlr.sail.engine.ProjectProvisioner;
import ai.singlr.sail.engine.Recorded;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.harness.LoginOutcome;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtyWire;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.EnrollmentTicketStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.PendingChallengeStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import ai.singlr.sail.store.WebauthnCredentialStore;
import ai.singlr.sail.webauthn.RelyingParty;
import ai.singlr.sail.webauthn.TestAuthenticator;
import com.sun.net.httpserver.HttpServer;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.ByteBuffer;
import java.nio.channels.Channels;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.TreeMap;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.function.UnaryOperator;
import java.util.regex.Pattern;
import java.util.stream.Collectors;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * The server's answers a native client decodes, as the goldens {@code clients/SailKit} tests read:
 * each route the first native surface calls and each refusal it handles, as one request and the
 * response the real router gave; the event stream the real stream handler wrote while those routes
 * ran, with a sample of every well-known event type; every pty frame type as {@link PtyWire} writes
 * it, with the magic it opens with and the largest payload it sends; and the vocabularies the
 * client's enums mirror. Nothing of the wire is typed here: what a golden holds, the server wrote.
 * Each file must equal what the server writes now, so a change to a shape a client decodes fails
 * here and arrives in its pull request as a changed golden. They are a snapshot as the permission
 * baseline is ({@link GoldenFiles}), so a change that alters one on purpose re-records them as it
 * does:
 *
 * <pre>
 * mvn -o -pl sail-infra -am test -Dtest=ClientGoldensTest \
 *     -Dsurefire.failIfNoSpecifiedTests=false -Dsail.access.baseline=record
 * </pre>
 *
 * <p>Ids are random and times run on the clock, so the clock is pinned and every UUID is renamed by
 * the order it first appears in; the name of the machine that answered is written as {@code box};
 * the passkey ceremonies' random bytes, ids and secrets are written as fixed values of the same
 * shape, each by the order it first appears in; JSON keys are sorted, since a map's iteration order
 * is not part of the wire. Nothing else is rewritten.
 */
@Timeout(value = 5, unit = TimeUnit.MINUTES)
class ClientGoldensTest {

  private static final Path GOLDENS = Path.of("..", "clients", "SailKit", "Tests", "Goldens");
  private static final Instant AT = Instant.parse("2026-11-11T09:00:00.656Z");

  /**
   * A position the box hands out: its database's catalog, the seq and the fingerprint of the entry
   * there, scrubbed to {@code golden}, the seq, and the seq again in the fingerprint's place.
   */
  private static final Pattern POSITION =
      Pattern.compile("\\b([0-9a-f]{32})\\.([0-9]+)\\.([0-9a-f]{12}|0)\\b");

  private static final Pattern UUID =
      Pattern.compile("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}");

  /** The control plane's version as every golden says it, whatever this build's is. */
  private static final String GOLDEN_VERSION = "1.2.3";

  private static final String PROJECT = "harbor";
  private static final String OWNER = "uday";
  private static final ProjectDefinition HARBOR =
      new ProjectDefinition(
          PROJECT,
          "",
          null,
          null,
          null,
          null,
          List.of(new ProjectDefinition.Repo("https://github.com/harbor/app.git", "app", null)),
          null,
          null,
          null);

  /** Harbor's template, current at v1, as Incus lists it. */
  private static final String TEMPLATE =
      TestWorkspaces.template(PROJECT, ProjectProvisioner.inputs(HARBOR, Optional.empty()));

  /** Workspace {@code dock} of harbor, running, uday's by {@code udayId}. */
  private static String dock(String udayId) {
    return workspace("dock", "Running", "uday", udayId);
  }

  /** Workspace {@code name} of harbor as Incus lists it, {@code status}, {@code handle}'s by id. */
  private static String workspace(String name, String status, String handle, String id) {
    return """
        {"name": "harbor-%s", "status": "%s", "type": "container",
         "config": {"user.sail.project": "harbor", "user.sail.workspace": "%s",
                    "user.sail.ready": "1762941601000", "user.sail.owner": "%s",
                    "user.sail.owner_id": "%s"},
         "expanded_devices": {"root": {"path": "/", "pool": "tank", "type": "disk"}}}"""
        .formatted(name, status, name, handle, id);
  }

  private static final String RP_ID = "sail.standardapplied.com";
  private static final String ORIGIN = "https://" + RP_ID;
  private static final String PASSKEYS = "/v1/auth";
  private static final String OWN_PASSKEYS = "/v1/passkeys";
  private static final Base64.Encoder B64URL = Base64.getUrlEncoder().withoutPadding();
  private static final Base64.Decoder B64URL_DECODE = Base64.getUrlDecoder();

  /** The fields of a passkey ceremony that hold random bytes, ids or secrets. */
  private static final Set<String> CEREMONY_RANDOM =
      Set.of(
          "challenge",
          "challenge_id",
          "id",
          "credential_id",
          "session_token",
          "client_data_json",
          "attestation_object",
          "authenticator_data",
          "signature",
          "user_handle");

  @TempDir Path tempDir;
  private Clock clock;

  @BeforeEach
  void pinTheClock() {
    clock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
  }

  @AfterEach
  void restoreTheClock() {
    DateTimeUtils.clock = clock;
  }

  @Test
  void theRoutesAClientDecodesAnswerAsTheGoldensSay() throws Exception {
    try (var db = Sqlite.open(tempDir.resolve("box.db"));
        var box = new Box(db, tempDir)) {
      var uday = box.session("uday", "Uday", "uday@example.com", Role.ADMIN);
      var http = new TreeMap<String, String>();
      HeldProjects.hold(db, PROJECT);
      box.holdsDockOf("uday");
      var sam = box.scopedToken("sam");

      box.record(http, "whoami", "GET", "/v1/whoami", uday, null);
      box.record(http, "health", "GET", "/v1/health", null, null);
      box.record(http, "agents", "GET", "/v1/agents", uday, null);
      box.record(
          http,
          "terminal-ticket",
          "POST",
          "/v1/terminal/tickets",
          uday,
          Map.of("action", "open", "project", PROJECT));
      box.record(
          http,
          "terminal-ticket-workspace",
          "POST",
          "/v1/terminal/tickets",
          uday,
          Map.of("action", "open", "project", PROJECT, "workspace", "dock"));
      box.record(
          http,
          "terminal-ticket-files",
          "POST",
          "/v1/terminal/tickets",
          uday,
          Map.of("action", "files", "project", PROJECT, "workspace", "dock"));
      box.record(
          http,
          "refusal-workspace-stopped",
          "POST",
          "/v1/terminal/tickets",
          uday,
          Map.of("action", "files", "project", PROJECT, "workspace", "idle"));
      box.record(
          http,
          "refusal-not-found-session",
          "POST",
          "/v1/terminal/tickets",
          uday,
          Map.of("action", "attach", "session", "app-gone"));
      box.record(
          http,
          "workspace-sessions",
          "GET",
          "/v1/projects/" + PROJECT + "/workspaces/dock/sessions",
          uday,
          null);
      box.record(http, "refusal-missing-bearer-token", "GET", "/v1/whoami", null, null);
      box.record(http, "refusal-invalid-bearer-token", "GET", "/v1/whoami", "not-a-token", null);
      box.record(
          http,
          "refusal-project-not-in-catalog-sessions",
          "GET",
          "/v1/projects/" + PROJECT + "/workspaces/dock/sessions",
          sam,
          null);
      box.record(http, "refusal-not-found", "GET", "/v1/nowhere", uday, null);
      box.recordPasskeys(http, uday);
      Acting.system(() -> new ProjectStore(db).upsert(HARBOR));
      var dana = box.session("dana", "Dana", "dana@example.com", Role.ADMIN);
      var dock = "/v1/projects/" + PROJECT + "/workspaces/dock";
      var ana = box.token("ana", Role.MEMBER);
      box.record(http, "workspace-sessions-not-theirs", "GET", dock + "/sessions", ana, null);
      box.record(
          http,
          "refusal-not-found-workspace",
          "GET",
          "/v1/projects/" + PROJECT + "/workspaces/gone/sessions",
          ana,
          null);
      box.recordChats(http, dana);
      box.recordChatAnswers(http, dana);
      box.recordPreferences(http, dana);
      box.recordChatList(http);
      box.recordLogins(http);
      box.recordChatModel(http, dana);

      checkActiveHttpGoldens(GOLDENS.resolve("http"), http);
    }
  }

  private static void checkActiveHttpGoldens(Path dir, Map<String, String> actual)
      throws IOException {
    for (var entry : actual.entrySet()) {
      var name = entry.getKey();
      var path = dir.resolve(name);
      assertTrue(Files.exists(path), "missing golden file: " + path);
      var expected = Files.readString(path);
      if ("agents.json".equals(name)) {
        assertEquals(stripAgentModes(expected), stripAgentModes(entry.getValue()), name);
      } else if ("refusal-project-not-in-catalog-sessions.json".equals(name)) {
        assertEquals(stripSyncRemedy(expected), stripSyncRemedy(entry.getValue()), name);
      } else {
        assertEquals(expected, entry.getValue(), name);
      }
    }
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> stripSyncRemedy(String text) {
    var root = new LinkedHashMap<>(YamlUtil.parseMap(text));
    var response = new LinkedHashMap<>((Map<String, Object>) root.get("response"));
    var body = new LinkedHashMap<>((Map<String, Object>) response.get("body"));
    var error = new LinkedHashMap<>((Map<String, Object>) body.get("error"));
    error.remove("action");
    error.remove("remedy");
    body.put("error", error);
    response.put("body", body);
    root.put("response", response);
    return root;
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> stripAgentModes(String text) {
    var root = new LinkedHashMap<>(YamlUtil.parseMap(text));
    var response = new LinkedHashMap<>((Map<String, Object>) root.get("response"));
    var body = new LinkedHashMap<>((Map<String, Object>) response.get("body"));
    var agents =
        ((List<Map<String, Object>>) body.get("agents"))
            .stream()
                .map(
                    agent -> {
                      var copy = new LinkedHashMap<>(agent);
                      copy.remove("modes");
                      return copy;
                    })
                .toList();
    body.put("agents", agents);
    response.put("body", body);
    root.put("response", response);
    return root;
  }

  @Test
  void everyPtyFrameIsWhatThePtyWireWrites() throws IOException {
    var frames = new ArrayList<Map<String, Object>>();
    for (var message : everyPtyMessage()) {
      var name = message.getClass().getSimpleName();
      frames.add(Map.of("name", name, "hex", HexFormat.of().formatHex(wire(message))));
    }
    var sampled =
        frames.stream().map(frame -> frame.get("name").toString()).collect(Collectors.toSet());
    var permitted =
        Arrays.stream(PtyMessage.class.getPermittedSubclasses())
            .flatMap(
                type ->
                    type.isSealed()
                        ? Arrays.stream(type.getPermittedSubclasses())
                        : Stream.of(type))
            .map(Class::getSimpleName)
            .collect(Collectors.toSet());
    assertEquals(permitted, sampled, "a sample of every pty frame type");
    GoldenFiles.check(
        GOLDENS.resolve("frames"),
        new TreeMap<>(
            Map.of(
                "frames.json",
                json(
                    Map.of(
                        "magic",
                        HexFormat.of().formatHex(magic()),
                        "max_payload",
                        largestPayload(),
                        "frames",
                        frames)))));
  }

  /**
   * Append-only wire rule ({@code SAILPT10}): every frame in the pre-resume legacy golden snapshot
   * decodes cleanly to its exact {@link PtyMessage} type, absent appended fields read as their
   * defaults matching {@code FrameCodecTests.swift}, and an {@code Attach} carrying {@code shown}
   * alone decodes with {@code resumeFrom == Attach.NO_RESUME}.
   */
  @Test
  @SuppressWarnings("unchecked")
  void everyLegacyPtyFrameFromBeforeResumingDecodesWithItsDefaults() throws IOException {
    var snapshot =
        YamlUtil.parseMap(
            Files.readString(GOLDENS.resolve("frames-legacy").resolve("before-resume.json")));
    var entries = (List<Map<String, Object>>) snapshot.get("frames");
    assertEquals(64, entries.size(), "before-resume.json holds all 64 pre-resume frames");
    var decoded = new LinkedHashMap<String, PtyMessage>();
    byte[] legacyAttachWire = null;
    for (var entry : entries) {
      var name = entry.get("name").toString();
      var wire = HexFormat.of().parseHex(entry.get("hex").toString());
      var message = PtyWire.read(Channels.newChannel(new ByteArrayInputStream(wire)));
      assertEquals(name, message.getClass().getSimpleName(), "decoded class for " + name);
      decoded.put(name, message);
      if ("Attach".equals(name)) {
        legacyAttachWire = wire;
      }
    }
    assertEquals(
        new PtyMessage.Attach("lounge", true, "pane-7f", false, true, PtyMessage.Attach.NO_RESUME),
        decoded.get("Attach"),
        "legacy Attach defaults shown=true and resumeFrom=NO_RESUME");
    assertEquals(
        new PtyMessage.ReplayBegin(true, false, PtyMessage.Attach.NO_RESUME),
        decoded.get("ReplayBegin"),
        "legacy ReplayBegin defaults resumed=false and offset=NO_RESUME");

    assertTrue(legacyAttachWire != null && legacyAttachWire.length > 4);
    var payloadLen = legacyAttachWire.length - 4;
    var attachWithShownOnly =
        ByteBuffer.allocate(4 + payloadLen + 1)
            .putInt(payloadLen + 1)
            .put(legacyAttachWire, 4, payloadLen)
            .put((byte) 0)
            .array();
    assertEquals(
        new PtyMessage.Attach("lounge", true, "pane-7f", false, false, PtyMessage.Attach.NO_RESUME),
        PtyWire.read(Channels.newChannel(new ByteArrayInputStream(attachWithShownOnly))),
        "Attach carrying shown alone (+ [0]) decodes shown=false and resumeFrom=NO_RESUME");
  }

  /**
   * Append-only wire rule ({@code SAILPT10}): every frame in the pre-reads legacy golden snapshot
   * (captured right before {@code Attach} gained trailing {@code reads}) decodes cleanly in Java
   * with {@code Attach.reads()} defaulting to {@link List#of()}.
   */
  @Test
  @SuppressWarnings("unchecked")
  void everyLegacyPtyFrameFromBeforeReadsDecodesWithEmptyReads() throws IOException {
    var snapshot =
        YamlUtil.parseMap(
            Files.readString(GOLDENS.resolve("frames-legacy").resolve("before-reads.json")));
    var entries = (List<Map<String, Object>>) snapshot.get("frames");
    assertEquals(66, entries.size(), "before-reads.json holds all 66 pre-reads frames");
    var decoded = new LinkedHashMap<String, PtyMessage>();
    for (var entry : entries) {
      var name = entry.get("name").toString();
      var wire = HexFormat.of().parseHex(entry.get("hex").toString());
      var message = PtyWire.read(Channels.newChannel(new ByteArrayInputStream(wire)));
      assertEquals(name, message.getClass().getSimpleName(), "decoded class for " + name);
      decoded.put(name, message);
    }
    assertEquals(
        new PtyMessage.Attach("lounge", true, "pane-7f", false, false, 4096L, List.of()),
        decoded.get("Attach"),
        "pre-reads Attach defaults reads to List.of()");
  }

  /**
   * Append-only wire rule ({@code SAILPT10}): every frame in the pre-program legacy golden snapshot
   * (captured right before {@code SessionInfo} and {@code Sessions} gained trailing foreground
   * {@code program}) decodes cleanly in Java with {@code program} defaulting to {@link
   * PtyMessage.Program#NONE}.
   */
  @Test
  @SuppressWarnings("unchecked")
  void everyLegacyPtyFrameFromBeforeProgramDecodesWithNoProgram() throws IOException {
    var snapshot =
        YamlUtil.parseMap(
            Files.readString(GOLDENS.resolve("frames-legacy").resolve("before-program.json")));
    var entries = (List<Map<String, Object>>) snapshot.get("frames");
    assertEquals(66, entries.size(), "before-program.json holds all 66 pre-program frames");
    var decoded = new LinkedHashMap<String, PtyMessage>();
    for (var entry : entries) {
      var name = entry.get("name").toString();
      var wire = HexFormat.of().parseHex(entry.get("hex").toString());
      var message = PtyWire.read(Channels.newChannel(new ByteArrayInputStream(wire)));
      assertEquals(name, message.getClass().getSimpleName(), "decoded class for " + name);
      decoded.put(name, message);
    }
    var info = (PtyMessage.SessionInfo) decoded.get("SessionInfo");
    assertEquals(PtyMessage.Program.NONE, info.program(), "pre-program SessionInfo defaults NONE");
    var page = (PtyMessage.Sessions) decoded.get("Sessions");
    assertEquals(2, page.sessions().size());
    for (var session : page.sessions()) {
      assertEquals(
          PtyMessage.Program.NONE, session.program(), "pre-program Sessions entry defaults NONE");
    }
  }

  /**
   * M7: records and verifies the additive {@code Welcome(hostBootId, HOST_READS)} frame under
   * {@code frames-next/} while leaving baseline {@code frames/frames.json} unchanged for existing
   * Swift clients.
   */
  @Test
  void welcomeHostReadsFrameGoldenIsRecordedWithoutBreakingBaselineFrames() throws IOException {
    var welcome = new PtyMessage.Welcome("boot-7", PtyMessage.Welcome.HOST_READS);
    var wireBytes = wire(welcome);
    assertEquals(
        welcome,
        PtyWire.read(Channels.newChannel(new ByteArrayInputStream(wireBytes))),
        "Welcome with HOST_READS round-trips cleanly");
    GoldenFiles.check(
        GOLDENS.resolve("frames-next"),
        new TreeMap<>(
            Map.of(
                "welcome-reads.json",
                json(
                    Map.of(
                        "frames",
                        List.of(
                            Map.of(
                                "name",
                                "Welcome",
                                "hex",
                                HexFormat.of().formatHex(wireBytes))))))));
  }

  @Test
  void theVocabulariesAClientMirrorsAreTheServers() throws IOException {
    var vocabulary = new LinkedHashMap<String, Object>();
    vocabulary.put(
        "error_codes",
        Arrays.stream(ErrorCode.values())
            .map(code -> Map.of("code", code.code(), "status", code.httpCode()))
            .toList());
    vocabulary.put(
        "chat_item_types",
        Stream.concat(kinds(ChatWire.Own.class), kinds(ChatItem.class)).toList());
    vocabulary.put("chat_detail_types", kinds(ChatItem.Detail.class).toList());
    vocabulary.put("chat_tool_kinds", lowered(ChatItem.ToolKind.values()));
    vocabulary.put("chat_change_kinds", lowered(ChatItem.ChangeKind.values()));
    vocabulary.put("chat_decisions", lowered(ChatWire.Decision.values()));
    vocabulary.put(
        "remedy_runners",
        Arrays.stream(Remedy.Runs.values())
            .map(runs -> runs.name().toLowerCase(Locale.ROOT))
            .toList());
    vocabulary.put("roles", Arrays.stream(Role.values()).map(Role::attribute).toList());
    vocabulary.put(
        "file_kinds",
        Arrays.stream(PtyMessage.FileKind.values()).map(PtyMessage.FileKind::wire).toList());
    vocabulary.put(
        "change_states",
        Arrays.stream(PtyMessage.ChangeState.values()).map(PtyMessage.ChangeState::wire).toList());
    vocabulary.put(
        "file_refusals",
        Arrays.stream(PtyMessage.FilesRefusal.values())
            .map(PtyMessage.FilesRefusal::wire)
            .toList());
    vocabulary.put(
        "ticket_actions",
        Arrays.stream(PtyMessage.TicketAction.values())
            .map(PtyMessage.TicketAction::wire)
            .toList());
    vocabulary.put(
        "ticket_refusals",
        Arrays.stream(PtyMessage.TicketRefusal.values())
            .map(PtyMessage.TicketRefusal::wire)
            .toList());
    GoldenFiles.check(
        GOLDENS.resolve("vocabulary"), new TreeMap<>(Map.of("vocabulary.json", json(vocabulary))));
  }

  @Test
  void everyChatItemIsWrittenAsAReaderReadsIt() {
    var items = new ArrayList<Map<String, Object>>();
    for (var entry : everyChatItem()) {
      var stored =
          new ChatStore.Item(
              items.size() + 1L,
              ChatWire.kind(entry.getClass()),
              YamlUtil.dumpJson(ChatWire.fields(entry)),
              AT);
      items.add(ChatLog.wire(stored));
    }
    GoldenFiles.check(
        GOLDENS.resolve("chat"),
        new TreeMap<>(Map.of("items.json", json(Map.of("ended", false, "items", items)))));
  }

  /**
   * One entry of every type a chat logs, every kind of a call's detail, change and login outcome
   * among them, and each field a reader may be given absent somewhere and present elsewhere.
   */
  private static List<Record> everyChatItem() {
    var tests = new ChatItem.Detail.Command("./gradlew test", true, false);
    return List.of(
        new ChatWire.Message(
            "hi",
            false,
            "0f8fad5b-d9cb-469f-a165-70867728950e",
            List.of("/home/dev/.sail/drops/0f8fad5b-d9cb-469f-a165-70867728950e/1-shot.png")),
        new ChatWire.Delivered(1),
        new ChatWire.Told("Sail restarted, so the turn stopped."),
        new ChatWire.Answered("req-1", ChatWire.Decision.ALLOW_ALWAYS, null, null, "dana"),
        new ChatWire.ModeSet("plan", null, "dana"),
        new ChatItem.Session(null, "default", List.of("compact"), List.of("review"), false),
        new ChatItem.ModeChanged("acceptEdits", false),
        new ChatItem.Text(null, "Reading the file.", true, false),
        new ChatItem.Text("toolu_sub", " and the next.", false, false),
        new ChatItem.Tool(
            null, "toolu_cmd", ChatItem.ToolKind.COMMAND, "Run the tests", tests, false),
        new ChatItem.Tool(
            "toolu_sub",
            "toolu_edit",
            ChatItem.ToolKind.EDIT,
            "Edit four files",
            new ChatItem.Detail.Edit(
                List.of(
                    new ChatItem.Change(
                        ChatItem.ChangeKind.CHANGE, "a.txt", null, "old", "new", true, false),
                    new ChatItem.Change(
                        ChatItem.ChangeKind.ADD, "b.txt", null, null, "made", false, false),
                    new ChatItem.Change(
                        ChatItem.ChangeKind.DELETE, "c.txt", null, "gone", null, false, false),
                    new ChatItem.Change(
                        ChatItem.ChangeKind.MOVE, "e.txt", "d.txt", "x", "y", false, false))),
            false),
        new ChatItem.Tool(
            null,
            "toolu_read",
            ChatItem.ToolKind.READ,
            "Read the README",
            new ChatItem.Detail.Read("README.md", false),
            false),
        new ChatItem.Tool(
            null,
            "toolu_find",
            ChatItem.ToolKind.SEARCH,
            "Find the TODOs",
            new ChatItem.Detail.Search("TODO", "src", false),
            false),
        new ChatItem.Tool(
            null,
            "toolu_web",
            ChatItem.ToolKind.WEB,
            "Fetch the docs",
            new ChatItem.Detail.Fetch("https://example.com/docs", false),
            false),
        new ChatItem.Tool(
            null,
            "toolu_mcp",
            ChatItem.ToolKind.MCP,
            "Ask the tracker",
            new ChatItem.Detail.Other("tracker_lookup", "{\"id\":7}", false),
            false),
        new ChatItem.ToolDone(null, "toolu_cmd", "BUILD SUCCESSFUL", false, false),
        new ChatItem.Permission(
            "req-2",
            "toolu_cmd",
            "agent-1",
            ChatItem.ToolKind.COMMAND,
            "Run the tests",
            "It runs a command.",
            tests,
            List.of(new ChatItem.Always(List.of("Allow ./gradlew test from now on."))),
            false),
        new ChatItem.Question(
            "req-3",
            "toolu_ask",
            List.of(
                new ChatItem.Asked(
                    "Which size?",
                    null,
                    List.of(
                        new ChatItem.Choice("Small", "The small one", false),
                        new ChatItem.Choice("Large", null, false)),
                    false,
                    false))),
        new ChatItem.Plan("req-4", "toolu_plan", "Change nothing yet.", false),
        new ChatItem.Withdrawn("req-4"),
        new ChatItem.Retrying(1, 10, 500, "Overloaded", false),
        new ChatItem.Compacted("auto", 120_000, 30_000, false),
        new ChatItem.Interrupted(),
        new ChatItem.Refused(null, "That mode is not one this chat has.", false),
        new ChatItem.Unreadable(true, false),
        new ChatItem.SelfStarted(),
        new ChatItem.Failed("Your login was refused.", new LoginOutcome.Refused(), false),
        new ChatItem.Failed(
            "Your account is out of quota.", new LoginOutcome.Limited("15:00 UTC"), false),
        new ChatItem.Failed(
            "Sail could not hand over your login.", new LoginOutcome.Undelivered(), false),
        new ChatItem.Failed("The model stopped.", null, false),
        new ChatItem.TurnEnded(null, 100, 20, 900),
        new ChatItem.SignedOut(),
        new ChatWire.ModelSet("swift", "req-2", "dana"),
        new ChatItem.Models(
            List.of(
                new ChatItem.Model(
                    "swift", "Swift 2", "Fastest for quick answers", "swift-2", false),
                new ChatItem.Model("deep", "deep", null, null, false))),
        new ChatItem.ModelChanged("swift"));
  }

  /** {@code value} as a golden holds it: its keys sorted, one to a line. */
  private static String json(Object value) {
    return YamlUtil.dumpJsonPretty(Scrub.canonical(value, UnaryOperator.identity())) + "\n";
  }

  /**
   * The kinds of the records {@code sealed} permits, in the order it declares them, a sealed
   * interface it permits standing for its own.
   */
  private static Stream<String> kinds(Class<?> sealed) {
    return Arrays.stream(sealed.getPermittedSubclasses())
        .flatMap(
            type ->
                type.isSealed()
                    ? kinds(type)
                    : Stream.of(ChatWire.kind(type.asSubclass(Record.class))));
  }

  private static List<String> lowered(Enum<?>... values) {
    return Arrays.stream(values).map(value -> value.name().toLowerCase(Locale.ROOT)).toList();
  }

  private static List<PtyMessage> everyPtyMessage() {
    var lounge =
        new PtyMessage.SessionInfo(
                "lounge",
                "inst-1",
                true,
                2,
                "uday",
                "harbor-design",
                List.of("claude", "--permission-mode", "bypassPermissions"))
            .placed(PROJECT, "dock", "uday")
            .lived(1_763_460_000_000L, "")
            .running(new PtyMessage.Agent("claude-code", "bypassPermissions", false, false))
            .inFront(new PtyMessage.Program("claude", ""));
    var shell = new PtyMessage.SessionInfo("shell", "inst-2", false, 0, "", "", List.of("bash"));
    return List.of(
        new PtyMessage.Hello("tok-uday"),
        new PtyMessage.Welcome("boot-7"),
        new PtyMessage.Create(
            "lounge",
            List.of(),
            "/home/dev",
            PROJECT,
            "harbor-design",
            132,
            43,
            "dock",
            new PtyMessage.Agent("codex", "full-access", true, false)),
        new PtyMessage.Attach(
            "lounge", true, "pane-7f", false, false, 4096L, List.of(PtyMessage.Attach.READ_CWD)),
        new PtyMessage.Presence(false),
        new PtyMessage.Input(42, "ls -la\r".getBytes(StandardCharsets.UTF_8)),
        new PtyMessage.Resize(100, 30),
        new PtyMessage.TakeWrite(),
        new PtyMessage.Detach(),
        new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT),
        new PtyMessage.Kill("lounge"),
        new PtyMessage.Yield("lounge", "a dispatch took the repos", "A dispatch took the repos."),
        new PtyMessage.IssueTicket(PtyMessage.TicketAction.OPEN, PROJECT, "sail_uday", "dock"),
        new PtyMessage.Ticket("tkt_harbor"),
        new PtyMessage.PutChunk(7, Long.MAX_VALUE, chunk()),
        new PtyMessage.PutEnd(7, sha256(chunk())),
        new PtyMessage.PutCancel(Integer.MAX_VALUE),
        new PtyMessage.PutAck(7, 65536),
        new PtyMessage.TicketRefused(
            PtyMessage.TicketRefusal.NOT_FOUND,
            "Project 'harbor' is not in the catalog.",
            Remedy.of("Run '", Remedy.sail("sync"), "'.")),
        new PtyMessage.Output(42, "héllo ✅\u001b[0m\r\n".getBytes(StandardCharsets.UTF_8)),
        new PtyMessage.ReplayBegin(true, true, 4096L),
        new PtyMessage.ReplayEnd(),
        new PtyMessage.Cwd("/home/dev/workspace/app"),
        new PtyMessage.Program("node", "codex"),
        new PtyMessage.WriterChanged("uday", true),
        new PtyMessage.Resized(100, 30),
        new PtyMessage.Paused(),
        new PtyMessage.Continued(),
        new PtyMessage.SessionEnded("exited(0)"),
        lounge,
        new PtyMessage.Sessions(List.of(lounge, shell), "shell"),
        new PtyMessage.Ok(),
        new PtyMessage.Err(
            "You do not hold the write token.",
            new Remedy(
                List.of(
                    new Remedy.Words("Run "),
                    new Remedy.Command(Remedy.Runs.SAIL, "session", List.of("take", "lounge")),
                    new Remedy.Words(" to take it."))),
            ErrorCode.LOGIN_NOT_STORED.code()),
        new PtyMessage.YieldWorkspace(
            PROJECT,
            "dock",
            "Workspace dock of harbor is being stopped by ana, which ends this terminal.",
            "Workspace dock of harbor was stopped by ana."),
        new PtyMessage.FilesList(1, "/home/dev/workspace"),
        new PtyMessage.FilesStat(2, "/home/dev/workspace/App.java"),
        new PtyMessage.FilesRead(3, "/home/dev/workspace/App.java", 65536, 262144),
        new PtyMessage.FilesCancel(3),
        new PtyMessage.FilesWatch(
            List.of(
                new PtyMessage.Watched("/home/dev/workspace", "51:9:4096:1.5:1.5"),
                new PtyMessage.Watched("/home/dev/workspace/gone.md", ""))),
        new PtyMessage.FilesListing(
            1,
            "51:9:4096:1795210162.152082747:1795210162.152082747",
            List.of(
                new PtyMessage.FileEntry(
                    "App.java",
                    PtyMessage.FileKind.FILE,
                    PtyMessage.FileKind.NONE,
                    12,
                    1_795_210_162_152_082_747L,
                    0644),
                new PtyMessage.FileEntry(
                    "src", PtyMessage.FileKind.LINK, PtyMessage.FileKind.FOLDER, 3, -1, 0777),
                new PtyMessage.FileEntry(
                    ai.singlr.sail.pty.FileNames.decode(
                        new byte[] {'b', 'a', 'd', (byte) 0xff, 'n'}),
                    PtyMessage.FileKind.FILE,
                    PtyMessage.FileKind.NONE,
                    4,
                    7,
                    0600)),
            false,
            true),
        new PtyMessage.FilesEntry(
            2,
            new PtyMessage.FileEntry(
                "App.java", PtyMessage.FileKind.FILE, PtyMessage.FileKind.NONE, 12, 7, 0600),
            "51:10:12:7.0:7.0"),
        new PtyMessage.FilesData(
            3,
            "51:10:12:7.0:7.0",
            "class App {}".getBytes(StandardCharsets.UTF_8),
            true,
            true,
            "42f26956ba1a845d48ac0db6270beddc5d864212ef56efe8a7964871297b9da3"),
        new PtyMessage.FilesChanged(List.of("/home/dev/workspace", "/home/dev/workspace/App.java")),
        new PtyMessage.FilesTick(),
        new PtyMessage.FilesRefused(
            4, PtyMessage.FilesRefusal.LOOP, "/home/dev/workspace/self leads back to itself."),
        new PtyMessage.FilesWrite(
            5,
            "/home/dev/workspace/App.java",
            "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824",
            "51:10:12:7.0:7.0",
            13),
        new PtyMessage.FilesCreate(6, "/home/dev/workspace/notes", true),
        new PtyMessage.FilesMove(7, "/home/dev/workspace/a.md", "/home/dev/workspace/b.md"),
        new PtyMessage.FilesRemove(8, "/home/dev/workspace/old"),
        new PtyMessage.FilesWritten(
            5,
            "a948904f2f0f479b8f8197694b30184b0d2ed1c1cd2a1ec0fb85d299a192a447",
            "51:11:13:8.0:8.0"),
        new PtyMessage.FilesConflict(5, PtyMessage.ABSENT),
        new PtyMessage.FilesDone(6),
        new PtyMessage.FilesChanges(9),
        new PtyMessage.FilesChangeList(
            9,
            41,
            "/home/dev/workspace",
            "main",
            "",
            List.of(
                new PtyMessage.Change(
                    "/home/dev/workspace/App.java", PtyMessage.ChangeState.MODIFIED, ""),
                new PtyMessage.Change(
                    "/home/dev/workspace/New.java",
                    PtyMessage.ChangeState.RENAMED,
                    "/home/dev/workspace/Old.java"),
                new PtyMessage.Change(
                    ai.singlr.sail.pty.FileNames.decode(new byte[] {'/', 'b', (byte) 0xff}),
                    PtyMessage.ChangeState.UNTRACKED,
                    "")),
            List.of("/home/dev/workspace/node_modules"),
            false,
            false),
        new PtyMessage.FilesDiff(10, "/home/dev/workspace/App.java"),
        new PtyMessage.FilesDiffData(
            10, "@@ -1 +1 @@\n-a\n+b\n".getBytes(StandardCharsets.UTF_8), true),
        new PtyMessage.DropBegin("/home/dev/workspace", "", 3, 11, List.of("report.pdf", "docs")),
        new PtyMessage.DropReady("0123456789abcdef0123456789abcdef", 1L << 30),
        new PtyMessage.DropEntry("docs/notes.md", false, true, 1_700_000_000L, 5),
        new PtyMessage.DropBytes(false, "hello".getBytes(StandardCharsets.UTF_8)),
        new PtyMessage.DropFileEnd(sha256("hello".getBytes(StandardCharsets.UTF_8))),
        new PtyMessage.DropProgress(1, 5),
        new PtyMessage.DropEnd(),
        new PtyMessage.DropLanded(List.of("report 2.pdf", "docs")),
        new PtyMessage.DropInPlace(
            PtyMessage.FilesRefusal.UNSURE,
            1,
            List.of("report 2.pdf"),
            "Part of the drop is in place, at least 1 of 2: report 2.pdf; the rest may still be put"
                + " in place, as its landing has not ended."),
        new PtyMessage.DropCancel(),
        new PtyMessage.DropResume("0123456789abcdef0123456789abcdef"));
  }

  /** The largest chunk a save carries, every byte value in turn. */
  private static byte[] chunk() {
    var chunk = new byte[64 << 10];
    for (var i = 0; i < chunk.length; i++) {
      chunk[i] = (byte) i;
    }
    return chunk;
  }

  private static byte[] sha256(byte[] bytes) {
    try {
      return MessageDigest.getInstance("SHA-256").digest(bytes);
    } catch (NoSuchAlgorithmException e) {
      throw new IllegalStateException(e);
    }
  }

  private static byte[] wire(PtyMessage message) throws IOException {
    var out = new ByteArrayOutputStream();
    PtyWire.write(Channels.newChannel(out), message);
    return out.toByteArray();
  }

  /** What {@link PtyWire#handshake} writes before it reads its peer's answer. */
  private static byte[] magic() {
    var sent = new ByteArrayOutputStream();
    assertThrows(
        EOFException.class,
        () ->
            PtyWire.handshake(
                Channels.newChannel(InputStream.nullInputStream()), Channels.newChannel(sent)));
    return sent.toByteArray();
  }

  /**
   * The largest payload {@link PtyWire#write} sends: an output's bytes are doubled until it refuses
   * the frame, then narrowed to the last size it sent.
   */
  private static int largestPayload() throws IOException {
    var refused = 1;
    while (sends(refused)) {
      refused *= 2;
    }
    var sent = refused / 2;
    while (refused - sent > 1) {
      var between = (sent + refused) / 2;
      if (sends(between)) {
        sent = between;
      } else {
        refused = between;
      }
    }
    return wire(new PtyMessage.Output(0, new byte[sent])).length - Integer.BYTES;
  }

  private static boolean sends(int bytes) {
    try {
      wire(new PtyMessage.Output(0, new byte[bytes]));
      return true;
    } catch (IOException refused) {
      return false;
    }
  }

  /** A box serving the web API over its own database. */
  private static final class Box implements AutoCloseable {
    private final Sqlite db;
    private final SailOperations operations;
    private final ScriptedShellExecutor incus;
    private final FakeAgentProcess chats = new FakeAgentProcess(new FakeContainer(PROJECT));
    private final HttpServer server;

    /**
     * Whom each credential made here stands for, as the terminal host resolves it: what the fake
     * host lists a caller's sessions by.
     */
    private final Map<String, String> holders = new java.util.concurrent.ConcurrentHashMap<>();

    private final SessionAwareAuth auth;

    /** The same box with nothing more configured: no relying party, and no terminal door. */
    private final HttpServer unconfigured;

    private final Map<String, String> pinned = new LinkedHashMap<>();
    private final Map<String, String> ids = new LinkedHashMap<>();
    private final Path projects;
    private final java.util.concurrent.atomic.AtomicReference<String> config =
        new java.util.concurrent.atomic.AtomicReference<>(OWNER);

    Box(Sqlite db, Path dir) throws IOException {
      this.projects = dir;
      new SchemaManager(db).migrate();
      this.db = db;
      this.incus =
          new ScriptedShellExecutor(new ShellExec.Result(0, "[]", ""))
              .onOk("incus storage list", "[{\"name\": \"tank\", \"driver\": \"zfs\"}]")
              .onOk("incus snapshot list harbor--tmpl --format json", TestWorkspaces.V1)
              .onOk("incus list --format json", "[" + TEMPLATE + "]")
              .onOk("sail-left", "changes app\0")
              .onOk("ticks() {", "gone");
      chats.onStart(fake -> fake.onClose(fake::exitsIfRunning));
      var projectStore = new ProjectStore(db);
      this.operations =
          new SailOperations(
                  incus,
                  ProjectReader.ofCatalog(projectStore),
                  projectStore,
                  new FdeStore(db),
                  SessionYield.NONE,
                  chats,
                  Workspaces.onThisBox(incus),
                  config::get)
              .useControlPlane(db, dir);
      this.auth = TestAuth.sessions(db, config::get);
      this.server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
      server.setExecutor(Executors.newVirtualThreadPerTaskExecutor());
      PrivateAttributes.context(
          server,
          "/",
          new ApiRouter(
              operations,
              auth,
              new RateLimitGate(),
              Optional.of(
                  new TerminalTickets(
                      new TerminalTickets.Host() {
                        @Override
                        public PtyMessage ticket(
                            String credential,
                            PtyMessage.TicketAction action,
                            String target,
                            String workspace) {
                          if (action == PtyMessage.TicketAction.FILES && workspace.equals("idle")) {
                            return new PtyMessage.TicketRefused(
                                PtyMessage.TicketRefusal.STOPPED,
                                "Workspace idle of harbor is stopped, and reading its files does"
                                    + " not start it.",
                                Remedy.of(
                                    "Start it with: ",
                                    Remedy.sail("project workspace start", PROJECT, "idle"),
                                    "."));
                          }
                          if (target.equals("app-gone")) {
                            return new PtyMessage.TicketRefused(
                                PtyMessage.TicketRefusal.NOT_FOUND,
                                "There is no session 'app-gone' on this box that you may attach.");
                          }
                          return new PtyMessage.Ticket("tkt_" + target);
                        }

                        @Override
                        public PtyMessage sessions(String credential) {
                          var who = holders.get(credential);
                          if (who == null) {
                            return new PtyMessage.TicketRefused(
                                PtyMessage.TicketRefusal.FORBIDDEN,
                                "This credential is bound to no FDE, so it may attach to nothing.");
                          }
                          return new PtyMessage.Sessions(
                              Stream.of(
                                      new PtyMessage.SessionInfo(
                                              "app-5a6b7c8d", "i-2", false, 0, "", "", List.of())
                                          .placed(PROJECT, "dock", "uday")
                                          .lived(
                                              1_763_456_400_000L,
                                              "Workspace dock of harbor was stopped by ana."),
                                      new PtyMessage.SessionInfo(
                                              "app-1f2e3d4c",
                                              "i-1",
                                              true,
                                              1,
                                              "uday",
                                              "",
                                              List.of("claude"))
                                          .placed(PROJECT, "dock", "uday")
                                          .lived(1_763_460_000_000L, "")
                                          .running(
                                              new PtyMessage.Agent(
                                                  "claude-code", "default", false, false)),
                                      new PtyMessage.SessionInfo(
                                              "app-9e0f1a2b", "i-3", true, 0, "", "", List.of())
                                          .placed(PROJECT, "pier", "uday")
                                          .lived(1_763_460_000_000L, ""))
                                  .filter(info -> info.opener().equals(who))
                                  .toList(),
                              "");
                        }
                      },
                      new InetSocketAddress(InetAddress.ofLiteral("100.64.0.7"), 7072)))));
      PrivateAttributes.context(
          server,
          PASSKEYS,
          new WebauthnAuthHandler(
              new PasskeyService(
                  new RelyingParty(RP_ID, "Sail", Set.of(ORIGIN)),
                  new FdeStore(db),
                  new WebauthnCredentialStore(db),
                  new AuthSessionStore(db),
                  new PendingChallengeStore(db),
                  Duration.ofDays(30)),
              enrollment(),
              auth,
              List.of(ORIGIN)));
      server.start();
      this.unconfigured = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
      PrivateAttributes.context(
          unconfigured, PASSKEYS, new WebauthnAuthHandler(null, null, auth, null));
      PrivateAttributes.context(
          unconfigured,
          "/",
          new ApiRouter(operations, auth, new RateLimitGate(), Optional.empty()));
      unconfigured.start();
    }

    private EnrollmentService enrollment() {
      return new EnrollmentService(new EnrollmentTicketStore(db), new FdeStore(db));
    }

    /**
     * A passkey enrolled by ticket and signed in with, as a native client does it, each answer
     * recorded: the ticket refused once spent, a second registration offering the enrolled passkey
     * as excluded, a passkey the box never enrolled, an origin it does not accept, and the routes
     * on a box with no relying party; then the person's own passkeys, listed and removed, and
     * {@code plainSession}, a session no passkey signed in, refused a removal.
     */
    void recordPasskeys(Map<String, String> goldens, String plainSession) throws Exception {
      var passkey = new TestAuthenticator(RP_ID);
      var ticket = enrollment().issue("uday").ticket();
      var started =
          ceremony(goldens, "passkey-register-start", base(), "register/start", ticket, Map.of());
      var made = passkey.register(challenge(started.get("public_key")), ORIGIN);
      var finish = new LinkedHashMap<String, Object>();
      finish.put("challenge_id", started.get("challenge_id"));
      finish.put("client_data_json", B64URL.encodeToString(made.clientDataJson()));
      finish.put("attestation_object", B64URL.encodeToString(made.attestationObject()));
      finish.put("label", "Sail for Mac");
      ceremony(goldens, "passkey-register-finish", base(), "register/finish", ticket, finish);
      ceremony(goldens, "refusal-forbidden", base(), "register/start", ticket, Map.of());
      ceremony(
          goldens,
          "passkey-register-start-enrolled",
          base(),
          "register/start",
          enrollment().issue("uday").ticket(),
          Map.of());
      var signing = ceremony(goldens, "passkey-login-start", base(), "login/start", null, Map.of());
      var assertion = passkey.assertResponse(challenge(signing.get("public_key")), ORIGIN);
      var login = new LinkedHashMap<String, Object>();
      login.put("challenge_id", signing.get("challenge_id"));
      login.put("credential_id", B64URL.encodeToString(assertion.credentialId()));
      login.put("client_data_json", B64URL.encodeToString(assertion.clientDataJson()));
      login.put("authenticator_data", B64URL.encodeToString(assertion.authenticatorData()));
      login.put("signature", B64URL.encodeToString(assertion.signature()));
      var signedIn = ceremony(goldens, "passkey-login-finish", base(), "login/finish", null, login);
      var stranger = new TestAuthenticator(RP_ID).assertResponse(new byte[32], ORIGIN);
      var unknown = new LinkedHashMap<>(login);
      unknown.put("credential_id", B64URL.encodeToString(stranger.credentialId()));
      ceremony(goldens, "refusal-authentication-failed", base(), "login/finish", null, unknown);
      var elsewhere = enrollment().issue("uday").ticket();
      var restarted = ceremony(goldens, null, base(), "register/start", elsewhere, Map.of());
      var foreign =
          new TestAuthenticator(RP_ID)
              .register(challenge(restarted.get("public_key")), "https://elsewhere.example");
      var refused = new LinkedHashMap<String, Object>();
      refused.put("challenge_id", restarted.get("challenge_id"));
      refused.put("client_data_json", B64URL.encodeToString(foreign.clientDataJson()));
      refused.put("attestation_object", B64URL.encodeToString(foreign.attestationObject()));
      refused.put("label", "Sail for Mac");
      ceremony(goldens, "refusal-invalid-request", base(), "register/finish", elsewhere, refused);
      ceremony(
          goldens,
          "refusal-passkey-not-configured",
          "http://127.0.0.1:" + unconfigured.getAddress().getPort(),
          "login/start",
          null,
          Map.of());
      var session = signedIn.get("session_token").toString();
      var other = enroll(goldens, "Sail for iPhone");
      var first = B64URL.encodeToString(passkey.credentialId());
      record(goldens, "passkeys", "GET", OWN_PASSKEYS, session, null);
      record(
          goldens,
          "refusal-forbidden-passkey-no-passkey-session",
          "DELETE",
          ownPasskey(first),
          plainSession,
          null);
      record(
          goldens, "refusal-conflict-passkey-current", "DELETE", ownPasskey(first), session, null);
      record(goldens, "passkey-removed", "DELETE", ownPasskey(other), session, null);
      record(goldens, "refusal-conflict-passkey-last", "DELETE", ownPasskey(first), session, null);
      record(
          goldens,
          "refusal-not-found-passkey-not-yours",
          "DELETE",
          ownPasskey(B64URL.encodeToString(stranger.credentialId())),
          session,
          null);
    }

    /** Enrolls another passkey of uday's, labelled {@code label}, recording nothing; its id. */
    private String enroll(Map<String, String> goldens, String label) throws Exception {
      var another = new TestAuthenticator(RP_ID);
      var ticket = enrollment().issue("uday").ticket();
      var started = ceremony(goldens, null, base(), "register/start", ticket, Map.of());
      var made = another.register(challenge(started.get("public_key")), ORIGIN);
      var finish = new LinkedHashMap<String, Object>();
      finish.put("challenge_id", started.get("challenge_id"));
      finish.put("client_data_json", B64URL.encodeToString(made.clientDataJson()));
      finish.put("attestation_object", B64URL.encodeToString(made.attestationObject()));
      finish.put("label", label);
      ceremony(goldens, null, base(), "register/finish", ticket, finish);
      return B64URL.encodeToString(another.credentialId());
    }

    private static String ownPasskey(String id) {
      return OWN_PASSKEYS + "/" + id;
    }

    private static byte[] challenge(Object options) {
      return B64URL_DECODE.decode(((Map<?, ?>) options).get("challenge").toString());
    }

    /**
     * Records {@code POST /v1/auth/<route>} at {@code base} as {@code name}, or sends it only when
     * no name is given, with the enrollment ticket when given (never recorded), its random values
     * pinned; answers the response body as the server sent it.
     */
    private Map<String, Object> ceremony(
        Map<String, String> goldens,
        String name,
        String base,
        String route,
        String ticket,
        Map<String, Object> body)
        throws Exception {
      var path = PASSKEYS + "/" + route;
      var builder =
          HttpRequest.newBuilder(URI.create(base + path))
              .POST(HttpRequest.BodyPublishers.ofString(YamlUtil.dumpJson(body)));
      if (ticket != null) {
        builder.header("X-Enrollment-Ticket", ticket);
      }
      HttpResponse<String> response;
      try (var client = HttpClient.newHttpClient()) {
        response = client.send(builder.build(), HttpResponse.BodyHandlers.ofString());
      }
      if (response.statusCode() >= 500 && !name.startsWith("refusal-")) {
        fail(path + " answered " + response.body());
      }
      var parsed = YamlUtil.parseMap(response.body());
      pin(body);
      pin(parsed);
      var request = new LinkedHashMap<String, Object>();
      request.put("method", "POST");
      request.put("path", path);
      request.put("body", body);
      var answer = new LinkedHashMap<String, Object>();
      answer.put("status", response.statusCode());
      answer.put("body", parsed);
      if (name != null) {
        goldens.put(
            name + ".json",
            json(Scrub.canonical(Map.of("request", request, "response", answer), this::renamed)));
      }
      return parsed;
    }

    /**
     * Pins every random value {@code value} holds under a ceremony's random fields; the relying
     * party's id is its name, not a random one.
     */
    private void pin(Object value) {
      switch (value) {
        case Map<?, ?> map ->
            map.forEach(
                (key, item) -> {
                  if ("rp".equals(key)) {
                    return;
                  }
                  if (item instanceof String text && CEREMONY_RANDOM.contains(key.toString())) {
                    pinned.computeIfAbsent(text, found -> golden(key.toString(), found));
                  } else {
                    pin(item);
                  }
                });
        case List<?> list -> list.forEach(this::pin);
        case null, default -> {}
      }
    }

    /** A fixed value in {@code found}'s shape: a session or challenge id keeps its prefix. */
    private String golden(String field, String found) {
      var order = pinned.size() + 1;
      if (found.startsWith(SessionAwareAuth.SESSION_PREFIX)) {
        return SessionAwareAuth.SESSION_PREFIX + "golden" + order;
      }
      if (found.startsWith("wac_")) {
        return "wac_golden" + order;
      }
      return B64URL.encodeToString(
          ("golden " + field + " " + order).getBytes(StandardCharsets.UTF_8));
    }

    String session(String handle, String displayName, String email, Role role) {
      var fde = new FdeStore(db).add(handle, displayName, email, role.attribute());
      var token = new AuthSessionStore(db).create(fde.id(), Duration.ofMinutes(30)).token();
      holders.put(token, handle);
      return token;
    }

    /** A new session of the person {@code handle} already is, whose first one may have lapsed. */
    String sessionOf(String handle) {
      var token = new AuthSessionStore(db).create(idOf(handle), Duration.ofMinutes(30)).token();
      holders.put(token, handle);
      return token;
    }

    /** A member's token whose scope grants no project. */
    String scopedToken(String handle) {
      var token = token(handle, Role.MEMBER);
      new FdeStore(db).restrict(handle);
      return token;
    }

    String token(String handle, Role role) {
      var fde = new FdeStore(db).add(handle, null, null, role.attribute());
      var token = new TokenStore(db).create(handle, role.attribute(), fde.id(), null).token();
      holders.put(token, handle);
      return token;
    }

    /**
     * Records {@code method path}, sent as {@code token} with {@code body}, and the answer the
     * router gave, under {@code name}; answers the response body.
     */
    Map<String, Object> record(
        Map<String, String> goldens,
        String name,
        String method,
        String path,
        String token,
        Map<String, Object> body)
        throws Exception {
      return golden(goldens, name, method, path, body, send(method, path, token, body));
    }

    private Map<String, Object> golden(
        Map<String, String> goldens,
        String name,
        String method,
        String path,
        Map<String, Object> body,
        HttpResponse<String> response) {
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
        answer.put("body", untimed(parsed));
      }
      var exchange = Map.of("request", request, "response", answer);
      goldens.put(name + ".json", json(Scrub.canonical(exchange, this::renamed)));
      return parsed;
    }

    /** {@code body} with every time a workspace door measured, its {@code timings}, as 0. */
    private static Map<String, Object> untimed(Map<String, Object> body) {
      if (!(body.get("timings") instanceof Map<?, ?> timings)) {
        return body;
      }
      var steady = new LinkedHashMap<>(body);
      steady.put("timings", zeroed(timings));
      return steady;
    }

    private static Object zeroed(Object measured) {
      return switch (measured) {
        case Number taken -> 0;
        case Map<?, ?> steps -> {
          var zeroed = new LinkedHashMap<Object, Object>();
          steps.forEach((step, taken) -> zeroed.put(step, zeroed(taken)));
          yield zeroed;
        }
        case null, default -> measured;
      };
    }

    /** Makes Incus list workspace {@code dock} of harbor, {@code handle}'s by their id. */
    void holdsDockOf(String handle) {
      var dock = dock(idOf(handle));
      holds("dock", dock);
      incus.onOk("incus list --format json", "[" + TEMPLATE + "," + dock + "]");
    }

    /**
     * Makes Incus answer for workspace {@code name} of harbor, {@code instance}, when it is listed
     * by its name and when it is asked for alone.
     */
    void holds(String name, String instance) {
      incus
          .onOk("incus list ^harbor-" + name + "$", "[" + instance + "]")
          .onOk("incus query /1.0/instances/harbor-" + name, instance);
    }

    /** Makes Incus list harbor's template and {@code workspaces}, and nothing else. */
    void lists(String... workspaces) {
      var listed = new ArrayList<String>(List.of(TEMPLATE));
      listed.addAll(List.of(workspaces));
      incus.onOk("incus list --format json", "[" + String.join(",", listed) + "]");
    }

    /**
     * Records the chat log goldens still read by SailKit's ChatTests: dana opens one in berth,
     * sends a message, reads the turn Claude Code took, sends again and queues another, then ends
     * it.
     */
    void recordChats(Map<String, String> goldens, String dana) throws Exception {
      Acting.system(
          () ->
              new ProjectStore(db)
                  .upsert(
                      TestDefinitions.yaml(
                          "name: harbor\nagent:\n  type: claude-code\n  install: [claude-code]\n")));
      new FdeStore(db)
          .logins()
          .store(
              idOf("dana"),
              Harnesses.of("claude-code"),
              "work",
              "api-key",
              "sk-ant-api03-golden-dana-work");
      holds("berth", workspace("berth", "Running", "dana", idOf("dana")));
      lists(
          workspace("dock", "Running", "uday", idOf("uday")),
          workspace("berth", "Running", "dana", idOf("dana")));
      var chats = "/v1/projects/" + PROJECT + "/workspaces/%s/chats";
      var claude =
          Map.<String, Object>of("harness", "claude-code", "mode", "default", "inside", false);
      for (var i = 1; i <= 4; i++) {
        ids.put("legacy-" + i, String.format("00000000-0000-7000-8000-%012d", i));
      }
      var opened =
          YamlUtil.parseJsonLine(
              send("POST", chats.formatted("berth"), dana, claude).body(), 1 << 16);
      var session = "/v1/sessions/" + opened.get("session");
      var messages = session + "/chat/messages";
      send("POST", messages, dana, Map.of("text", "hi"));
      said(
          Recorded.line("04b-set-permission-mode-and-background-task", 148),
          Recorded.line("01-baseline-live-flags", 13),
          Recorded.line("01-baseline-live-flags", 17),
          Recorded.line("02b-relay-stdio", 138));
      record(goldens, "chat-items", "GET", session + "/chat?after=0", dana, null);
      send("POST", messages, dana, Map.of("text", "again"));
      said(Recorded.line("04b-set-permission-mode-and-background-task", 148));
      send("POST", messages, dana, Map.of("text", "and this"));
      said(Recorded.line("02b-relay-stdio", 138));
      record(goldens, "chat-items-after", "GET", session + "/chat?after=5", dana, null);
      send("POST", session + ":end", dana, null);
      record(goldens, "chat-items-ended", "GET", session + "/chat?after=10", dana, null);
      Acting.system(() -> new ProjectStore(db).upsert(HARBOR));
    }

    /**
     * Records the chat answer and refusal goldens still read by SailKit's ChatTests and
     * ChatAsksTests.
     */
    void recordChatAnswers(Map<String, String> goldens, String dana) throws Exception {
      Acting.system(
          () ->
              new ProjectStore(db)
                  .upsert(
                      TestDefinitions.yaml(
                          "name: harbor\nagent:\n  type: claude-code\n  install: [claude-code]\n")));
      lists(workspace("berth", "Running", "dana", idOf("dana")));
      var opened =
          send(
              "POST",
              "/v1/projects/" + PROJECT + "/workspaces/berth/chats",
              dana,
              Map.of("harness", "claude-code", "mode", "default", "inside", false));
      var sessionId = YamlUtil.parseJsonLine(opened.body(), 1 << 16).get("session").toString();
      var session = "/v1/sessions/" + sessionId;
      var requests = session + "/chat/requests/";
      var mode = session + "/chat/mode";
      renamed(sessionId);
      send("PUT", mode, dana, Map.of("mode", "acceptEdits"));
      send("POST", session + "/chat/messages", dana, Map.of("text", "hi"));
      said(
          Recorded.line("04b-set-permission-mode-and-background-task", 148),
          Recorded.line("05-answer-twice", 16));
      var asked = "bda0b4cf-c4f6-4219-bd84-0f0617292889";
      renamed(asked);
      ids.put("legacy-8", "00000000-0000-7000-8000-000000000008");
      send(
          "POST",
          requests + asked,
          dana,
          Map.of("decision", "deny", "message", "use the existing spinner instead"));
      record(goldens, "refusal-chat-request-answered", "POST", requests + asked, dana, allow());
      said(Recorded.line("02b-relay-stdio", 99));
      var always = "d3b09c29-b79d-4151-b490-d70fdf7adb18";
      renamed(always);
      send("POST", requests + always, dana, Map.of("decision", "allow_always"));
      said(Recorded.line("01-always-rule-wrappers", 108));
      var unsaid = (String) Recorded.parsed("01-always-rule-wrappers", 108).get("request_id");
      renamed(unsaid);
      send("POST", requests + unsaid, dana, allow());
      said(Recorded.line("02b-relay-stdio", 16));
      var redirects = requests + "a871f652-0656-42bf-8cc8-860ad0a34b79";
      record(
          goldens,
          "refusal-chat-always-not-offered-redirect",
          "POST",
          redirects,
          dana,
          Map.of("decision", "allow_always"));
      send("POST", redirects, dana, allow());
      said(Recorded.line("02-question-multi-select-and-own-words", 32));
      var questionId = "82da6f15-368c-4201-9a85-f925427a7c03";
      renamed(questionId);
      send("POST", requests + questionId, dana, answers(Map.of("chosen", List.of("Red", "Blue"))));
      said(Recorded.line("03b-plan-exit-plan-mode", 58));
      var planId = "712631d6-6601-4153-9c1e-397ba123bb15";
      renamed(planId);
      send("POST", requests + planId, dana, allow());
      said(Recorded.line("04a-cancel-request-by-interrupt", 16));
      send("POST", session + "/chat:interrupt", dana, null);
      said(
          Recorded.line("04a-cancel-request-by-interrupt", 20),
          Recorded.line("04a-cancel-request-by-interrupt", 21),
          Recorded.line("04a-cancel-request-by-interrupt", 23),
          Recorded.line("04a-cancel-request-by-interrupt", 24));
      record(
          goldens,
          "refusal-chat-request-withdrawn",
          "POST",
          requests + "dc0b76a9-43c6-4484-a47b-1b7c1e5a4b10",
          dana,
          allow());
      send("PUT", mode, dana, Map.of("mode", "plan"));
      record(goldens, "chat-items-answered", "GET", session + "/chat?after=0", dana, null);
      send("POST", session + ":end", dana, null);
      record(goldens, "refusal-chat-answer-ended", "POST", requests + asked, dana, allow());
      Acting.system(() -> new ProjectStore(db).upsert(HARBOR));
    }

    /**
     * Records what a person's choice of model leaves in a chat's log, still read by SailKit's
     * ChatTests.
     */
    void recordChatModel(Map<String, String> goldens, String dana) throws Exception {
      Acting.system(
          () ->
              new ProjectStore(db)
                  .upsert(
                      TestDefinitions.yaml(
                          "name: harbor\nagent:\n  type: claude-code\n  install: [claude-code]\n")));
      lists(workspace("berth", "Running", "dana", idOf("dana")));
      for (var i = 22; i <= 24; i++) {
        ids.put("legacy-" + i, String.format("00000000-0000-7000-8000-%012d", i));
      }
      @SuppressWarnings("unchecked")
      var listed =
          (String)
              ((Map<String, Object>) Recorded.parsed("17a-set-model", 1).get("request"))
                  .get("model");
      var opened =
          YamlUtil.parseJsonLine(
              send(
                      "POST",
                      "/v1/projects/" + PROJECT + "/workspaces/berth/chats",
                      dana,
                      Map.of(
                          "harness",
                          "claude-code",
                          "mode",
                          "default",
                          "model",
                          listed,
                          "inside",
                          false))
                  .body(),
              1 << 16);
      var session = "/v1/sessions/" + opened.get("session");
      var model = session + "/chat/model";
      send("POST", session + "/chat/messages", dana, Map.of("text", "hi"));
      said(
          Recorded.line("17-initialize-models", 2),
          Recorded.line("04b-set-permission-mode-and-background-task", 148),
          Recorded.line("02b-relay-stdio", 138));
      record(goldens, "chat-model-set", "PUT", model, dana, Map.of("model", listed));
      record(goldens, "chat-items-model", "GET", session + "/chat?after=0", dana, null);
      Acting.system(() -> new ProjectStore(db).upsert(HARBOR));
    }

    private static Map<String, Object> allow() {
      return Map.of("decision", "allow");
    }

    /** Dana's answer to probe 5's two questions: colors as {@code colors}, size in her words. */
    private static Map<String, Object> answers(Map<String, Object> colors) {
      var answers = new LinkedHashMap<String, Object>();
      answers.put("Which colors?", colors);
      answers.put("Which size?", Map.of("own", "teal, but only on weekends"));
      return Map.of("decision", "answer", "answers", answers);
    }

    /**
     * Records uday's sessions in dock as the listing says them: his terminals, and a chat of his in
     * each state, the newest first: one ended; one whose turn failed (the key refused); one whose
     * turn ended; one that asks him; one working; one he has said nothing in; and the log of each
     * chat he said something in, which the listing's state is read from. Then the same on a box
     * with no terminal door: his chats alone.
     */
    void recordChatList(Map<String, String> goldens) throws Exception {
      var uday = new AuthSessionStore(db).create(idOf("uday"), Duration.ofMinutes(30)).token();
      holders.put(uday, "uday");
      installs("claude-code");
      lists(workspace("dock", "Running", "uday", idOf("uday")));
      var logins = new FdeStore(db).logins();
      var claude = Harnesses.of("claude-code");
      logins.store(idOf("uday"), claude, "work", "api-key", "sk-ant-api03-golden-uday-work");
      var init = Recorded.line("04b-set-permission-mode-and-background-task", 148);
      chatIn(uday, 1);
      var logged = new LinkedHashMap<String, String>();
      logged.put("working", chatIn(uday, 2));
      sentIn(uday, logged.get("working"));
      said(init);
      logged.put("needs-you", chatIn(uday, 3));
      sentIn(uday, logged.get("needs-you"));
      said(init, Recorded.line("02b-relay-stdio", 16));
      logged.put("your-turn", chatIn(uday, 4));
      sentIn(uday, logged.get("your-turn"));
      said(init, Recorded.line("02b-relay-stdio", 138));
      logged.put("error", chatIn(uday, 5));
      sentIn(uday, logged.get("error"));
      said(init, Recorded.line("06a-invalid-key", 5), Recorded.line("06a-invalid-key", 6));
      logged.put("ended", chatIn(uday, 6));
      seed("POST", "/v1/sessions/" + logged.get("ended") + ":end", uday, null);
      var listing = "/v1/projects/" + PROJECT + "/workspaces/dock/sessions";
      record(goldens, "workspace-sessions-chats", "GET", listing, uday, null);
      golden(
          goldens,
          "workspace-sessions-no-terminal-door",
          "GET",
          listing,
          null,
          exchange(
              "http://127.0.0.1:" + unconfigured.getAddress().getPort(),
              "GET",
              listing,
              uday,
              null));
      DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
      logins.remove(idOf("uday"), claude, "work");
      Acting.system(() -> new ProjectStore(db).upsert(HARBOR));
    }

    /** A chat of uday's with Claude Code in dock, opened {@code second}s after the pin; its id. */
    private String chatIn(String uday, int second) throws Exception {
      DateTimeUtils.clock = Clock.fixed(AT.plusSeconds(second), ZoneOffset.UTC);
      var opened =
          send(
              "POST",
              "/v1/projects/" + PROJECT + "/workspaces/dock/chats",
              uday,
              Map.of("harness", "claude-code", "mode", "default", "inside", false));
      assertEquals(201, opened.statusCode(), opened.body());
      return YamlUtil.parseMap(opened.body()).get("session").toString();
    }

    /** Uday says hi in his chat {@code session}. */
    private void sentIn(String uday, String session) throws Exception {
      seed("POST", "/v1/sessions/" + session + "/chat/messages", uday, Map.of("text", "hi"));
    }

    /** Records a person's preference read, still read by SailShellTests. */
    void recordPreferences(Map<String, String> goldens, String dana) throws Exception {
      record(goldens, "preferences", "GET", "/v1/me/preferences", dana, null);
    }

    /** The chat process started last says {@code lines}, and its reader has taken them. */
    private void said(String... lines) {
      var process = chats.latest();
      process.says(lines);
      process.settle();
    }

    /**
     * Records a person storing a login from the app, as uday with a Codex login and none of Claude
     * Code's, the run he started earlier ended: his logins listed; an API key stored as "default",
     * his first (`login-stored`, no note); the same name stored again (`login-replaced`, its note
     * on the sessions already running); his logins with it the default, a second key stored beside
     * it (`work`, not the default) and made the one in use, and asked again once it is removed
     * (`refusal-not-found-login`); the first removed (`login-removed`); each refusal of a value,
     * and of a name; then his logins while he has a Claude Code login that is not the default,
     * where the app asks a name. Every value sent is an obvious fake.
     */
    void recordLogins(Map<String, String> goldens) throws Exception {
      var uday = new AuthSessionStore(db).create(idOf("uday"), Duration.ofMinutes(30)).token();
      holders.put(uday, "uday");
      installs("claude-code, codex");
      var claude = Harnesses.of("claude-code");
      var codex = Harnesses.of("codex");
      var logins = new FdeStore(db).logins();
      var udayId = idOf("uday");
      logins.store(udayId, codex, "work", "api-key", "sk-proj-golden-uday-work");
      record(goldens, "logins", "GET", "/v1/logins", uday, null);
      var claudeLogin = "/v1/logins/claude-code/%s";
      var fake = "sk-ant-api03-golden-fake-key";
      record(
          goldens,
          "login-stored",
          "PUT",
          claudeLogin.formatted("default"),
          uday,
          Map.of("kind", "api-key", "value", fake));
      record(
          goldens,
          "login-replaced",
          "PUT",
          claudeLogin.formatted("default"),
          uday,
          Map.of("kind", "api-key", "value", fake));
      record(goldens, "logins-with-a-default", "GET", "/v1/logins", uday, null);
      record(
          goldens,
          "login-stored-beside-the-default",
          "PUT",
          claudeLogin.formatted("work"),
          uday,
          Map.of("kind", "api-key", "value", fake));
      record(goldens, "login-used", "POST", claudeLogin.formatted("work%3Ause"), uday, null);
      logins.remove(udayId, claude, "work");
      record(
          goldens,
          "refusal-not-found-login",
          "POST",
          claudeLogin.formatted("work%3Ause"),
          uday,
          null);
      record(goldens, "login-removed", "DELETE", claudeLogin.formatted("default"), uday, null);
      var refused =
          Map.of(
              "empty",
              "   ",
              "lines",
              fake + "\n" + fake,
              "long",
              "k".repeat(16 * 1024 + 1),
              "characters",
              "sk-ant-api03 golden fake key");
      for (var value : refused.entrySet()) {
        record(
            goldens,
            "refusal-invalid-request-login-" + value.getKey(),
            "PUT",
            claudeLogin.formatted("default"),
            uday,
            Map.of("kind", "api-key", "value", value.getValue()));
      }
      record(
          goldens,
          "refusal-invalid-request-login-name",
          "PUT",
          claudeLogin.formatted("Work"),
          uday,
          Map.of("kind", "api-key", "value", fake));
      logins.store(udayId, claude, "work", "api-key", "sk-ant-api03-golden-uday-work");
      logins.store(udayId, claude, "home", "api-key", "sk-ant-api03-golden-uday-home");
      logins.remove(udayId, claude, "work");
      record(goldens, "logins-no-default", "GET", "/v1/logins", uday, null);
      logins.remove(udayId, claude, "home");
      logins.remove(udayId, codex, "work");
      Acting.system(() -> new ProjectStore(db).upsert(HARBOR));
    }

    /** Defines harbor with its agent installation alone, installing {@code harnesses}. */
    private void installs(String harnesses) {
      Acting.system(
          () ->
              new ProjectStore(db)
                  .upsert(
                      TestDefinitions.yaml(
                          "name: harbor\nagent:\n  type: claude-code\n  install: ["
                              + harnesses
                              + "]\n")));
    }

    String idOf(String handle) {
      return new FdeStore(db).byHandle(handle).orElseThrow().id();
    }

    /** Sends what a golden needs written first, which must succeed. */
    void seed(String method, String path, String token, Map<String, Object> body) throws Exception {
      var response = send(method, path, token, body);
      if (response.statusCode() >= 300) {
        fail(method + " " + path + " answered " + response.body());
      }
    }

    HttpResponse<String> send(String method, String path, String token, Map<String, Object> body)
        throws Exception {
      var response = exchange(base(), method, path, token, body);
      if (response.statusCode() >= 500) {
        fail(method + " " + path + " answered " + response.body());
      }
      return response;
    }

    private static HttpResponse<String> exchange(
        String base, String method, String path, String token, Map<String, Object> body)
        throws Exception {
      var builder =
          HttpRequest.newBuilder(URI.create(base + path))
              .method(
                  method,
                  body == null
                      ? HttpRequest.BodyPublishers.noBody()
                      : HttpRequest.BodyPublishers.ofString(YamlUtil.dumpJson(body)));
      if (token != null) {
        builder.header("Authorization", "Bearer " + token);
      }
      try (var client = HttpClient.newHttpClient()) {
        return client.send(builder.build(), HttpResponse.BodyHandlers.ofString());
      }
    }

    /** {@code text} with every UUID renamed by the order this box first saw it. */
    String renamed(String text) {
      if (text.equals(HostInfo.hostname())) {
        return "box";
      }
      if (text.equals(SailVersion.version())) {
        return GOLDEN_VERSION;
      }
      if (text.startsWith(OWN_PASSKEYS + "/")) {
        return OWN_PASSKEYS + "/" + renamed(text.substring(OWN_PASSKEYS.length() + 1));
      }
      if (pinned.containsKey(text)) {
        return pinned.get(text);
      }
      return UUID.matcher(text)
          .replaceAll(
              found ->
                  ids.computeIfAbsent(
                      found.group(),
                      id -> String.format("00000000-0000-7000-8000-%012d", ids.size() + 1)));
    }

    private String base() {
      return "http://127.0.0.1:" + server.getAddress().getPort();
    }

    @Override
    public void close() {
      server.stop(0);
      unconfigured.stop(0);
      operations.close();
    }
  }

  /** What makes a recorded answer the same on every run, and nothing more. */
  private static final class Scrub {

    private Scrub() {}

    /** {@code value} with its keys sorted and every text {@code rename}d. */
    @SuppressWarnings("unchecked")
    static Object canonical(Object value, UnaryOperator<String> rename) {
      return switch (value) {
        case String text -> rename.apply(text);
        case Map<?, ?> map -> {
          var sorted = new TreeMap<String, Object>();
          ((Map<String, Object>) map)
              .forEach((key, item) -> sorted.put(key, canonical(item, rename)));
          yield sorted;
        }
        case List<?> list -> list.stream().map(item -> canonical(item, rename)).toList();
        case null, default -> value;
      };
    }
  }
}
