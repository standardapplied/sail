/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.SailVersion;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Whoami;
import ai.singlr.sail.api.RouteTable.Served;
import ai.singlr.sail.engine.FilePicker;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.identity.Actor;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.io.IOException;
import java.net.URI;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.stream.Collectors;

/**
 * The web API's routes, each declaring its {@link Gate} (A3), dispatched as every router dispatches
 * ({@link RouteTable#serve}): the first route whose pattern matches a request's path answers it, by
 * the route of that pattern that serves the request's method, or {@code 405} when none does; a path
 * no pattern matches is {@code 404}. A route served before any credential is asked ({@link
 * Gate.Unauthenticated}) answers first; every other request is authenticated and rate-limited, its
 * path's project name checked, and then answered as its caller, the actor {@link ApiAuth} stamped,
 * once the router has applied the route's gate.
 */
public final class ApiRouter implements HttpHandler, RouteTable {

  private static final String GET = "GET";
  private static final String POST = "POST";
  private static final String PUT = "PUT";
  private static final String DELETE = "DELETE";

  private static final String PROJECT = "/v1/projects/{project}";
  private static final String SESSION = "/v1/sessions/{session}";
  private static final String PREFERENCES = "/v1/me/preferences";
  private static final String COMMIT_EMAIL = PROJECT + "/commit-email";

  private final Operations operations;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final Optional<TerminalTickets> terminal;
  private final List<Route<Handler>> routes;

  /**
   * A router answering as the box {@code operations} stands for ({@link Operations#boxFde}). {@code
   * terminal} issues terminal tickets; with none, the ticket route answers as a path no route
   * serves.
   */
  public ApiRouter(
      Operations operations,
      ApiAuth auth,
      RateLimitGate rateLimits,
      Optional<TerminalTickets> terminal) {
    this.operations = operations;
    this.auth = auth;
    this.rateLimits = rateLimits;
    this.terminal = Objects.requireNonNull(terminal, "terminal");
    this.routes = table();
  }

  /** What answers a request a route serves, or null when it answered the exchange itself. */
  @FunctionalInterface
  private interface Handler {
    ApiResponse handle(Call call) throws Exception;
  }

  /**
   * A request a route serves: its exchange, its URI, and what its path fills of the route's
   * placeholders.
   */
  private record Call(HttpExchange exchange, URI uri, Map<String, String> params) {

    String param(String name) {
      return params.get(name);
    }

    Map<String, String> query() {
      return ApiExchange.query(uri);
    }

    Map<String, Object> body() throws IOException {
      return JsonBody.readMap(exchange);
    }

    String project() {
      return param("project");
    }
  }

  @Override
  public List<Route<?>> routes() {
    return List.copyOf(routes);
  }

