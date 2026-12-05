/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.RunStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import com.sun.net.httpserver.HttpServer;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.Executors;
import java.util.concurrent.Semaphore;
import java.util.concurrent.TimeUnit;
import java.util.function.Predicate;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * The login doors through the real web router over the production operations and stores (HL5):
 * every person keeps their own logins, a viewer too; another person's are listed or removed only by
 * an admin; a credential that acts for no person keeps none; no answer, refusal or event holds a
 * value; each change is announced with its fingerprint.
 */
class LoginRoutesTest {

  private static final HttpClient CLIENT = HttpClient.newHttpClient();

  @AfterAll
  static void closeClient() {
    CLIENT.close();
  }

  private static final String OTHER = "fake-key-OTHER_value-0001";
  private static final String KEY = "sk-ant-api03-KEY_value-0002";

  @TempDir Path tempDir;
  private final List<Event> landed = new CopyOnWriteArrayList<>();
  private final Semaphore delivered = new Semaphore(0);
  private Sqlite db;
  private EventBus bus;
  private HttpServer server;
  private String ada;
  private String sam;
  private String obs;
  private String machine;

  @BeforeEach
  void aBoxWithAnAdminAMemberAViewerAndAMachine() throws Exception {
    db = Sqlite.open(tempDir.resolve("main.db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    Acting.system(
        () -> {
          var fdes = new FdeStore(db);
          var tokens = new TokenStore(db);
          ada =
              tokens
                  .create("ada", "admin", fdes.add("ada", "Ada", "ada@x", "admin").id(), null)
                  .token();
          sam =
              tokens
                  .create("sam", "member", fdes.add("sam", "Sam", "sam@x", "member").id(), null)
                  .token();
          obs =
              tokens
                  .create("obs", "viewer", fdes.add("obs", "Obs", "obs@x", "viewer").id(), null)
                  .token();
          machine = tokens.create("ci", "member", null, null).token();
        });
    bus = new EventBus();
    bus.subscribe(
        new EventSubscriber() {
          @Override
          public String name() {
            return "logins";
          }

          @Override
          public Predicate<Event> filter() {
            return event -> true;
          }

          @Override
          public void onEvent(Event event) {
            landed.add(event);
            delivered.release();
          }
        });
    var operations =
        TestControlPlane.on(
            OperationsFactory.create(
                db, NO_CONTAINERS, bus, SyncScheduler.disabled(), SessionYield.NONE),
            db,
            tempDir,
            new SyncConfig(null, null, null, "box"));
    var auth = TestAuth.tokens(db);
    server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    server.createContext(
        "/",
        new ApiRouter(
            operations, auth, new RateLimitGate(), new AgentLogStreamer(auth), Optional.empty()));
    server.setExecutor(Executors.newVirtualThreadPerTaskExecutor());
    server.start();
  }

  @AfterEach
  void tearDown() {
    server.stop(0);
    bus.close();
    db.close();
  }

  private static final ShellExec NO_CONTAINERS =
      new ShellExec() {
        public Result exec(List<String> command) {
          return new Result(0, "[]", "");
        }

        public Result exec(List<String> command, Path workDir, Duration timeout) {
          return exec(command);
        }

        public boolean isDryRun() {
          return false;
        }
      };

  private record Answer(int status, String body) {
    Map<String, Object> map() {
      return YamlUtil.parseMap(body);
    }
  }

  private Answer ask(String token, String method, String path, String json) throws Exception {
    var request =
        HttpRequest.newBuilder(
                URI.create("http://127.0.0.1:" + server.getAddress().getPort() + path))
            .header("Authorization", "Bearer " + token)
            .header("Content-Type", "application/json")
            .method(
                method,
                json == null
                    ? HttpRequest.BodyPublishers.noBody()
                    : HttpRequest.BodyPublishers.ofString(json));
    var response = CLIENT.send(request.build(), HttpResponse.BodyHandlers.ofString());
    var answer = new Answer(response.statusCode(), response.body());
    assertFalse(answer.body().contains(OTHER), "no answer holds a value: " + answer.body());
    assertFalse(answer.body().contains(KEY), "no answer holds a value: " + answer.body());
    return answer;
  }

  private Answer store(String token, String name, String kind, String value) throws Exception {
    return ask(
        token,
        "PUT",
        "/v1/logins/claude-code/" + name,
        YamlUtil.dumpJson(Map.of("kind", kind, "value", value)));
  }

  @SuppressWarnings("unchecked")
  private static List<String> named(Answer listed) {
    return ((List<Map<String, Object>>) listed.map().get("logins"))
        .stream()
            .map(
                login ->
                    login.get("name")
                        + " "
                        + login.get("kind")
                        + (Boolean.TRUE.equals(login.get("default")) ? " default" : ""))
            .toList();
  }

  @SuppressWarnings("unchecked")

  /**
   * The login events the bus has taken so far, once each is delivered: the bus counts a publish
   * before the door's response returns, and delivers on its own thread.
   */
  private List<Event> loginEvents() throws InterruptedException {
    var pending = Math.toIntExact(bus.publishedCount());
    if (!delivered.tryAcquire(pending, BusTesting.DELIVERY_TIMEOUT_SECONDS, TimeUnit.SECONDS)) {
      throw new AssertionError("bus did not deliver " + pending + " events in time");
    }
    return landed.stream().filter(event -> event.type().contains("login_")).toList();
  }

  @Test
  void aMemberStoresListsSwitchesAndRemovesTheirOwnLoginsSeeingNoValue() throws Exception {
    var stored = store(sam, "default", "api-key", OTHER);

    assertEquals(200, stored.status(), stored.body());
    var login = (Map<String, Object>) stored.map().get("login");
    assertEquals("sam", login.get("fde"));
    assertEquals("default", login.get("name"));
    assertEquals(true, login.get("default"));
    assertEquals(8, login.get("fingerprint").toString().length());
    assertEquals(200, store(sam, "personal", "api-key", KEY).status());
    assertEquals(
        List.of("default api-key default", "personal api-key"),
        named(ask(sam, "GET", "/v1/logins", null)));

    var used = ask(sam, "POST", "/v1/logins/claude-code/personal:use", null);

    assertEquals(200, used.status(), used.body());
    assertEquals(
        List.of("default api-key", "personal api-key default"),
        named(ask(sam, "GET", "/v1/logins", null)));
    var fdes = new FdeStore(db);
    var samId = fdes.byHandle("sam").orElseThrow().id();
    assertEquals(
        KEY, fdes.logins().defaultFor(samId, Harnesses.of("claude-code")).orElseThrow().value());

    var removed = ask(sam, "DELETE", "/v1/logins/claude-code/default", null);

    assertEquals(200, removed.status(), removed.body());
    assertEquals(List.of("personal api-key default"), named(ask(sam, "GET", "/v1/logins", null)));
    var removedAgain = ask(sam, "DELETE", "/v1/logins/claude-code/default", null);
    assertEquals(200, removedAgain.status(), removedAgain.body());
    assertNull(removedAgain.map().get("login"));
    var events = loginEvents();
    assertEquals(
        List.of("login_stored", "login_stored", "login_default", "login_removed"),
        events.stream().map(Event::type).toList());
    var first = events.getFirst();
    assertEquals(
        Map.of(
            "person", "sam",
            "harness", "claude-code",
            "name", "default",
            "kind", "api-key",
            "fingerprint", login.get("fingerprint")),
        first.data());
    assertEquals("sam", first.agent());
    assertFalse(events.toString().contains(OTHER));
    assertFalse(events.toString().contains(KEY));
  }

  @Test
  void aViewerKeepsTheirOwnAndAnotherPersonsAreAnAdminsToListOrRemove() throws Exception {
    assertEquals(200, store(obs, "default", "api-key", OTHER).status());
    assertEquals(200, store(sam, "default", "api-key", OTHER).status());

    var refused = ask(sam, "GET", "/v1/logins?fde=obs", null);
    var refusedRemove = ask(sam, "DELETE", "/v1/logins/claude-code/default?fde=obs", null);

    assertEquals(403, refused.status());
    assertEquals("forbidden_admin_only", ((Map<?, ?>) refused.map().get("error")).get("code"));
    assertEquals(403, refusedRemove.status());
    assertEquals(
        List.of("default api-key default"), named(ask(ada, "GET", "/v1/logins?fde=sam", null)));
    assertEquals(200, ask(ada, "DELETE", "/v1/logins/claude-code/default?fde=sam", null).status());
    assertEquals(List.of(), named(ask(sam, "GET", "/v1/logins", null)));
    assertEquals(List.of("default api-key default"), named(ask(obs, "GET", "/v1/logins", null)));
    var events = loginEvents();
    assertEquals("ada", events.getLast().agent(), "the removal is announced as the admin's");
    assertEquals("sam", events.getLast().data().get("person"));
    assertEquals(404, ask(ada, "GET", "/v1/logins?fde=nobody", null).status());
  }

  @Test
  void aCredentialForNoPersonKeepsNoLogins() throws Exception {
    var refused = store(machine, "default", "api-key", OTHER);

    assertEquals(403, refused.status());
    assertEquals(
        "This credential acts for no person, so it keeps no logins.",
        ((Map<?, ?>) refused.map().get("error")).get("message"));
  }

  @Test
  void aValueOrNameBreakingItsRuleAndALoginNotStoredAreRefusedSayingSoAndNeverTheValue()
      throws Exception {
    var spaced = store(sam, "default", "api-key", "fake-key OTHER_value-0001");
    var badName = store(sam, "Work", "api-key", OTHER);
    var deletedKind = store(sam, "default", "glm", OTHER);
    var badHarness =
        ask(
            sam,
            "PUT",
            "/v1/logins/gem%0Aini" + "x".repeat(4000) + "/default",
            YamlUtil.dumpJson(Map.of("kind", "api-key", "value", OTHER)));
    var useBadHarness = ask(sam, "POST", "/v1/logins/gemini/default:use", null);
    var removeBadHarness = ask(sam, "DELETE", "/v1/logins/gemini/default", null);
    var missing = ask(sam, "POST", "/v1/logins/claude-code/work:use", null);
    var plain = ask(sam, "POST", "/v1/logins/claude-code/work", null);

    assertEquals(422, spaced.status());
    assertEquals(
        "A key is printable ASCII with no space, quote, backslash, $ or backtick.",
        ((Map<?, ?>) spaced.map().get("error")).get("message"));
    assertFalse(spaced.body().contains("OTHER_value"));
    assertEquals(List.of(), ((Map<?, ?>) spaced.map().get("error")).get("field_errors"));
    assertEquals(422, badName.status());
    var nameRule =
        "A key's name is 1 to 32 lowercase letters, digits and hyphens, starting with a letter or"
            + " digit, such as work or personal.";
    var refusedName = (Map<?, ?>) badName.map().get("error");
    assertEquals(nameRule, refusedName.get("message"));
    assertEquals(
        List.of(Map.of("field", "name", "message", nameRule)),
        refusedName.get("field_errors"),
        "a name breaking its rule is refused naming the field, so a client says it under the name");
    assertEquals(422, deletedKind.status());
    assertEquals(
        "Claude Code takes no login of kind 'glm'; it takes api-key.",
        ((Map<?, ?>) deletedKind.map().get("error")).get("message"),
        "a key of another vendor's plan, which Claude Code no longer takes, is refused naming the"
            + " kind there is");
    var noSuchHarness = "A login is stored for claude-code, codex, antigravity or as a git token.";
    assertEquals(422, badHarness.status());
    assertEquals(
        noSuchHarness,
        ((Map<?, ?>) badHarness.map().get("error")).get("message"),
        "a harness no login is stored for is refused in words about logins, never echoing the path");
    assertEquals(
        noSuchHarness,
        ((Map<?, ?>) useBadHarness.map().get("error")).get("message"),
        "making a login of no such harness the default is refused in words about logins");
    assertEquals(
        noSuchHarness,
        ((Map<?, ?>) removeBadHarness.map().get("error")).get("message"),
        "removing a login of no such harness is refused in words about logins");
    assertFalse(badHarness.body().contains("TOKEN_value"));
    assertEquals(404, missing.status());
    assertEquals(
        "No Claude Code login named 'work' is stored.",
        ((Map<?, ?>) missing.map().get("error")).get("message"));
    assertTrue(plain.status() >= 400, plain.body());
    assertEquals(List.of(), loginEvents());
  }

  /**
   * A login live runs started with goes on serving them; replacing or removing it says so, once,
   * and never also says what every session does.
   */
  @Test
  void replacingOrRemovingALoginLiveRunsStartedWithSaysTheyFinishOnIt() throws Exception {
    assertEquals(200, store(sam, "work", "api-key", OTHER).status());
    var runs = new RunStore(db);
    for (var i = 0; i < 2; i++) {
      var id = DateTimeUtils.newId().toString();
      Acting.system(
          () -> {
            runs.create(
                id, "acme", "auth", "sam", "build", "claude-code", "b", "t", null, null, "/l", "u");
            runs.recordLaunch(
                id,
                new RunStore.Launched(
                    null, null, null, new RunStore.RunLogin("work", "api-key"), null));
          });
    }

    var replaced = store(sam, "work", "api-key", OTHER);
    var removed = ask(sam, "DELETE", "/v1/logins/claude-code/work", null);

    assertEquals("2 live runs finish on the old `work`.", replaced.map().get("note"));
    assertEquals("2 live runs finish on the old `work`.", removed.map().get("note"));
  }

  @SuppressWarnings("unchecked")
  private static List<String> hosts(Answer listed) {
    return ((List<Map<String, Object>>) listed.map().get("logins"))
        .stream()
            .filter(login -> "git".equals(login.get("harness")))
            .map(login -> login.get("name") + " " + login.get("fingerprint"))
            .toList();
  }

  private Answer storeToken(String token, String host, String value) throws Exception {
    return ask(
        token,
        "PUT",
        "/v1/logins/git/" + host,
        YamlUtil.dumpJson(Map.of("kind", "token", "value", value)));
  }

  /**
   * A git token is a login of {@code git} named by its host, behind the same doors and gate (T5): a
   * person stores, lists and removes their own, a viewer too, seeing only its host and fingerprint;
   * another person's is listed or removed only by an admin; a machine credential keeps none; it has
   * no default to choose; each change is announced as a login's, with no value.
   */
  @SuppressWarnings("unchecked")
  @Test
  void aPersonKeepsTheirOwnGitTokensByHostAndOnlyAnAdminReachesAnothersSeeingNoValue()
      throws Exception {
    var stored = storeToken(sam, "GitHub.com", OTHER);

    assertEquals(200, stored.status(), stored.body());
    var login = (Map<String, Object>) stored.map().get("login");
    assertEquals(
        List.of("sam", "git", "github.com"),
        List.of(login.get("fde"), login.get("harness"), login.get("name")));
    var print = login.get("fingerprint");
    assertEquals(List.of("github.com " + print), hosts(ask(sam, "GET", "/v1/logins", null)));
    assertEquals(200, storeToken(obs, "github.com", KEY).status());
    assertEquals(403, ask(sam, "GET", "/v1/logins?fde=obs", null).status());
    assertEquals(403, ask(sam, "DELETE", "/v1/logins/git/github.com?fde=obs", null).status());
    assertEquals(403, storeToken(machine, "github.com", KEY).status());
    assertEquals(400, ask(sam, "POST", "/v1/logins/git/github.com:use", null).status());
    assertEquals(
        List.of("github.com " + print), hosts(ask(ada, "GET", "/v1/logins?fde=sam", null)));

    var removed = ask(ada, "DELETE", "/v1/logins/git/github.com?fde=sam", null);
    var again = ask(sam, "DELETE", "/v1/logins/git/github.com", null);

    assertEquals("github.com", ((Map<String, Object>) removed.map().get("login")).get("name"));
    assertEquals(
        "No git token for github.com is stored for sam; nothing was removed.",
        again.map().get("note"));
    assertEquals(List.of(), hosts(ask(sam, "GET", "/v1/logins", null)));
    var fdes = new FdeStore(db);
    assertEquals(
        Map.of("github.com", KEY),
        fdes.logins().gitTokens(fdes.byHandle("obs").orElseThrow().id()));
    var events = loginEvents();
    assertEquals(
        List.of("login_stored", "login_stored", "login_removed"),
        events.stream().map(Event::type).toList());
    assertEquals("git", events.getFirst().data().get("harness"));
    assertFalse(events.toString().contains(OTHER));
    assertFalse(events.toString().contains(KEY));
  }

  /**
   * Medium 1 of the proof: nobody stores a credential for another person, an admin included, git
   * token or harness login alike; a store naming another is refused with a sentence and changes
   * nothing, the caller's own included.
   */
  @Test
  void aStoreNamingAnotherPersonIsRefusedForAnAdminTooAndChangesNothing() throws Exception {
    assertEquals(200, storeToken(ada, "github.com", OTHER).status());

    var git =
        ask(
            ada,
            "PUT",
            "/v1/logins/git/github.com?fde=sam",
            YamlUtil.dumpJson(Map.of("kind", "token", "value", KEY)));
    var harness =
        ask(
            ada,
            "PUT",
            "/v1/logins/claude-code/default?fde=sam",
            YamlUtil.dumpJson(Map.of("kind", "api-key", "value", KEY)));
    var own =
        ask(
            ada,
            "PUT",
            "/v1/logins/git/github.com?fde=ada",
            YamlUtil.dumpJson(Map.of("kind", "token", "value", OTHER)));

    var sentence = "Nobody stores a login for another person: sam stores their own.";
    assertEquals(403, git.status(), git.body());
    assertEquals(sentence, ((Map<?, ?>) git.map().get("error")).get("message"));
    assertEquals(403, harness.status(), harness.body());
    assertEquals(sentence, ((Map<?, ?>) harness.map().get("error")).get("message"));
    assertEquals(200, own.status(), own.body());
    var fdes = new FdeStore(db);
    assertEquals(
        Map.of("github.com", OTHER),
        fdes.logins().gitTokens(fdes.byHandle("ada").orElseThrow().id()));
    assertEquals(Map.of(), fdes.logins().gitTokens(fdes.byHandle("sam").orElseThrow().id()));
    assertEquals(List.of(), fdes.logins().list(fdes.byHandle("sam").orElseThrow().id()));
  }

  /**
   * A host outside the host rule and a value outside the value rule are refused, naming the rule.
   */
  @Test
  void aGitTokenForABadHostOrWithABadValueIsRefusedNamingTheRule() throws Exception {
    var spaced = storeToken(sam, "github.com", "a b");
    var badHost = storeToken(sam, "git_hub.com", OTHER);

    assertEquals(422, spaced.status());
    assertTrue(
        spaced
            .body()
            .contains(
                "A git token is printable ASCII with no space, quote, backslash, $ or backtick."),
        spaced.body());
    assertEquals(422, badHost.status());
    assertTrue(badHost.body().contains("Invalid host: 'git_hub.com'"), badHost.body());
    assertEquals(List.of(), hosts(ask(sam, "GET", "/v1/logins", null)));
  }
}
