/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.FileStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import com.sun.net.httpserver.HttpServer;
import java.io.ByteArrayInputStream;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.TreeSet;
import java.util.concurrent.ConcurrentSkipListSet;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.Executors;
import java.util.stream.Collectors;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * A scoped FDE reads exactly its granted projects through main's API. The box first holds project
 * {@code alpha} alone, and every read route is asked as {@code sam}, whom main scoped to it. Then
 * everything of project {@code bravo} arrives — its catalog row and container, a shared file, an
 * FDE granted it — and every route is asked again: {@code sam} is answered byte for byte as before,
 * so nothing of {@code bravo} shows, and a route addressed to something of {@code bravo} still
 * answers what it answered when that did not exist.
 *
 * <p>The routes are a table, held complete from the operations side: every method of {@link
 * Operations} is either reached by a route of the table or declared one no {@code GET} reaches, so
 * a read added to the API without a row here fails the sweep.
 */
class ScopedReadsTest {

  private static final HttpClient CLIENT = HttpClient.newHttpClient();

  @AfterAll
  static void closeClient() {
    CLIENT.close();
  }

  private static final String A_FILE = "docs/alpha.md";
  private static final String B_FILE = "docs/bravo.md";

  /** The routes that address nothing: lists, and what the box says of itself. */
  private static final List<String> UNADDRESSED =
      List.of(
          "/v1/health",
          "/v1/whoami",
          "/v1/fdes",
          "/v1/agents",
          "/v1/logins",
          "/v1/passkeys",
          "/v1/me/preferences",
          "/v1/projects");

  /** The unaddressed routes on which an unrestricted caller is shown something of bravo. */
  private static final Set<String> SHOW_EVERY_PROJECT = Set.of("/v1/fdes", "/v1/projects");

  /** The routes that address a project or something of one, asked of alpha and of bravo. */
  private static final List<String> ADDRESSED =
      List.of(
          "/v1/projects/{project}",
          "/v1/projects/{project}/definition",
          "/v1/projects/{project}/workspaces",
          "/v1/projects/{project}/workspaces/w/agents",
          "/v1/projects/{project}/template",
          "/v1/projects/{project}/files",
          "/v1/projects/{project}/files/{file}");

  /** The operations no {@code GET} reaches: the writes, and box identity. */
  private static final Set<String> NOT_READ_OVER_HTTP =
      Set.of(
          "boxFde",
          "skills",
          "createProject",
          "writeProjectSection",
          "createWorkspace",
          "buildTemplate",
          "editTemplate",
          "saveTemplate",
          "discardTemplate",
          "startWorkspace",
          "stopWorkspace",
          "deleteWorkspace");

  /**
   * The writes that address something by id — method, route and body — each asked of bravo's and of
   * something nobody holds. Held complete like the reads: every operation no {@code GET} reaches is
   * reached by a write of this table or by a birth the test makes beside it, or is declared one
   * HTTP never addresses to a row.
   */
  private static final List<List<String>> ADDRESSED_WRITES =
      List.of(
          List.of("PUT", "/v1/projects/{project}/definition/image", "{\"value\": \"x/1\"}"),
          List.of("PUT", "/v1/projects/{project}/files/{file}", "sneaked in"),
          List.of("DELETE", "/v1/projects/{project}/files/{file}", ""),
          List.of("POST", "/v1/projects/{project}/workspaces", "{\"name\": \"w\"}"),
          List.of("POST", "/v1/projects/{project}/template:build", ""),
          List.of("POST", "/v1/projects/{project}/template:edit", ""),
          List.of("POST", "/v1/projects/{project}/template:save", "{\"note\": \"added jq\"}"),
          List.of("POST", "/v1/projects/{project}/template:discard", ""),
          List.of("POST", "/v1/projects/{project}/workspaces/w/start", ""),
          List.of("POST", "/v1/projects/{project}/workspaces/w/stop", ""),
          List.of("DELETE", "/v1/projects/{project}/workspaces/w", ""));

  /**
   * The operations a {@code GET} reaches that answer their opener alone, never by scope, so a
   * scoped reader and an admin are both told there is none: a chat ({@code ChatHostTest} holds it
   * to its opener), and the chats a workspace's listing names ({@code ChatListingTest}).
   */
  private static final Set<String> THE_OPENERS_ALONE = Set.of("chats", "chatListing");

  /** The operations HTTP never addresses to a row. */
  private static final Set<String> NEVER_ADDRESSED_OVER_HTTP = Set.of("boxFde", "skills");

  @TempDir Path tempDir;

  private final List<String> containers = new CopyOnWriteArrayList<>();
  private String samId;
  private final Set<String> reached = new ConcurrentSkipListSet<>();
  private Sqlite db;
  private HttpServer server;
  private SailOperations operations;
  private String sam;
  private String ada;