  private List<Route<Handler>> table() {
    var reads = Gate.READS_IN_SCOPE;
    var journal = Gate.JOURNAL;
    var unserved = Gate.UNSERVED;
    var box = Gate.box(operations::boxFde);
    var keepLogins = Gate.decides(Action.KEEP_LOGINS);
    var keepPasskeys = Gate.decides(Action.KEEP_PASSKEYS);
    var enterWorkspace = Gate.decides(Action.ENTER_WORKSPACE);
    var useWorkspace = Gate.decides(Action.USE_WORKSPACE);
    var keepPreferences = Gate.decides(Action.KEEP_PREFERENCES);
    return List.of(
        route(GET, "/v1/health", Gate.unauthenticated("the liveness probe"), this::health),
        route(Route.ANY, "/v1/health", unserved, ApiRouter::absent),
        route(GET, "/v1/whoami", reads, this::whoami),
        route(Route.ANY, "/v1/whoami", unserved, ApiRouter::absent),
        route(GET, "/v1/fdes", reads, call -> ApiResponse.from(operations.fdes())),
        route(Route.ANY, "/v1/fdes", unserved, ApiRouter::absent),
        route(GET, "/v1/agents", reads, call -> ApiResponse.from(operations.agents())),
        route(Route.ANY, "/v1/agents", unserved, ApiRouter::absent),
        route(GET, "/v1/logins", keepLogins, this::logins),
        route(POST, "/v1/logins/{harness}/{name}:use", keepLogins, this::useLogin),
        route(PUT, "/v1/logins/{harness}/{name}", keepLogins, this::storeLogin),
        route(DELETE, "/v1/logins/{harness}/{name}", keepLogins, this::removeLogin),
        route(Route.ANY, "/v1/logins/{rest...}", unserved, ApiRouter::absent),
        route(
            GET,
            "/v1/passkeys",
            keepPasskeys,
            call ->
                ApiResponse.ok(operations.passkeys().list(ApiAuth.credentialOf(call.exchange())))),
        route(Route.ANY, "/v1/passkeys", unserved, ApiRouter::absent),
        route(
            DELETE,
            "/v1/passkeys/{id}",
            keepPasskeys,
            call -> {
              operations.passkeys().remove(call.param("id"), ApiAuth.credentialOf(call.exchange()));
              return ApiResponse.noContent();
            }),
        route(Route.ANY, "/v1/passkeys/{id}", unserved, ApiRouter::absent),
        route(Route.ANY, "/v1/passkeys/{rest...}", unserved, ApiRouter::absent),
        route(
            GET,
            PREFERENCES,
            keepPreferences,
            call -> ApiResponse.ok(operations.preferences().read())),
        route(
            PUT,
            PREFERENCES,
            keepPreferences,
            call -> ApiResponse.ok(operations.preferences().keep(call.body()))),
        route(Route.ANY, PREFERENCES, unserved, ApiRouter::absent),
        route(Route.ANY, "/v1/me/{rest...}", unserved, ApiRouter::absent),
        route(POST, "/v1/terminal/tickets", Gate.TERMINAL, this::terminalTicket),
        route(Route.ANY, "/v1/terminal/tickets", unserved, ApiRouter::absent),
        route(GET, SESSION + "/chat", useWorkspace, this::readChat),
        route(POST, SESSION + "/chat/messages", useWorkspace, this::sendChat),
        route(POST, SESSION + ":end", useWorkspace, this::endChat),
        route(POST, SESSION + "/chat/requests/{request}", useWorkspace, this::answerChat),
        route(POST, SESSION + "/chat:interrupt", useWorkspace, this::interruptChat),
        route(PUT, SESSION + "/chat/mode", useWorkspace, this::setChatMode),
        route(PUT, SESSION + "/chat/model", useWorkspace, this::setChatModel),
        route(Route.ANY, "/v1/sessions/{rest...}", unserved, ApiRouter::absent),
        route(GET, "/v1/projects", reads, call -> ApiResponse.from(operations.projects())),
        route(POST, "/v1/projects", journal, this::createProject),
        route(GET, PROJECT, reads, call -> ApiResponse.from(operations.project(call.project()))),
        route(
            GET,
            PROJECT + "/workspaces",
            reads,
            call -> ApiResponse.from(operations.workspaces(call.project()))),
        route(POST, PROJECT + "/workspaces", enterWorkspace, this::createWorkspace),
        route(
            GET,
            PROJECT + "/template",
            reads,
            call -> ApiResponse.from(operations.template(call.project()))),
        route(
            POST,
            PROJECT + "/template:build",
            Gate.decides(Action.BUILD_TEMPLATE),
            call -> building(operations.buildTemplate(call.project()))),
        route(
            POST,
            PROJECT + "/template:edit",
            Gate.decides(Action.BUILD_TEMPLATE),
            call -> ApiResponse.from(operations.editTemplate(call.project()))),
        route(
            POST,
            PROJECT + "/template:save",
            Gate.decides(Action.BUILD_TEMPLATE),
            this::saveTemplate),
        route(
            POST,
            PROJECT + "/template:discard",
            Gate.decides(Action.BUILD_TEMPLATE),
            call -> ApiResponse.from(operations.discardTemplate(call.project()))),
        route(
            POST,
            PROJECT + "/workspaces/{workspace}/start",
            enterWorkspace,
            call ->
                ApiResponse.from(
                    operations.startWorkspace(call.project(), call.param("workspace")))),
        route(GET, PROJECT + "/workspaces/{workspace}/sessions", Gate.TERMINAL, this::sessions),
        route(POST, PROJECT + "/workspaces/{workspace}/chats", enterWorkspace, this::openChat),
        route(
            GET,
            PROJECT + "/workspaces/{workspace}/agents",
            enterWorkspace,
            call ->
                ApiResponse.from(
                    operations.workspaceAgents(
                        call.project(),
                        call.param("workspace"),
                        terminal.isPresent(),
                        "true".equals(call.query().get("sign_ins"))))),
        route(
            POST,
            PROJECT + "/workspaces/{workspace}/stop",
            enterWorkspace,
            call ->
                ApiResponse.from(
                    operations.stopWorkspace(call.project(), call.param("workspace")))),
        route(
            DELETE,
            PROJECT + "/workspaces/{workspace}",
            enterWorkspace,
            call ->
                ApiResponse.from(
                    operations.deleteWorkspace(
                        call.project(),
                        call.param("workspace"),
                        "true".equals(call.query().get("force"))))),
        route(GET, PROJECT + "/files", reads, this::listFiles),
        route(GET, PROJECT + "/files/{path...}", reads, this::readFile),
        route(PUT, PROJECT + "/files/{path...}", journal, this::putFile),
        route(DELETE, PROJECT + "/files/{path...}", journal, this::removeFile),
        route(Route.ANY, PROJECT + "/files", unserved, this::unservedFile),
        route(Route.ANY, PROJECT + "/files/{path...}", unserved, this::unservedFile),
        route(POST, PROJECT + "/skills", box, this::shareSkill),
        route(DELETE, PROJECT + "/skills/{name}", Gate.decides(Action.SHARE), this::unshareSkill),
        route(
            GET,
            PROJECT + "/definition",
            Gate.decides(Action.READ_DEFINITION),
            call -> ApiResponse.from(operations.projectDefinition(call.project()))),
        route(PUT, PROJECT + "/definition/{section}", journal, this::writeProjectSection),
        route(
            GET,
            COMMIT_EMAIL,
            keepPreferences,
            call -> ApiResponse.ok(operations.preferences().commitEmail(call.project()))),
        route(
            PUT,
            COMMIT_EMAIL,
            keepPreferences,
            call ->
                ApiResponse.ok(
                    operations.preferences().keepCommitEmail(call.project(), call.body()))),
        route(
            DELETE,
            COMMIT_EMAIL,
            keepPreferences,
            call -> ApiResponse.ok(operations.preferences().forgetCommitEmail(call.project()))),
        route(Route.ANY, PROJECT + "/{rest...}", unserved, ApiRouter::absent));
  }

