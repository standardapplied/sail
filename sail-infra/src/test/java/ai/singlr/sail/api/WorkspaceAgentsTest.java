/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assumptions.assumeFalse;

import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * What can start in a workspace, through the real web router over the production operations: its
 * owner is offered each harness with its modes and the login it starts signed in with, or why it
 * does not start, in the words and codes a terminal Create of it is refused with; an admin in
 * another person's workspace is told it is not theirs and sees nothing of their logins; a member is
 * refused the workspace as every workspace door refuses it. Each offer holds the forms this runner
 * opens: the box has a terminal door, but where one is served without it.
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
class WorkspaceAgentsTest {

  private static final HttpClient CLIENT = HttpClient.newHttpClient();

  @AfterAll
  static void closeClient() {
    CLIENT.close();
  }

  /** A terminal door this route never asks: whether a runner has one is all it reads of it. */
  private static final TerminalTickets DOOR =
      new TerminalTickets(
          (credential, action, target, workspace) -> {
            throw new IOException("no terminal host here");
          },
          new InetSocketAddress("127.0.0.1", 0));

  @TempDir Path tempDir;
  private SailOperations operations;
  private HttpServer server;
  private Sqlite db;
  private ScriptedShellExecutor incus;
  private String ada;
  private String sam;
  private String tom;
  private String obs;
  private String samId;
  private String tomId;

  /** Workspace {@code name} of {@code project} as Incus answers for it, {@code state}, labelled. */
  private static String workspace(
      String project, String name, String state, String owner, String id) {
    return """
        {"name": "%s-%s", "status": "%s", "type": "container",
         "config": {"user.sail.project": "%s", "user.sail.workspace": "%s",
                    "user.sail.ready": "1762941601000"%s},
         "expanded_devices": {"root": {"path": "/", "pool": "tank", "type": "disk"}}}"""
        .formatted(
            project,
            name,
            state,
            project,
            name,
            owner == null
                ? ""
                : ", \"user.sail.owner\": \"%s\", \"user.sail.owner_id\": \"%s\""
                    .formatted(owner, id));
  }