  @BeforeEach
  void aBoxHoldingAlphaAlone() throws Exception {
    db = Sqlite.open(tempDir.resolve("main.db"));
    new SchemaManager(db).migrate();
    Acting.system(
        () -> {
          var fdes = new FdeStore(db);
          var tokens = new TokenStore(db);
          ada =
              tokens
                  .create(
                      "ada-laptop", "admin", fdes.add("ada", "Ada", "ada@x", "admin").id(), null)
                  .token();
          samId = fdes.add("sam", "Sam", "sam@x", "member").id();
          sam = tokens.create("sam-laptop", "member", samId, null).token();
          fdes.restrict("sam");
          fdes.grant("sam", "alpha");
          arrive("alpha", A_FILE);
        });
    operations =
        TestControlPlane.on(
            new SailOperations(
                new BoxShell(),
                ProjectReader.ofCatalog(new ProjectStore(db)),
                new ProjectStore(db),
                new FdeStore(db),
                SessionYield.NONE),
            db,
            tempDir.resolve("projects"),
            "main");
    var auth = TestAuth.tokens(db);
    server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    server.createContext(
        "/", new ApiRouter(recording(operations), auth, new RateLimitGate(), Optional.empty()));
    server.setExecutor(Executors.newVirtualThreadPerTaskExecutor());
    server.start();
  }

  @AfterEach
  void close() {
    server.stop(0);
    db.close();
  }

  @Test
  void aScopedReaderIsAnsweredTheSameWhetherOrNotAnotherProjectExists() throws Exception {
    var withoutBravo = sweep(sam);

    Acting.system(this::bravoArrives);
    var withBravo = sweep(sam);
    var unrestricted = sweep(ada);

    for (var route : withBravo.keySet()) {
      assertEquals(withoutBravo.get(route), withBravo.get(route), route);
    }
    for (var route : withBravo.keySet()) {
      if (!route.startsWith("bravo ")) {
        assertEquals("200", withBravo.get(route).substring(0, 3), route + " served sam");
        assertEquals("200", unrestricted.get(route).substring(0, 3), route + " served ada");
      }
      if (route.startsWith("bravo ") || SHOW_EVERY_PROJECT.contains(route)) {
        assertNotEquals(withBravo.get(route), unrestricted.get(route), route + " shows ada bravo");
      }
    }
    assertEquals(readsOverHttp(), new TreeSet<>(reached));
  }

  @Test
  void nothingOfBravoIsNamedToAScopedReaderAndAllOfItToAnUnrestrictedOne() throws Exception {
    Acting.system(this::bravoArrives);
    var hidden = List.of("bravo");

    var scoped = sweep(sam);
    var unrestricted = sweep(ada);

    for (var route : scoped.keySet()) {
      if (!route.startsWith("bravo ")) {
        var answer = scoped.get(route).toLowerCase(Locale.ROOT);
        assertEquals(List.of(), hidden.stream().filter(answer::contains).toList(), route);
      }
    }
    var shown = String.join("\n", unrestricted.values()).toLowerCase(Locale.ROOT);
    assertEquals(hidden, hidden.stream().filter(shown::contains).toList());
  }

  @Test
  void aScopedCallersWriteOutsideItsScopeIsAnsweredAsOneOnWhatDoesNotExist() throws Exception {
    Acting.system(this::bravoArrives);

    var told = new ArrayList<String>();
    for (var write : ADDRESSED_WRITES) {
      var onBravo =
          send(
              sam,
              write.get(0),
              addressed(write.get(1), "bravo", B_FILE),
              addressed(write.get(2), "bravo", B_FILE));
      var onNothing =
          send(
                  sam,
                  write.get(0),
                  addressed(write.get(1), "ghost", B_FILE),
                  addressed(write.get(2), "ghost", B_FILE))
              .replace("ghost", "bravo");
      if (!onBravo.equals(onNothing) || !onBravo.startsWith("4")) {
        told.add(write.get(0) + " " + write.get(1) + "\n  " + onBravo + "\n  " + onNothing);
      }
    }
    assertEquals(List.of(), told, "a write on bravo's is answered as one on what nobody holds");
    assertEquals(
        "404", send(sam, "PUT", "/v1/projects/bravo/files/notes.md", "sneaked in").substring(0, 3));
    assertEquals(
        """
        404 {"schema_version": 1, "error": {"code": "not_found", "message": "Project 'ghost' was not found.", "action": "Ask an admin on main for the project: fde grant <handle> <project>.", "remedy": [{"text": "Ask an admin on main for the project: "}, {"run": "sail", "verb": "fde grant", "args": ["<handle>", "<project>"]}, {"text": "."}], "field_errors": []}}""",
        send(sam, "POST", "/v1/projects", "{\"name\": \"ghost\"}"));

    var writes = new TreeSet<>(NOT_READ_OVER_HTTP);
    writes.removeAll(NEVER_ADDRESSED_OVER_HTTP);
    assertEquals(
        writes,
        reached.stream().filter(writes::contains).collect(Collectors.toCollection(TreeSet::new)));
  }