  private static Route<Handler> route(String method, String pattern, Gate gate, Handler handler) {
    return new Route<>(method, pattern, gate, handler);
  }

  @Override
  public void handle(HttpExchange exchange) throws IOException {
    ApiExchange.handle(exchange, () -> route(exchange));
  }

  /**
   * Answers {@code exchange} by the route that serves it: one served before any credential at once;
   * any other only once its caller is authenticated and within its rate, as that caller, past the
   * route's gate. A request no route serves is refused once its caller is authenticated, so an
   * unauthenticated caller learns nothing of the table.
   */
  ApiResponse route(HttpExchange exchange) throws Exception {
    var uri = exchange.getRequestURI();
    var served = RouteTable.serve(routes, exchange.getRequestMethod(), canonical(uri));
    if (served instanceof Served.Match<Handler>(var open, var params)
        && open.gate() instanceof Gate.Unauthenticated) {
      return open.handler().handle(new Call(exchange, uri, params));
    }
    auth.require(exchange);
    rateLimits.require(exchange);
    return switch (served) {
      case Served.NotFound<Handler> none -> throw notFound();
      case Served.MethodNotAllowed<Handler>(var params) -> {
        requireValidNames(params);
        throw methodNotAllowed();
      }
      case Served.Match<Handler>(var route, var params) -> {
        requireValidNames(params);
        var actor = ApiAuth.actorOf(exchange);
        yield Actor.call(
            actor,
            () -> {
              route.gate().admit(actor);
              return route.handler().handle(new Call(exchange, uri, params));
            });
      }
    };
  }

  /**
   * Refuses a project name the path addresses that is not one, before anything is asked of it: its
   * method, or what lies below it.
   */
  private static void requireValidNames(Map<String, String> params) {
    Optional.ofNullable(params.get("project")).ifPresent(NameValidator::requireValidProjectName);
  }

  /** {@code uri}'s path as the table matches it: with no blank segment and no trailing slash. */
  static String canonical(URI uri) {
    var path = Objects.requireNonNullElse(uri.getPath(), "");
    return Arrays.stream(path.split("/"))
        .filter(segment -> !segment.isBlank())
        .collect(Collectors.joining("/", "/", ""));
  }