  @BeforeEach
  void aBoxWhereSamAndTomEachHaveAWorkspace() throws Exception {
    db = Sqlite.open(tempDir.resolve("main.db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    HeldProjects.hold(db, "beta");
    HeldProjects.hold(db, "bare");
    var fdes = new FdeStore(db);
    Acting.system(
        () -> {
          var projects = new ProjectStore(db);
          projects.upsert(
              TestDefinitions.yaml(
                  "name: acme\nagent:\n  type: claude-code\n  install: [claude-code]\n"));
          projects.upsert(
              TestDefinitions.yaml(
                  "name: beta\nagent:\n  type: claude-code\n  install: [claude-code, codex]\n"));
          projects.upsert(TestDefinitions.yaml("name: bare"));
          var tokens = new TokenStore(db);
          ada =
              tokens
                  .create("ada", "admin", fdes.add("ada", "Ada", "ada@x", "admin").id(), null)
                  .token();
          samId = fdes.add("sam", "Sam", "sam@x", "member").id();
          sam = tokens.create("sam", "member", samId, null).token();
          tomId = fdes.add("tom", "Tom", "tom@x", "member").id();
          tom = tokens.create("tom", "member", tomId, null).token();
          obs =
              tokens
                  .create("obs", "viewer", fdes.add("obs", "Obs", "obs@x", "viewer").id(), null)
                  .token();
        });
    var claude = Harnesses.of("claude-code");
    var codex = Harnesses.of("codex");
    fdes.logins().store(samId, claude, "work", "api-key", "sk-ant-api03-sam-work");
    fdes.logins().store(samId, codex, "work", "api-key", "sk-proj-sam-work");
    fdes.logins().store(samId, codex, "home", "api-key", "sk-proj-sam-home");
    fdes.logins().remove(samId, codex, "work");
    incus =
        new ScriptedShellExecutor(new ShellExec.Result(0, "[]", ""))
            .onOk(
                "incus query /1.0/instances/acme-try",
                workspace("acme", "try", "Running", "sam", samId))
            .onOk(
                "incus query /1.0/instances/beta-dock",
                workspace("beta", "dock", "Stopped", "sam", samId))
            .onOk(
                "incus query /1.0/instances/beta-tom",
                workspace("beta", "tom", "Running", "tom", tomId))
            .onOk(
                "incus query /1.0/instances/acme-loose",
                workspace("acme", "loose", "Running", null, null))
            .onOk(
                "incus query /1.0/instances/acme-old",
                workspace("acme", "old", "Stopped", "zed", "fde_zed"))
            .onOk(
                "incus query /1.0/instances/acme-reused",
                workspace("acme", "reused", "Running", "sam", "fde_another_sam"))
            .onOk(
                "incus query /1.0/instances/beta-mute",
                workspace("beta", "mute", "Running", "sam", samId))
            .onOk(
                "incus query /1.0/instances/beta-old",
                workspace("beta", "old", "Running", "sam", samId))
            .onOk(
                "incus query /1.0/instances/bare-try",
                workspace("bare", "try", "Running", "sam", samId))
            .onFail("incus query /1.0/instances/", "Error: Instance not found")
            .onOk("incus exec acme-try ", "claude-code 0\n")
            .onOk("incus exec beta-tom ", "claude-code 124\ncodex 0\nclaude.json 1\n")
            .onOk("incus exec beta-old ", "claude-code 0\ncodex 127\n")
            .onFail("incus exec beta-mute ", "Error: websocket: close 1006");
    operations =
        TestControlPlane.on(
            OperationsFactory.create(db, incus, null, SyncScheduler.disabled(), SessionYield.NONE),
            db,
            tempDir,
            new SyncConfig(null, null, null, "box"));
    server = serve(Optional.of(DOOR));
  }

  /** The router over this box's operations, served with terminal door {@code terminal}. */
  private HttpServer serve(Optional<TerminalTickets> terminal) throws Exception {
    var auth = TestAuth.tokens(db);
    var on = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    on.createContext(
        "/",
        new ApiRouter(operations, auth, new RateLimitGate(), new AgentLogStreamer(auth), terminal));
    on.setExecutor(Executors.newVirtualThreadPerTaskExecutor());
    on.start();
    return on;
  }

  @AfterEach
  void tearDown() {
    server.stop(0);
    db.close();
  }

  private record Answer(int status, Map<String, Object> body) {
    String code() {
      return body.get("error") instanceof Map<?, ?> error ? (String) error.get("code") : null;
    }

    Map<?, ?> offer(String harness) {
      return ((List<?>) body.get("offered"))
          .stream()
              .map(Map.class::cast)
              .filter(offer -> offer.get("harness").equals(harness))
              .findFirst()
              .orElseThrow();
    }
  }

  private Answer ask(String token, String workspace) throws Exception {
    return ask(server, token, workspace);
  }

  private Answer ask(HttpServer on, String token, String workspace) throws Exception {
    return ask(on, token, workspace, "");
  }

  /**
   * What can start in {@code workspace}, its sign-ins read as asked with {@code ?sign_ins=true}.
   */
  private Answer askSignIns(String token, String workspace) throws Exception {
    return ask(server, token, workspace, "?sign_ins=true");
  }

  private Answer ask(HttpServer on, String token, String workspace, String query) throws Exception {
    var request =
        HttpRequest.newBuilder(
                URI.create(
                    "http://127.0.0.1:"
                        + on.getAddress().getPort()
                        + "/v1/projects/"
                        + workspace.replace("-", "/workspaces/")
                        + "/agents"
                        + query))
            .header("Authorization", "Bearer " + token)
            .GET();
    var response = CLIENT.send(request.build(), HttpResponse.BodyHandlers.ofString());
    return new Answer(response.statusCode(), YamlUtil.parseMap(response.body()));
  }

  private static Map<String, Object> refusal(String code, String message, String action) {
    var refusal = new java.util.LinkedHashMap<String, Object>();
    refusal.put("code", code);
    refusal.put("message", message);
    refusal.put("action", action);
    refusal.put("field_errors", List.of());
    return refusal;
  }

  /**
   * The owner is offered Claude Code signed in with their own default login, in its own modes, the
   * first its own start; Codex, which the project does not install, is refused as a Create of it
   * is.
   */
  @Test
  void theOwnerIsOfferedEachHarnessWithTheLoginItStartsWithOrWhyItDoesNotStart() throws Exception {
    var answer = askSignIns(sam, "acme-try");

    assertEquals(200, answer.status(), answer.toString());
    assertEquals(
        List.of("acme", "try", "sam", true),
        List.of(
            answer.body().get("project"),
            answer.body().get("workspace"),
            answer.body().get("owner"),
            answer.body().get("running")));
    assertFalse(answer.body().containsKey("refusal"));
    var claude = answer.offer("claude-code");
    assertEquals(Map.of("name", "work", "kind", "api-key"), claude.get("login"));
    assertEquals(true, claude.get("inside"));
    assertEquals("default", claude.get("mode_default"));
    assertEquals(
        Harnesses.of("claude-code").modes().stream().map(mode -> mode.name()).toList(),
        ((List<?>) claude.get("modes"))
            .stream().map(mode -> ((Map<?, ?>) mode).get("mode")).toList());
    assertEquals(
        Map.of(
            "mode",
            "plan",
            "label",
            "Plan",
            "about",
            "Edits nothing until you approve its plan.",
            "risky",
            false),
        ((List<?>) claude.get("modes")).get(3));
    assertEquals(
        List.of("bypassPermissions"),
        ((List<?>) claude.get("modes"))
            .stream()
                .map(Map.class::cast)
                .filter(mode -> Boolean.TRUE.equals(mode.get("risky")))
                .map(mode -> mode.get("mode"))
                .toList(),
        "only the mode that skips every check is risky, said on every mode");
    assertEquals(
        List.of(),
        ((List<?>) claude.get("modes"))
            .stream().map(Map.class::cast).filter(mode -> !mode.containsKey("risky")).toList());
    assertFalse(claude.containsKey("refusal"));
    assertFalse(claude.containsKey("note"));
    assertEquals(
        List.of(
            Map.of(
                "kind",
                "api-key",
                "label",
                "API key",
                "how",
                List.of(Map.of("text", "Create an API key in the Claude Console")))),
        claude.get("kinds"),
        "its one key, whose how is words");
    assertEquals(
        Map.of(
            "name",
            "Your Claude account",
            "how",
            List.of(Map.of("text", "Sign in with Claude when it starts.")),
            "signed_in",
            true),
        claude.get("sign_in"),
        "its own sign-in, which the running workspace holds");
    var codex = answer.offer("codex");
    assertEquals(
        refusal(
            "harness_not_installed",
            "Codex CLI is not installed in acme's workspaces; its agent installation lists Claude"
                + " Code.",
            "An admin adds codex to acme's agent install list and builds its template again."),
        codex.get("refusal"));
    assertEquals("Not installed in acme", codex.get("unavailable"), "the row's few words");
    assertFalse(claude.containsKey("unavailable"), "beside a refusal only");
    assertEquals(false, codex.get("inside"));
    assertFalse(codex.containsKey("sign_in"), "a harness that does not start says no sign-in");
    assertFalse(codex.containsKey("login"));
    assertEquals("full-access", codex.get("mode_default"));
    assertEquals(
        List.of(true),
        ((List<?>) codex.get("modes"))
            .stream().map(mode -> ((Map<?, ?>) mode).get("risky")).toList(),
        "Codex's one mode skips its own checks");
    assertFalse(codex.containsKey("note"), "its one mode's words say it all");
    assertFalse(answer.toString().contains("sk-"), "no login's value is answered");
  }

  /**
   * The route asks Incus for the workspace's own instance alone, never for a list of every
   * instance's state, since a person waits on this answer to see New session.
   */
  @Test
  void theRouteAsksIncusForTheWorkspacesInstanceAloneAndListsNone() throws Exception {
    var answer = ask(sam, "acme-try");

    assertEquals(200, answer.status(), answer.toString());
    assertEquals(
        List.of("incus query /1.0/instances/acme-try"),
        incus.invocations().stream()
            .filter(
                command -> command.startsWith("incus query") || command.startsWith("incus list"))
            .toList());
  }

  /**
   * A name no workspace could have is refused as the other workspace doors refuse it, naming the
   * rule, and one too long for Incus to hold is not found; Incus is asked of neither.
   */
  @Test
  void aNameNoWorkspaceCouldHaveIsRefusedAndOneIncusCouldNotHoldIsNotFound() throws Exception {
    var dotted = ask(sam, "acme-a.b");
    var underscored = ask(sam, "acme-a_b");
    var overlong = ask(sam, "acme-" + "w".repeat(60));

    assertEquals(
        List.of(422, "invalid_request", 422, "invalid_request", 404, "not_found"),
        List.of(
            dotted.status(),
            dotted.code(),
            underscored.status(),
            underscored.code(),
            overlong.status(),
            overlong.code()),
        List.of(dotted, underscored, overlong).toString());
    assertEquals(
        "Invalid workspace name: 'a.b'. Must match [a-z0-9][a-z0-9-]*, as a project name does.",
        ((Map<?, ?>) dotted.body().get("error")).get("message"));
    assertTrue(
        incus.invocations().stream().noneMatch(command -> command.startsWith("incus")),
        "Incus is asked nothing: " + incus.invocations());
  }

  /**
   * The agents route says each harness's two ways in as the workspace route says them, from the
   * same declarations: its sign-in without whether a workspace holds it, and its kinds.
   */
  @Test
  void theAgentsRouteSaysEachHarnessesWaysInAsTheWorkspaceRouteDoes() throws Exception {
    var offered = ask(sam, "beta-dock");
    var request =
        HttpRequest.newBuilder(
                URI.create("http://127.0.0.1:" + server.getAddress().getPort() + "/v1/agents"))
            .header("Authorization", "Bearer " + sam)
            .GET();
    var agents =
        (List<?>)
            YamlUtil.parseMap(
                    CLIENT.send(request.build(), HttpResponse.BodyHandlers.ofString()).body())
                .get("agents");

    for (var harness : List.of("claude-code", "codex")) {
      var agent =
          agents.stream()
              .map(Map.class::cast)
              .filter(each -> each.get("name").equals(harness))
              .findFirst()
              .orElseThrow();
      var offer = offered.offer(harness);
      var signIn = new LinkedHashMap<Object, Object>((Map<?, ?>) offer.get("sign_in"));
      signIn.remove("signed_in");
      assertEquals(
          List.of(signIn, offer.get("kinds")),
          List.of(agent.get("sign_in"), agent.get("kinds")),
          harness);
    }
    assertEquals(
        List.of(false, List.of(Map.of("text", "First turn it on in ChatGPT's security settings."))),
        List.of(
            ((Map<?, ?>) offered.offer("claude-code").get("sign_in")).containsKey("more"),
            ((Map<?, ?>) offered.offer("codex").get("sign_in")).get("more")),
        "what a person must do beyond the line is said only where there is something");
  }

  /**
   * A stopped workspace is said to be stopped, never refused: a start starts it. A person with keys
   * of a harness but no default, or none at all, is offered no key and no refusal: the harness's
   * own sign-in is the other way in, and nothing is said of it that is not true.
   */
  @Test
  void noDefaultKeyIsNoRefusalAndAStoppedWorkspaceIsNotReadForItsSignIns() throws Exception {
    var sams = askSignIns(sam, "beta-dock");
    var toms = askSignIns(tom, "beta-tom");

    assertEquals(200, sams.status(), sams.toString());
    assertEquals(false, sams.body().get("running"));
    assertEquals(Map.of("name", "work", "kind", "api-key"), sams.offer("claude-code").get("login"));
    for (var offer : List.of(sams.offer("codex"), toms.offer("claude-code"), toms.offer("codex"))) {
      assertEquals(
          List.of(true, false, false),
          List.of(
              offer.get("inside"), offer.containsKey("login"), offer.containsKey("login_refusal")),
          offer.toString());
    }
    assertEquals(
        List.of(false, true),
        List.of(
            ((Map<?, ?>) toms.offer("claude-code").get("sign_in")).containsKey("signed_in"),
            ((Map<?, ?>) toms.offer("codex").get("sign_in")).get("signed_in")),
        "tom's workspace holds Codex's sign-in, Claude Code's status gave no answer, and a line"
            + " no harness's name is says nothing");
    assertEquals(
        List.of("name", "how"),
        List.copyOf(((Map<?, ?>) sams.offer("claude-code").get("sign_in")).keySet()),
        "a stopped workspace is not started to read whether it holds a sign-in");
    assertTrue(
        incus.invocations().stream()
            .noneMatch(command -> command.startsWith("incus exec beta-dock")),
        "nothing runs in a stopped workspace: " + incus.invocations());
  }

  /**
   * The answer New Session waits for runs nothing in the workspace: each sign-in comes without
   * whether it is held, as for a stopped workspace, and only an ask with {@code ?sign_ins=true}
   * reads it, so the quick answer never waits on a harness's status.
   */
  @Test
  void theQuickAnswerReadsNoSignInAndOnlyAnAskForThemDoes() throws Exception {
    var quick = ask(tom, "beta-tom");

    assertEquals(200, quick.status(), quick.toString());
    for (var harness : List.of("claude-code", "codex")) {
      var signIn = (Map<?, ?>) quick.offer(harness).get("sign_in");
      assertEquals(
          List.of(Harnesses.of(harness).signIn().name(), false),
          List.of(signIn.get("name"), signIn.containsKey("signed_in")),
          harness);
    }
    assertTrue(
        incus.invocations().stream().noneMatch(command -> command.startsWith("incus exec")),
        "the quick answer ran something in the workspace: " + incus.invocations());
    assertEquals(
        true,
        ((Map<?, ?>) askSignIns(tom, "beta-tom").offer("codex").get("sign_in")).get("signed_in"));
  }

  /**
   * A harness its project installs that the workspace's read finds no command of, as in one made
   * from a template built before the project installed it, does not start there, said why in a
   * session's start's words and what to do; the quick answer, which reads nothing in the workspace,
   * still offers it, and the read New Session swaps in once it lands takes it back.
   */
  @Test
  void aHarnessTheWorkspaceDoesNotHoldIsRefusedOnceItsSignInsAreRead() throws Exception {
    var quick = ask(sam, "beta-old");
    var read = askSignIns(sam, "beta-old");

    assertEquals(200, read.status(), read.toString());
    assertFalse(quick.offer("codex").containsKey("refusal"), quick.toString());
    var codex = read.offer("codex");
    assertEquals(
        refusal(
            "harness_not_installed",
            "Codex CLI is not installed in this workspace: its template was built before the"
                + " project installed it.",
            "Start it in a new workspace."),
        codex.get("refusal"));
    assertEquals("Not in this workspace", codex.get("unavailable"), "the row's few words");
    assertEquals(false, codex.get("inside"));
    assertFalse(codex.containsKey("sign_in"), "a harness that does not start says no sign-in");
    assertFalse(codex.containsKey("login"));
    var claude = read.offer("claude-code");
    assertFalse(claude.containsKey("refusal"), claude.toString());
    assertEquals(true, ((Map<?, ?>) claude.get("sign_in")).get("signed_in"));
    assertEquals(Map.of("name", "work", "kind", "api-key"), claude.get("login"));
  }

  /**
   * A running workspace whose read of the sign-ins fails is still offered each harness, with its
   * sign-in's name and words and nothing said of whether it holds it.
   */
  @Test
  void aWorkspaceThatCannotBeReadIsOfferedEachSignInWithNothingSaidOfWhetherItIsHeld()
      throws Exception {
    var answer = askSignIns(sam, "beta-mute");

    assertEquals(200, answer.status(), answer.toString());
    for (var harness : List.of("claude-code", "codex")) {
      var signIn = (Map<?, ?>) answer.offer(harness).get("sign_in");
      assertEquals(
          List.of(Harnesses.of(harness).signIn().name(), false),
          List.of(signIn.get("name"), signIn.containsKey("signed_in")),
          harness);
    }
  }

  /**
   * The route reads only the default key of each harness the project installs: a key that is not
   * the default, or of a harness the project does not install, is never read, so one that cannot be
   * read leaves the offer answered.
   */
  @Test
  void theRouteReadsOnlyTheDefaultKeyOfEachHarnessItOffers() throws Exception {
    assumeFalse("root".equals(System.getProperty("user.name")), "root opens a file of mode 000");
    var logins = new FdeStore(db).logins();
    logins.store(samId, Harnesses.of("claude-code"), "spare", "api-key", "sk-ant-api03-sam-spare");
    logins.store(samId, Harnesses.of("codex"), "spare", "api-key", "sk-proj-sam-spare");
    var unreadable = PosixFilePermissions.fromString("---------");
    for (var harness : List.of("claude-code", "codex")) {
      Files.setPosixFilePermissions(
          tempDir.resolve("logins").resolve(samId).resolve(harness).resolve("spare"), unreadable);
    }

    var answer = ask(sam, "acme-try");

    assertEquals(200, answer.status(), answer.toString());
    assertEquals(
        Map.of("name", "work", "kind", "api-key"), answer.offer("claude-code").get("login"));
  }

  /**
   * A running workspace of a project that installs no harness offers each harness refused, and
   * nothing runs in it to read a sign-in no harness there could hold.
   */
  @Test
  void aWorkspaceThatInstallsNoHarnessIsNotReadForASignIn() throws Exception {
    var answer = ask(sam, "bare-try");

    assertEquals(200, answer.status(), answer.toString());
    for (var harness : List.of("claude-code", "codex")) {
      assertEquals(
          List.of("harness_not_installed", false),
          List.of(
              ((Map<?, ?>) answer.offer(harness).get("refusal")).get("code"),
              answer.offer(harness).get("inside")),
          harness);
    }
    assertTrue(
        incus.invocations().stream().noneMatch(command -> command.startsWith("incus exec")),
        "nothing runs in the workspace: " + incus.invocations());
  }

  private static List<Object> said(Object refusal) {
    var map = (Map<?, ?>) refusal;
    return List.of(map.get("code"), map.get("message"), map.get("action"));
  }

  /**
   * An admin may enter another person's workspace but starts no agent there: told so, with nothing
   * offered and nothing of its person's logins; a workspace no one owns, and one whose person is
   * gone, the same with their own words.
   */
  @Test
  void anAdminInAnotherPersonsWorkspaceIsToldItIsNotTheirsAndSeesNoneOfTheirLogins()
      throws Exception {
    var admin = ask(ada, "acme-try");
    var loose = ask(ada, "acme-loose");
    var old = ask(ada, "acme-old");

    assertEquals(200, admin.status(), admin.toString());
    assertEquals(
        refusal(
            "not_your_workspace",
            "try is sam's workspace, so an agent starts in it only as sam, with sam's login.",
            "Open a shell in it, or start the agent in a workspace of your own."),
        admin.body().get("refusal"));
    assertEquals(List.of(), admin.body().get("offered"));
    assertFalse(admin.toString().contains("api-key"), "nothing of sam's logins");
    assertEquals(
        "loose is no one's workspace, so no agent starts in it.",
        ((Map<?, ?>) loose.body().get("refusal")).get("message"));
    assertEquals(
        List.of(
            "owner_gone",
            "old is zed's workspace, and zed is no longer active here, so no agent starts in it until the box's pass leaves it nobody's.",
            "Delete it meanwhile with: project workspace delete acme old --force."),
        said(old.body().get("refusal")));
    assertEquals(List.of(), old.body().get("offered"));
  }

  /**
   * A member asking of another person's workspace is refused it, a viewer too, a workspace this box
   * does not hold is not found.
   */
  @Test
  void aMemberInAnotherPersonsWorkspaceIsRefusedAndAnAbsentOneIsNotFound() throws Exception {
    var member = ask(tom, "acme-try");
    var viewer = ask(obs, "acme-try");
    var absent = ask(sam, "acme-gone");

    assertEquals(403, member.status(), member.toString());
    assertEquals("forbidden_not_assignee", member.code());
    assertEquals(403, viewer.status(), viewer.toString());
    assertEquals(404, absent.status(), absent.toString());
    assertEquals("not_found", absent.code());
  }

  /**
   * On a runner with no terminal door each offer holds only the forms it opens: a chat alone, still
   * in its chat's modes and signed in as with a door, for Claude Code and for Codex, which chats
   * too, and the answer refuses nothing while a chat starts (a harness left with no form is not
   * offered: {@code ChatFormsTest}). The ticket route refuses a terminal there by the same door.
   */
  @Test
  void aRunnerWithNoTerminalDoorOffersOnlyAChat() throws Exception {
    var doorless = serve(Optional.empty());
    try {
      var answer = ask(doorless, sam, "acme-try");
      var both = ask(doorless, tom, "beta-tom");
      var withDoor = ask(tom, "beta-tom");

      assertEquals(200, answer.status(), answer.toString());
      assertFalse(answer.body().containsKey("refusal"));
      assertEquals(List.of("chat"), answer.offer("claude-code").get("forms"));
      assertEquals(
          List.of("claude-code", "codex", "antigravity"),
          ((List<?>) both.body().get("offered"))
              .stream().map(offer -> ((Map<?, ?>) offer).get("harness")).toList());
      for (var harness : List.of("claude-code", "codex", "antigravity")) {
        var doored = new LinkedHashMap<Object, Object>(withDoor.offer(harness));
        assertEquals(List.of("terminal", "chat"), doored.put("forms", List.of("chat")), harness);
        var chat = new LinkedHashMap<Object, Object>((Map<?, ?>) doored.get("chat"));
        chat.remove("sign_in");
        doored.put("chat", chat);
        assertEquals(
            doored,
            both.offer(harness),
            "all else as with a door, but a chat signs no one in without one");
      }
      var ticket =
          CLIENT.send(
              HttpRequest.newBuilder(
                      URI.create(
                          "http://127.0.0.1:"
                              + doorless.getAddress().getPort()
                              + "/v1/terminal/tickets"))
                  .header("Authorization", "Bearer " + tom)
                  .POST(
                      HttpRequest.BodyPublishers.ofString(
                          "{\"action\":\"open\",\"project\":\"beta\",\"workspace\":\"tom\"}"))
                  .build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(
          List.of(404, "terminal_not_offered"),
          List.of(
              ticket.statusCode(),
              ((Map<?, ?>) YamlUtil.parseMap(ticket.body()).get("error")).get("code")));
    } finally {
      doorless.stop(0);
    }
  }

  /**
   * The answer says whether this runner opens a terminal at all, refused or not: true with its
   * door, false without it.
   */
  @Test
  void theAnswerSaysWhetherThisRunnerHasATerminalDoor() throws Exception {
    var doorless = serve(Optional.empty());
    try {
      assertEquals(
          List.of(true, false, true, false),
          List.of(
              ask(tom, "beta-tom").body().get("terminal"),
              ask(doorless, tom, "beta-tom").body().get("terminal"),
              ask(ada, "acme-try").body().get("terminal"),
              ask(doorless, ada, "acme-try").body().get("terminal")),
          "an answer that refuses says it too");
    } finally {
      doorless.stop(0);
    }
  }

  /**
   * N1 at this route: on sam's node, sam is offered agents with sam's own login in a workspace no
   * one is labelled for, and is refused, as every workspace door refuses, one labelled for another
   * person of the handle sam or for a person gone from the node, offered nothing.
   */
  @Test
  void onANodeItsPersonIsOfferedAgentsOnlyInAWorkspaceLabelledForThemByIdOrForNoOne()
      throws Exception {
    var config = new SyncConfig(SyncConfig.ROLE_NODE, "sail@main", "sam", "sam-box");
    var auth = new TokenAuth(new TokenStore(db), TestAuth.roles(db, config));
    var node = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    node.createContext(
        "/",
        new ApiRouter(
            TestControlPlane.on(
                OperationsFactory.create(
                    db, incus, null, SyncScheduler.disabled(), SessionYield.NONE),
                db,
                tempDir,
                config),
            auth,
            new RateLimitGate(),
            new AgentLogStreamer(auth),
            Optional.empty()));
    node.setExecutor(Executors.newVirtualThreadPerTaskExecutor());
    node.start();
    try {
      var loose = ask(node, sam, "acme-loose");
      var reused = ask(node, sam, "acme-reused");
      var gone = ask(node, sam, "acme-old");

      assertEquals(200, loose.status(), loose.toString());
      assertEquals("sam", loose.body().get("owner"));
      assertEquals(
          Map.of("name", "work", "kind", "api-key"), loose.offer("claude-code").get("login"));
      assertEquals(403, reused.status(), reused.toString());
      assertEquals("not_your_workspace", reused.code());
      assertEquals(
          "reused is labelled for a person this box does not know as sam, so no agent starts in"
              + " it until the box's pass leaves it nobody's.",
          ((Map<?, ?>) reused.body().get("error")).get("message"));
      assertEquals(409, gone.status(), gone.toString());
      assertEquals("owner_gone", gone.code());
      assertFalse(reused.toString().contains("api-key"), "nothing of a login is offered");
    } finally {
      node.stop(0);
    }
  }
}