  private String send(String token, String method, String route, String body) throws Exception {
    var response =
        CLIENT.send(
            HttpRequest.newBuilder(
                    URI.create("http://127.0.0.1:" + server.getAddress().getPort() + route))
                .header("Authorization", "Bearer " + token)
                .header("Content-Type", "application/json")
                .timeout(Duration.ofSeconds(30))
                .method(method, HttpRequest.BodyPublishers.ofString(body))
                .build(),
            HttpResponse.BodyHandlers.ofString());
    return response.statusCode() + " " + response.body();
  }

  /** Everything of {@code project} reaches the box: its definition, container, and shared file. */
  private void arrive(String project, String file) {
    new ProjectStore(db)
        .upsert(TestDefinitions.yaml("name: " + project + "\nagent:\n  type: claude-code\n"));
    containers.add(project);
    new FileStore(db)
        .put(
            project,
            file,
            new ByteArrayInputStream(("shared by " + project).getBytes(StandardCharsets.UTF_8)),
            0644);
  }

  /** Bravo arrives with an FDE granted it alone. */
  private void bravoArrives() {
    var fdes = new FdeStore(db);
    fdes.add("bea", "Bea", "bea@x", "member");
    fdes.restrict("bea");
    fdes.grant("bea", "bravo");
    arrive("bravo", B_FILE);
  }

  /**
   * Every route of the table as {@code token} is answered it, {@code "<status> <body>"} by route.
   */
  private Map<String, String> sweep(String token) throws Exception {
    var answers = new LinkedHashMap<String, String>();
    for (var route : UNADDRESSED) {
      answers.put(route, ask(token, route));
    }
    for (var template : ADDRESSED) {
      answers.put("alpha " + template, ask(token, addressed(template, "alpha", A_FILE)));
      answers.put("bravo " + template, ask(token, addressed(template, "bravo", B_FILE)));
    }
    return answers;
  }

  private static String addressed(String template, String project, String file) {
    return template.replace("{project}", project).replace("{file}", file);
  }

  private String ask(String token, String route) throws Exception {
    var request =
        HttpRequest.newBuilder(
                URI.create("http://127.0.0.1:" + server.getAddress().getPort() + route))
            .header("Authorization", "Bearer " + token)
            .timeout(Duration.ofSeconds(30));
    var response = CLIENT.send(request.GET().build(), HttpResponse.BodyHandlers.ofString());
    return response.statusCode() + " " + response.body();
  }

  /** {@code operations}, noting each operation a route reaches. */
  private Operations recording(Operations operations) {
    return (Operations)
        Proxy.newProxyInstance(
            Operations.class.getClassLoader(),
            new Class<?>[] {Operations.class},
            (proxy, method, arguments) -> {
              reached.add(method.getName());
              try {
                return method.invoke(operations, arguments);
              } catch (InvocationTargetException thrown) {
                throw thrown.getCause();
              }
            });
  }

  private static Set<String> readsOverHttp() {
    return Arrays.stream(Operations.class.getMethods())
        .map(Method::getName)
        .filter(operation -> !NOT_READ_OVER_HTTP.contains(operation))
        .filter(operation -> !THE_OPENERS_ALONE.contains(operation))
        .collect(Collectors.toCollection(TreeSet::new));
  }

  /** The box's containers, no snapshot, and a ZFS pool. */
  private final class BoxShell implements ShellExec {

    @Override
    public Result exec(List<String> command) {
      var asked = String.join(" ", command);
      if (asked.equals("incus list --format json")) {
        return new Result(0, containers.stream().map(BoxShell::running).toList().toString(), "");
      }
      if (asked.equals("incus list ^alpha-w$ --format json")) {
        return new Result(0, "[" + samsWorkspace() + "]", "");
      }
      if (asked.equals("incus query /1.0/instances/alpha-w")) {
        return new Result(0, samsWorkspace(), "");
      }
      for (var container : containers) {
        if (asked.equals("incus list ^" + container + "$ --format json")) {
          return new Result(0, "[" + running(container) + "]", "");
        }
      }
      if (asked.startsWith("incus snapshot list")) {
        return new Result(0, "[]", "");
      }
      if (asked.startsWith("incus storage list")) {
        return new Result(0, "[{\"name\": \"tank\", \"driver\": \"zfs\"}]", "");
      }
      return new Result(1, "", "no script for " + asked);
    }

    @Override
    public Result exec(List<String> command, Path workDir, Duration timeout) {
      return exec(command);
    }

    @Override
    public boolean isDryRun() {
      return false;
    }

    /** Workspace {@code w} of alpha, sam's by his id, stopped. */
    private String samsWorkspace() {
      return """
          {"name": "alpha-w", "status": "Stopped", "type": "container",
           "config": {"user.sail.project": "alpha", "user.sail.workspace": "w",
                      "user.sail.ready": "1762941601000", "user.sail.owner": "sam",
                      "user.sail.owner_id": "%s"}}"""
          .formatted(samId);
    }

    private static String running(String container) {
      return """
          {"name": "%s", "status": "Running", "state": {"network": {"eth0": {"addresses": [
            {"family": "inet", "address": "10.0.0.42", "scope": "global"}]}}}}"""
          .formatted(container);
    }
  }
}