  private ApiResponse health(Call call) {
    rateLimits.requirePublic(call.exchange());
    return ApiResponse.from(operations.health());
  }

  private ApiResponse listFiles(Call call) {
    var project = call.project();
    var files = operations.projectFiles(project);
    sharedPath(call, project);
    return ApiResponse.ok(
        Map.of(
            "files",
            files.list().stream()
                .map(
                    row ->
                        Map.of(
                            "path",
                            row.path(),
                            "bytes",
                            row.size(),
                            "mode",
                            row.mode(),
                            "kind",
                            row.kind(),
                            "content_hash",
                            row.contentHash()))
                .toList()));
  }

  private ApiResponse readFile(Call call) {
    var project = call.project();
    var files = operations.projectFiles(project);
    var row = files.find(sharedPath(call, project)).orElseThrow(ApiRouter::notFound);
    var etag = "\"" + row.contentHash() + "\"";
    var condition = call.exchange().getRequestHeaders().getFirst("If-None-Match");
    if (condition != null
        && Arrays.stream(condition.split(","))
            .map(String::strip)
            .anyMatch(
                value -> value.equals("*") || value.equals(etag) || value.equals("W/" + etag))) {
      return new ApiResponse(304, Map.of(), Map.of("ETag", etag));
    }
    return ApiResponse.file(files.open(row), row.size(), row.contentHash());
  }

  private ApiResponse putFile(Call call) throws IOException {
    var project = call.project();
    var files = operations.projectFiles(project);
    var path = sharedPath(call, project);
    var declared = call.exchange().getRequestHeaders().getFirst("Content-Length");
    if (declared == null) {
      throw new IllegalArgumentException("Content-Length is required for a shared file");
    }
    var size = Long.parseLong(declared);
    files
        .limits()
        .problem(size)
        .ifPresent(
            problem -> {
              throw new ApiException(ErrorCode.REQUEST_TOO_LARGE, problem);
            });
    var mode = files.find(path).map(row -> row.mode()).orElse(0644);
    var storedPath = files.put(path, call.exchange().getRequestBody(), size, mode);
    files.materialize();
    return ApiResponse.ok(Map.of("path", storedPath));
  }

  private ApiResponse removeFile(Call call) throws IOException {
    var project = call.project();
    var files = operations.projectFiles(project);
    var path = sharedPath(call, project);
    if (!files.remove(path)) {
      throw notFound();
    }
    return ApiResponse.ok(Map.of("path", path, "removed", true));
  }

  /**
   * The shared file {@code call}'s URL names in {@code project}, empty for the list, read from the
   * URL as sent and refused when it is not a path a project shares.
   */
  private static String sharedPath(Call call, String project) {
    var prefix = "/v1/projects/" + project + "/files";
    var fullPath = call.uri().getPath();
    if (!fullPath.startsWith(prefix)) {
      throw new IllegalArgumentException("Invalid shared file URL.");
    }
    var suffix = fullPath.substring(prefix.length());
    if (suffix.isEmpty() || suffix.equals("/")) {
      return "";
    }
    var path = suffix.substring(1);
    if (!FilePicker.isShareablePath(path)) {
      throw new IllegalArgumentException("Unsafe share path: '" + path + "'.");
    }
    return path;
  }

  private static String text(Map<String, Object> body, String field) {
    var value = body.get(field);
    if (value == null || value instanceof String) {
      return (String) value;
    }
    throw new IllegalArgumentException(field + " must be a string");
  }

  /**
   * {@code PUT /v1/projects/{p}/definition/{section}} with {@code {"value": ...}} writes one
   * section, only over the one its {@code If-Match} tag names when it names one.
   */
  private ApiResponse writeProjectSection(Call call) throws IOException {
    var project = call.project();
    var body = call.body();
    if (!body.containsKey("value")) {
      throw new IllegalArgumentException(
          "The body names the section's new value as {\"value\": ...}; null unsets it.");
    }
    return ApiResponse.from(
        operations.writeProjectSection(
            project,
            call.param("section"),
            body.get("value"),
            call.exchange().getRequestHeaders().getFirst("If-Match")));
  }

  /**
   * Shares the folder {@code folder}, a path inside the project's container, as skill {@code name}
   * (the folder's own name when absent).
   */
  private ApiResponse shareSkill(Call call) throws Exception {
    var body = call.body();
    return ApiResponse.ok(
        operations
            .skills()
            .shareFromContainer(
                call.project(),
                Objects.toString(body.get("folder"), ""),
                Objects.toString(body.get("name"), null)));
  }

  /** Stops sharing the project's skill {@code name}. */
  private ApiResponse unshareSkill(Call call) throws IOException {
    var name = call.param("name");
    return ApiResponse.ok(
        Map.of("name", name, "files", operations.skills().remove(call.project(), name)));
  }

  /** A path the web API has never served, whatever its method. */
  private static ApiResponse absent(Call call) {
    throw notFound();
  }

  /**
   * A method no shared-file route serves, refused once the project's files are read and the path
   * checked, as every shared-file request is.
   */
  private ApiResponse unservedFile(Call call) {
    operations.projectFiles(call.project());
    sharedPath(call, call.project());
    throw methodNotAllowed();
  }

  /** A build answered: accepted while it runs, plain when its version was current. */
  private static ApiResponse building(Result<TemplateResponse> answered) {
    return answered instanceof Result.Success<TemplateResponse> success
            && success.value().status().state() == TemplateBuildService.State.BUILDING
        ? ApiResponse.fromAccepted(answered)
        : ApiResponse.from(answered);
  }

  /** {@code POST /v1/projects/{p}/template:save} with {@code {"note": ...}}. */
  private ApiResponse saveTemplate(Call call) throws IOException {
    if (!(call.body().get("note") instanceof String note)) {
      throw new IllegalArgumentException("The body describes what changed as {\"note\": ...}.");
    }
    return ApiResponse.from(operations.saveTemplate(call.project(), note));
  }

  /** {@code POST /v1/projects/{p}/workspaces} with {@code {"name": ...}}: the caller's own. */
  private ApiResponse createWorkspace(Call call) throws IOException {
    if (!(call.body().get("name") instanceof String name)) {
      throw new IllegalArgumentException("The body names the workspace as {\"name\": ...}.");
    }
    return ApiResponse.fromCreated(operations.createWorkspace(call.project(), name));
  }

  /**
   * A terminal ticket for the caller, issued for the credential it presented here; refused with its
   * own code on a box that offers no terminal over the network, so a client tells that from a
   * workspace that does not exist.
   */
  private ApiResponse terminalTicket(Call call) throws IOException {
    return ApiResponse.created(offered().issue(ApiAuth.credentialOf(call.exchange()), call.body()));
  }

  /** The caller's sessions in a workspace, which an app reattaches to. */
  private ApiResponse sessions(Call call) {
    var project = call.project();
    var name = call.param("workspace");
    var listed = operations.workspaces(project);
    if (listed instanceof Result.Failure<WorkspaceListResponse> refused) {
      return ApiResponse.error(refused);
    }
    var row =
        ((Result.Success<WorkspaceListResponse>) listed)
            .value().workspaces().stream()
                .filter(workspace -> workspace.name().equals(name))
                .findFirst()
                .orElseThrow(
                    () -> ApiException.of(ErrorCode.NOT_FOUND, Workspaces.absent(project, name)));
    var terminals =
        terminal
            .map(
                door ->
                    door.sessions(
                        ApiAuth.credentialOf(call.exchange()), project, name, row.started()))
            .orElse(WorkspaceSessionsResponse.NONE);
    return ApiResponse.ok(terminals.with(operations.chatListing().of(project, name)));
  }

  /**
   * {@code POST …/workspaces/{w}/chats} with {@code {"harness", "mode", "inside"}} and, where the
   * person chose one for the harness before, {@code "model"}.
   */
  private ApiResponse openChat(Call call) throws IOException {
    var body = call.body();
    if (!(body.getOrDefault("inside", false) instanceof Boolean inside)) {
      throw new IllegalArgumentException("inside must be true or false");
    }
    return ApiResponse.created(
        operations
            .chats()
            .open(
                call.project(),
                call.param("workspace"),
                text(body, "harness"),
                text(body, "mode"),
                text(body, "model"),
                inside,
                terminal.isPresent()));
  }

  /** {@code GET /v1/sessions/{id}/chat?after=<seq>}: the items after {@code seq}, long-polled. */
  private ApiResponse readChat(Call call) {
    long after;
    try {
      after = Long.parseLong(Objects.requireNonNullElse(call.query().get("after"), "0"));
    } catch (NumberFormatException notASeq) {
      throw new IllegalArgumentException(ChatHost.AFTER, notASeq);
    }
    return ApiResponse.ok(operations.chats().read(call.param("session"), after));
  }

  /**
   * {@code POST /v1/sessions/{id}/chat/messages} with {@code {"text", "client_id", "attachments"}}.
   */
  private ApiResponse sendChat(Call call) throws IOException {
    var body = call.body();
    return ApiResponse.ok(
        operations
            .chats()
            .send(
                call.param("session"),
                text(body, "text"),
                text(body, "client_id"),
                body.get("attachments")));
  }

  /** {@code POST /v1/sessions/{id}:end}: the chat's process ended and the chat marked ended. */
  private ApiResponse endChat(Call call) {
    operations.chats().end(call.param("session"));
    return ApiResponse.noContent();
  }

  /**
   * {@code POST /v1/sessions/{id}/chat/requests/{request}} with {@code {"decision", "message",
   * "answers"}}: the person's answer to their agent's request.
   */
  private ApiResponse answerChat(Call call) throws IOException {
    return ApiResponse.ok(
        operations
            .chats()
            .answers()
            .answer(call.param("session"), call.param("request"), call.body()));
  }

  /** {@code POST /v1/sessions/{id}/chat:interrupt}: the open turn stopped. */
  private ApiResponse interruptChat(Call call) {
    return ApiResponse.ok(operations.chats().answers().interrupt(call.param("session")));
  }

  /** {@code PUT /v1/sessions/{id}/chat/model} with {@code {"model"}}, between turns. */
  private ApiResponse setChatModel(Call call) throws IOException {
    return ApiResponse.ok(operations.chats().answers().model(call.param("session"), call.body()));
  }

  /** {@code PUT /v1/sessions/{id}/chat/mode} with {@code {"mode"}}, between turns. */
  private ApiResponse setChatMode(Call call) throws IOException {
    return ApiResponse.ok(operations.chats().answers().mode(call.param("session"), call.body()));
  }

  /** This runner's terminal door, refused on a runner that offers none over the network. */
  private TerminalTickets offered() {
    return terminal.orElseThrow(TerminalTickets::notOffered);
  }

  private ApiResponse createProject(Call call) throws IOException {
    return ApiResponse.fromCreated(operations.createProject(call.body()));
  }

  private ApiResponse logins(Call call) {
    return ApiResponse.ok(operations.logins().list(call.query().get("fde")));
  }

  /** Stores the caller's login from the body's {@code kind} and {@code value}, and only those. */
  private ApiResponse storeLogin(Call call) throws IOException {
    var body = call.body();
    return ApiResponse.ok(
        operations
            .logins()
            .store(
                call.param("harness"),
                call.param("name"),
                body.get("kind") instanceof String kind ? kind : null,
                body.get("value") instanceof String value ? value : null,
                call.query().get("fde")));
  }

  private ApiResponse useLogin(Call call) {
    return ApiResponse.ok(operations.logins().use(call.param("harness"), call.param("name")));
  }

  private ApiResponse removeLogin(Call call) {
    return ApiResponse.ok(
        operations
            .logins()
            .remove(call.param("harness"), call.param("name"), call.query().get("fde")));
  }

  /**
   * Reflects the authenticated caller back. Marked {@code Cache-Control: no-store} because the
   * response is per-credential session state.
   */
  private ApiResponse whoami(Call call) {
    var exchange = call.exchange();
    var actor = ApiAuth.actorOf(exchange);
    var shown = Whoami.of(actor);
    var response =
        new WhoamiResponse(
            actor.handle(),
            Objects.toString(exchange.getAttribute("token.name"), null),
            Objects.toString(exchange.getAttribute("token.displayName"), null),
            Objects.toString(exchange.getAttribute("token.email"), null),
            shown.role(),
            shown.capabilities(),
            SailVersion.version());
    return ApiResponse.ok(response).withHeader("Cache-Control", "no-store");
  }

  static ApiException methodNotAllowed() {
    return new ApiException(
        ErrorCode.METHOD_NOT_ALLOWED, "HTTP method is not allowed for this endpoint.");
  }

  static ApiException notFound() {
    return new ApiException(ErrorCode.NOT_FOUND, "API endpoint was not found.");
  }
}
