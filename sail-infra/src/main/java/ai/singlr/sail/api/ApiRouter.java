/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.SailVersion;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Whoami;
import ai.singlr.sail.api.RouteTable.Served;
import ai.singlr.sail.authority.WriteRefused;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.FilePicker;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.SpecStore;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.io.IOException;
import java.net.URI;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Supplier;
import java.util.stream.Collectors;

/**
 * The web API's routes, each declaring its {@link Gate} (A3), dispatched as every router dispatches
 * ({@link RouteTable#serve}): the first route whose pattern matches a request's path answers it, by
 * the route of that pattern that serves the request's method, or {@code 405} when none does; a path
 * no pattern matches is {@code 404}. A path is matched with its blank segments dropped, and a run's
 * log stream as sent. A route served before any credential is asked ({@link Gate.Unauthenticated})
 * answers first; every other request is authenticated and rate-limited, its path's project, spec or
 * room name checked, and then answered as its caller, the actor {@link ApiAuth} stamped, once the
 * router has applied the route's gate.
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

  private static final String SPEC = "spec";
  private static final String ROOM = "room";
  private static final String SINCE = "since";
  private static final String LIMIT = "limit";
  private static final String TAIL = "tail";
  private static final String CONFLICTS = "/v1/conflicts/";
  private static final String RESOLVE = "/resolve";
  private static final int DEFAULT_MESSAGES = 50;
  private static final int MAX_MESSAGES = 100;
  private static final int DEFAULT_TAIL = 200;
  private static final int MIN_TAIL = 1;
  private static final int MAX_TAIL = 5000;
  private static final int DEFAULT_RECENT = 100;
  private static final int MAX_SPEC_EVENTS = 1000;

  private final Operations operations;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final AgentLogStreamer agentStreamer;
  private final Optional<TerminalTickets> terminal;
  private final List<Route<Handler>> routes;

  /**
   * A router answering as the box {@code operations} stands for ({@link Operations#boxFde}): the
   * box the box gate decides on, and the box dispatch, the room seats and a run's provenance are
   * local to. {@code terminal} issues terminal tickets; with none, the ticket route answers as a
   * path no route serves.
   */
  public ApiRouter(
      Operations operations,
      ApiAuth auth,
      RateLimitGate rateLimits,
      AgentLogStreamer agentStreamer,
      Optional<TerminalTickets> terminal) {
    this.operations = operations;
    this.auth = auth;
    this.rateLimits = rateLimits;
    this.agentStreamer = Objects.requireNonNull(agentStreamer, "agentStreamer");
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
      return QueryParameters.from(uri).values();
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
        route(GET, "/v1/sync", box, this::syncStatus),
        route(POST, "/v1/sync", box, this::sync),
        route(GET, "/v1/conflicts", reads, this::conflicts),
        route(GET, "/v1/conflicts/{id...}", reads, this::conflict),
        route(POST, "/v1/conflicts/{id...}", Gate.decides(Action.CHANGE), this::resolveConflict),
        route(GET, "/v1/events", reads, this::specEvents),
        route(
            POST,
            "/v1/events",
            journal,
            call -> ApiResponse.from(operations.publishEvent(JsonBody.readEvent(call.exchange())))),
        route(GET, "/v1/changes", reads, this::changes),
        route(POST, "/v1/changes:wake", Gate.WAKES, this::wakeChanges),
        route(GET, "/v1/events/stats", box, this::eventBusStats),
        route(POST, "/v1/specs:prune", Gate.decides(Action.PRUNE), this::prune),
        route(GET, "/v1/specs:measures", reads, this::listMeasures),
        route(GET, "/v1/specs", reads, this::globalSpecs),
        route(POST, "/v1/specs", journal, this::createGlobalSpec),
        route(GET, "/v1/specs/board", reads, this::globalBoard),
        route(GET, "/v1/specs/{spec}", reads, call -> positioned(() -> globalSpec(call))),
        route(PUT, "/v1/specs/{spec}", journal, this::updateGlobalSpec),
        route(DELETE, "/v1/specs/{spec}", journal, this::deleteGlobalSpec),
        route(GET, "/v1/specs/{spec}/content", reads, this::globalSpecContent),
        route(PUT, "/v1/specs/{spec}/content", journal, this::setGlobalSpecContent),
        route(GET, "/v1/specs/{spec}/reviews", reads, this::reviewsForSpec),
        route(GET, "/v1/specs/{spec}/history", reads, this::globalSpecHistory),
        route(
            GET,
            "/v1/specs/{spec}/measures",
            Gate.decides(Action.READ_MEASURES),
            call -> ApiResponse.from(operations.specMeasures(call.param(SPEC)))),
        route(POST, "/v1/specs/{spec}/restore", journal, this::restoreGlobalSpec),
        route(POST, "/v1/specs/{spec}/followup", journal, this::createFollowupSpec),
        route(Route.ANY, "/v1/specs/{spec}/{sub}", unserved, ApiRouter::absent),
        route(GET, "/v1/rooms", reads, this::rooms),
        route(POST, "/v1/rooms", journal, this::createRoom),
        route(
            GET,
            "/v1/rooms/{room}",
            reads,
            call -> positioned(() -> ApiResponse.from(operations.room(call.param(ROOM))))),
        route(
            DELETE,
            "/v1/rooms/{room}",
            journal,
            call -> ApiResponse.from(operations.deleteRoom(call.param(ROOM)))),
        route(
            GET,
            "/v1/rooms/{room}/members",
            reads,
            call -> ApiResponse.from(operations.roomMembers(call.param(ROOM)))),
        route(POST, "/v1/rooms/{room}/members", Gate.decides(Action.DISPATCH), this::addRoomMember),
        route(
            DELETE,
            "/v1/rooms/{room}/members",
            Gate.decides(Action.DISPATCH),
            this::removeRoomMember),
        route(Route.ANY, "/v1/rooms/{room}/invite", unserved, ApiRouter::retiredInvite),
        route(GET, "/v1/rooms/{room}/messages", reads, this::roomMessages),
        route(POST, "/v1/rooms/{room}/messages", journal, this::postRoomMessage),
        route(Route.ANY, "/v1/rooms/{room}/{sub}", unserved, ApiRouter::absent),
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
        route(POST, "/v1/attention", Gate.ATTENDS, this::attend),
        route(Route.ANY, "/v1/attention", unserved, ApiRouter::absent),
        route(GET, "/v1/reviews/{review}", reads, this::reviewDetail),
        route(POST, "/v1/reviews/{review}/approve", journal, this::approveReview),
        route(POST, "/v1/reviews/{review}/dismiss/{finding}", journal, this::dismissFinding),
        route(POST, "/v1/terminal/tickets", Gate.TERMINAL, this::terminalTicket),
        route(Route.ANY, "/v1/terminal/tickets", unserved, ApiRouter::absent),
        route(GET, SESSION + "/chat", enterWorkspace, this::readChat),
        route(POST, SESSION + "/chat/messages", enterWorkspace, this::sendChat),
        route(POST, SESSION + ":end", enterWorkspace, this::endChat),
        route(POST, SESSION + "/chat/requests/{request}", enterWorkspace, this::answerChat),
        route(POST, SESSION + "/chat:interrupt", enterWorkspace, this::interruptChat),
        route(PUT, SESSION + "/chat/mode", enterWorkspace, this::setChatMode),
        route(PUT, SESSION + "/chat/model", enterWorkspace, this::setChatModel),
        route(Route.ANY, "/v1/sessions/{rest...}", unserved, ApiRouter::absent),
        route(GET, "/v1/runs", reads, this::runs),
        route(
            GET,
            "/v1/runs/{run}",
            reads,
            call -> ApiResponse.from(operations.run(call.param("run")))),
        route(GET, "/v1/runs/{run}/log", Gate.decides(Action.OPERATE_RUN), this::runLog),
        route(POST, "/v1/runs/{run}/stop", Gate.decides(Action.OPERATE_RUN), this::stopRun),
        route(GET, "/v1/runs/{run}/stream", Gate.decides(Action.OPERATE_RUN), this::streamRunLog),
        route(Route.ANY, "/v1/runs/{run}/stream", unserved, ApiRouter::refuseStreamMethod),
        route(GET, "/v1/projects", reads, call -> ApiResponse.from(operations.projects())),
        route(POST, "/v1/projects", journal, this::createProject),
        route(GET, PROJECT, reads, call -> ApiResponse.from(operations.project(call.project()))),
        route(
            GET,
            PROJECT + "/specs",
            reads,
            call -> positioned(() -> ApiResponse.from(operations.specs(call.project())))),
        route(GET, PROJECT + "/specs/{id}", reads, this::projectSpec),
        route(Route.ANY, PROJECT + "/specs/{id}/{rest...}", unserved, ApiRouter::malformed),
        route(POST, PROJECT + "/dispatch", Gate.decides(Action.DISPATCH), this::dispatch),
        route(Route.ANY, PROJECT + "/dispatch/{rest...}", unserved, ApiRouter::malformed),
        route(GET, PROJECT + "/agent", reads, this::agentStatus),
        route(POST, PROJECT + "/agent/report", reads, this::agentReport),
        route(Route.ANY, PROJECT + "/agent/{sub}/{rest...}", unserved, ApiRouter::malformed),
        route(
            GET,
            PROJECT + "/connect",
            reads,
            call -> ApiResponse.from(operations.connect(call.project()))),
        route(
            GET,
            PROJECT + "/snapshots",
            reads,
            call -> ApiResponse.from(operations.snapshots(call.project()))),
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
        route(
            DELETE,
            PROJECT + "/snapshots/{label}",
            Gate.decides(Action.RESTORE),
            this::deleteSnapshot),
        route(
            POST,
            PROJECT + "/snapshots/{label}/restore",
            Gate.decides(Action.RESTORE),
            this::restoreSnapshot),
        route(GET, PROJECT + "/files", reads, this::listFiles),
        route(GET, PROJECT + "/files/{path...}", reads, this::readFile),
        route(PUT, PROJECT + "/files/{path...}", journal, this::putFile),
        route(DELETE, PROJECT + "/files/{path...}", journal, this::removeFile),
        route(Route.ANY, PROJECT + "/files", unserved, this::unservedFile),
        route(Route.ANY, PROJECT + "/files/{path...}", unserved, this::unservedFile),
        route(POST, PROJECT + "/skills", box, this::shareSkill),
        route(DELETE, PROJECT + "/skills/{name}", Gate.decides(Action.SHARE), this::unshareSkill),
        route(POST, PROJECT + "/serve", Gate.decides(Action.SERVE), this::serve),
        route(
            DELETE,
            PROJECT + "/serve",
            Gate.decides(Action.SERVE),
            call -> ApiResponse.ok(operations.stack().stop(call.project()))),
        route(
            GET,
            PROJECT + "/ports",
            reads,
            call -> ApiResponse.ok(operations.stack().ports(call.project()))),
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
    try {
      var response =
          ScopedValue.where(SyncControl.NO_SYNC, noSyncRequested(exchange))
              .call(() -> route(exchange));
      if (response != null) {
        write(exchange, response);
      }
    } catch (ApiException e) {
      write(exchange, ApiResponse.error(e.failure()));
    } catch (WriteRefused e) {
      write(exchange, ApiResponse.error(Refusals.exception(e.refusal()).failure()));
    } catch (IllegalArgumentException e) {
      write(exchange, ApiResponse.error(ApiException.of(ErrorCode.INVALID_REQUEST, e).failure()));
    } catch (Exception e) {
      ApiLog.unexpected(exchange.getRequestMethod() + " " + exchange.getRequestURI().getPath(), e);
      write(
          exchange,
          ApiResponse.error(
              e instanceof Remedied
                  ? ApiException.of(ErrorCode.INTERNAL, e).failure()
                  : new Result.Failure<>(
                      ErrorCode.INTERNAL,
                      "sail API request failed.",
                      Remedy.of("Check sail API logs."),
                      null,
                      e)));
    } finally {
      exchange.close();
    }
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
   * Refuses a project, spec or room name the path addresses that is not one, before anything is
   * asked of it: its method, or what lies below it.
   */
  private static void requireValidNames(Map<String, String> params) {
    Optional.ofNullable(params.get("project")).ifPresent(NameValidator::requireValidProjectName);
    Optional.ofNullable(params.get(SPEC)).ifPresent(NameValidator::requireValidSpecId);
    Optional.ofNullable(params.get(ROOM)).ifPresent(NameValidator::requireValidSpecId);
  }

  /**
   * {@code uri}'s path as the table matches it: with no blank segment and no trailing slash, except
   * that a run's log stream is matched as sent, whatever its run segment holds, and a path only its
   * blank segments make a stream is matched as sent too, which no route serves.
   */
  static String canonical(URI uri) {
    var path = Objects.requireNonNullElse(uri.getPath(), "");
    if (AgentLogStreamer.isStreamPath(path)) {
      return path.replaceAll("/+$", "");
    }
    var collapsed =
        Arrays.stream(path.split("/"))
            .filter(segment -> !segment.isBlank())
            .collect(Collectors.joining("/", "/", ""));
    return AgentLogStreamer.isStreamPath(collapsed) ? path : collapsed;
  }

  private ApiResponse health(Call call) {
    return ApiResponse.from(operations.health());
  }

  private ApiResponse syncStatus(Call call) {
    return ApiResponse.ok(SyncViews.status(operations.syncStatus()));
  }

  private ApiResponse sync(Call call) throws Exception {
    var main = text(call.body(), "main");
    return ApiResponse.ok(SyncViews.round(operations.sync(new SyncRequest(main))));
  }

  private ApiResponse conflicts(Call call) {
    return ApiResponse.ok(SyncViews.conflicts(operations.conflicts()));
  }

  /**
   * A parked conflict, by the id its URL names as sent: a file conflict's id is the file's path,
   * whitespace segments and all.
   */
  private ApiResponse conflict(Call call) {
    var query = call.query();
    var type = query.get("type");
    var id = call.uri().getPath().substring(CONFLICTS.length());
    if (Boolean.parseBoolean(query.get("template"))) {
      return ApiResponse.ok(Map.of("template", operations.conflictMergeTemplate(type, id)));
    }
    var conflict = operations.conflict(type, id);
    if (conflict == null) {
      throw notFound();
    }
    return ApiResponse.ok(SyncViews.conflict(conflict));
  }

  /** {@code POST /v1/conflicts/{id}/resolve}; a POST to a conflict that names no resolve is 405. */
  private ApiResponse resolveConflict(Call call) throws IOException {
    var path = call.uri().getPath();
    if (!path.endsWith(RESOLVE) || !call.param("id").contains("/")) {
      throw methodNotAllowed();
    }
    var id = path.substring(CONFLICTS.length(), path.length() - RESOLVE.length());
    var body = call.body();
    var strategy = text(body, "strategy");
    if (strategy == null) {
      throw new IllegalArgumentException("resolution strategy is required");
    }
    var resolution =
        new Resolution(
            Resolution.Strategy.valueOf(strategy.toUpperCase(Locale.ROOT)), text(body, "merged"));
    return ApiResponse.ok(
        SyncViews.conflict(operations.resolveConflict(call.query().get("type"), id, resolution)));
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
   * {@code DELETE /v1/projects/{p}/snapshots/{label}} and {@code POST
   * .../snapshots/{label}/restore} are accepted asynchronously (202); their completion arrives as
   * {@code snapshot_deleted} / {@code snapshot_restored} events on the stream, so no client ever
   * holds a request open for a mutation that can outlive its timeout.
   */
  private ApiResponse deleteSnapshot(Call call) {
    return ApiResponse.fromAccepted(operations.deleteSnapshot(call.project(), call.param("label")));
  }

  private ApiResponse restoreSnapshot(Call call) {
    return ApiResponse.fromAccepted(
        operations.restoreSnapshot(call.project(), call.param("label"), operations.boxFde()));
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
   * (the folder's own name when absent): the door a person outside the container shares one by. It
   * reads a container on this box, so it is operating the box (its own person or an admin, the
   * route's gate) as well as sharing in the project, which the operation decides; both before the
   * folder is read. Removing a skill reads no container, and is Share alone.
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

  /**
   * {@code POST} brings the project's stack up and answers when every declared port listens or its
   * process exits, or {@code timeout} seconds (default 60) have passed.
   */
  private ApiResponse serve(Call call) throws Exception {
    var project = call.project();
    var timeout = call.query().getOrDefault("timeout", "60");
    return ApiResponse.ok(operations.stack().serve(project, Duration.ofSeconds(seconds(timeout))));
  }

  /** {@code value} as whole seconds, refused with the field named when it is not one. */
  static long seconds(String value) {
    try {
      return Long.parseLong(value.strip());
    } catch (NumberFormatException notSeconds) {
      throw new IllegalArgumentException("timeout must be whole seconds, got: " + value);
    }
  }

  private ApiResponse projectSpec(Call call) {
    var id = call.param("id");
    NameValidator.requireValidSpecId(id);
    return positioned(() -> ApiResponse.from(operations.spec(call.project(), id)));
  }

  /**
   * What {@code read} answers, with the {@link ChangeFeed#SEQ_HEADER} it was read at: reading the
   * feed from it then misses nothing the answer does not hold.
   */
  private ApiResponse positioned(Supplier<ApiResponse> read) {
    var positioned = operations.changes().at(read);
    return positioned.value().withHeader(ChangeFeed.SEQ_HEADER, positioned.position());
  }

  private ApiResponse changes(Call call) {
    return ChangeFeed.answer(operations.changes(), call.query());
  }

  /**
   * Wakes every stream waiting on the change feed: how a process that wrote the box's database
   * tells the server, whose streams see only its own commits. It carries nothing back.
   */
  private ApiResponse wakeChanges(Call call) {
    operations.changes().wake();
    return ApiResponse.ok(Map.of("woken", true));
  }

  /** A path below a resource that has none, which names no method that could serve it. */
  private static ApiResponse malformed(Call call) {
    throw methodNotAllowed();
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

  /**
   * The caller's sessions in a workspace, which an app reattaches to: the terminals the terminal
   * host would let the caller's own credential attach to, so a member lists nothing of another
   * person's, and the caller's own chats, an admin's too, in one list. The workspace is looked up
   * first as its list reads it, so a project the caller may not read, or a workspace this runner
   * does not hold, is not found; and a terminal made before the workspace's own instance was, in an
   * earlier one of its name, is not listed. On a box that offers no terminal over the network the
   * listing is the caller's chats alone; with a terminal door, its host's refusal, an unreachable
   * host's too, refuses the whole answer, since a list without its live terminals would say they
   * are gone.
   */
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
   * person chose one for the harness before, {@code "model"}: a chat of the caller's in their
   * workspace, started as a pty agent is; a harness with no chat is sent to a terminal only where
   * this runner has its door.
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
   * {@code POST /v1/sessions/{id}/chat/messages} with {@code {"text", "client_id", "attachments"}}:
   * the id the client made for the message, optional, a send again under it answered as the first;
   * and the paths of what it uploaded to the chat's drops folder, optional.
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

  private ApiResponse dispatch(Call call) throws IOException {
    var project = call.project();
    return ApiResponse.from(
        operations.dispatch(
            project, JsonBody.readDispatchRequest(call.exchange()), operations.boxFde()));
  }

  private ApiResponse createProject(Call call) throws IOException {
    return ApiResponse.fromCreated(operations.createProject(call.body()));
  }

  private ApiResponse agentStatus(Call call) {
    return ApiResponse.from(operations.agentStatus(call.project(), operations.boxFde()));
  }

  private ApiResponse agentReport(Call call) {
    return ApiResponse.from(operations.agentReport(call.project(), operations.boxFde()));
  }

  private ApiResponse rooms(Call call) {
    return positioned(() -> ApiResponse.from(operations.rooms(call.query().get("project"))));
  }

  private ApiResponse createRoom(Call call) throws IOException {
    return ApiResponse.fromCreated(
        operations.createRoom(RoomCreateRequest.fromMap(call.body()), operations.boxFde()));
  }

  private ApiResponse addRoomMember(Call call) throws IOException {
    var roomId = call.param(ROOM);
    return ApiResponse.from(
        operations.addRoomMember(roomId, EngageRequest.fromMap(call.body()), operations.boxFde()));
  }

  private ApiResponse removeRoomMember(Call call) {
    return ApiResponse.from(operations.removeRoomMember(call.param(ROOM), operations.boxFde()));
  }

  /**
   * The retired one-shot invite door answers with a pointed 404, so an old client learns where the
   * verb went.
   */
  private static ApiResponse retiredInvite(Call call) {
    throw new ApiException(
        ErrorCode.NOT_FOUND,
        "Room invites are retired: each room verb maps to one primitive.",
        "Add a member (POST /v1/rooms/{id}/members) to converse, or dispatch a spec to"
            + " delegate work.");
  }

  private ApiResponse roomMessages(Call call) {
    var roomId = call.param(ROOM);
    var params = call.query();
    var limit = clampedLimit(params.get(LIMIT), DEFAULT_MESSAGES, MAX_MESSAGES);
    return positioned(
        () ->
            ApiResponse.from(
                operations.roomMessages(roomId, params.get("before"), params.get("after"), limit)));
  }

  /** A post is the caller's: the message rule decides it as the journal records it. */
  private ApiResponse postRoomMessage(Call call) throws IOException {
    var roomId = call.param(ROOM);
    return ApiResponse.fromCreated(
        operations.postRoomMessage(
            roomId,
            SpecMessageRequest.fromMap(JsonBody.readMessageMap(call.exchange())),
            ApiAuth.actorOf(call.exchange()).handle()));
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
   * A focus heartbeat: the body names the conversation, and only that; a person or a time it names
   * is not read, since the server stamps both (M6).
   */
  private ApiResponse attend(Call call) throws IOException {
    var conversation = JsonBody.readMap(call.exchange()).get("conversation");
    if (!(conversation instanceof String named) || named.isBlank()) {
      throw new ApiException(
          ErrorCode.BAD_REQUEST,
          "Name the conversation the view is focused on.",
          "Send {\"conversation\": \"<room or spec id>\"}.");
    }
    return ApiResponse.from(operations.attend(named));
  }

  private ApiResponse globalSpecs(Call call) {
    return positioned(() -> ApiResponse.from(operations.globalSpecs(specFilter(call))));
  }

  private ApiResponse listMeasures(Call call) {
    var params = call.query();
    return ApiResponse.from(
        operations.listMeasures(
            specFilter(call), params.get("done_since"), params.get("done_until")));
  }

  /** The specs a list request names, as {@code GET /v1/specs} and its measures read them. */
  private SpecStore.SpecFilter specFilter(Call call) {
    var params = call.query();
    return new SpecStore.SpecFilter(
        params.get("project"),
        params.get("status"),
        resolveAssignee(params.get("assignee"), caller(call.exchange())),
        params.get("repo"),
        params.get("q"));
  }

  private ApiResponse createGlobalSpec(Call call) throws IOException {
    return ApiResponse.fromCreated(
        operations.createGlobalSpec(SpecCreateRequest.fromMap(call.body())));
  }

  private ApiResponse globalBoard(Call call) {
    return positioned(() -> ApiResponse.from(operations.globalBoard(call.query().get("project"))));
  }

  private ApiResponse updateGlobalSpec(Call call) throws IOException {
    var specId = call.param(SPEC);
    checkIfMatch(call.exchange(), specId);
    return ApiResponse.from(
        operations.updateGlobalSpec(specId, SpecUpdateRequest.fromMap(call.body())));
  }

  private ApiResponse deleteGlobalSpec(Call call) {
    var specId = call.param(SPEC);
    checkIfMatch(call.exchange(), specId);
    return ApiResponse.from(operations.deleteGlobalSpec(specId));
  }

  private ApiResponse globalSpecContent(Call call) {
    return ApiResponse.from(operations.globalSpecContent(call.param(SPEC)));
  }

  private ApiResponse setGlobalSpecContent(Call call) throws IOException {
    var specId = call.param(SPEC);
    checkIfMatch(call.exchange(), specId);
    return ApiResponse.from(
        operations.setGlobalSpecContent(specId, SpecContentRequest.fromMap(call.body())));
  }

  private ApiResponse reviewsForSpec(Call call) {
    return ApiResponse.from(operations.reviewsForSpec(call.param(SPEC)));
  }

  private ApiResponse globalSpecHistory(Call call) {
    return ApiResponse.from(operations.globalSpecHistory(call.param(SPEC)));
  }

  private ApiResponse restoreGlobalSpec(Call call) throws IOException {
    var specId = call.param(SPEC);
    return ApiResponse.from(
        operations.restoreGlobalSpec(specId, SpecRestoreRequest.fromMap(call.body())));
  }

  private ApiResponse createFollowupSpec(Call call) throws IOException {
    var specId = call.param(SPEC);
    return ApiResponse.fromCreated(
        operations.createFollowupSpec(specId, FollowupCreateRequest.fromMap(call.body())));
  }

  private ApiResponse prune(Call call) throws IOException {
    return ApiResponse.from(operations.pruneSpecs(PruneRequest.fromMap(call.body())));
  }

  private ApiResponse reviewDetail(Call call) {
    return ApiResponse.from(operations.reviewDetail(call.param("review")));
  }

  private ApiResponse approveReview(Call call) {
    return ApiResponse.from(operations.approveReview(call.param("review")));
  }

  private ApiResponse dismissFinding(Call call) {
    return ApiResponse.from(operations.dismissFinding(call.param("review"), call.param("finding")));
  }

  /**
   * {@code GET /v1/events?spec=<id>[&since=<eventId>][&limit=]} is the spec-scoped history read:
   * {@code spec} is required for this route shape (what changed box-wide is {@code /v1/changes}),
   * {@code since} is the exclusive monotonic event-id cursor for gap-fill after an SSE reconnect,
   * and {@code limit} is clamped rather than rejected.
   */
  private ApiResponse specEvents(Call call) {
    var params = call.query();
    var specId = params.get(SPEC);
    if (Strings.isBlank(specId)) {
      throw new ApiException(
          ErrorCode.INVALID_REQUEST,
          "spec query parameter is required.",
          "Use GET /v1/events?spec=<id> for a spec's history, or GET /v1/changes?since=<seq>"
              + " for what changed.");
    }
    NameValidator.requireValidSpecId(specId);
    return ApiResponse.from(
        operations.specEvents(
            specId,
            sinceOf(params.get(SINCE)),
            clampedLimit(params.get(LIMIT), DEFAULT_RECENT, MAX_SPEC_EVENTS)));
  }

  private ApiResponse eventBusStats(Call call) {
    return ApiResponse.from(operations.eventBusStats());
  }

  private static Long sinceOf(String value) {
    if (Strings.isBlank(value)) {
      return null;
    }
    try {
      var since = Long.parseLong(value);
      if (since < 0) {
        throw new NumberFormatException();
      }
      return since;
    } catch (NumberFormatException e) {
      throw new ApiException(ErrorCode.INVALID_REQUEST, "since must be a non-negative integer.");
    }
  }

  private ApiResponse runs(Call call) {
    var params = call.query();
    return ApiResponse.from(operations.runs(params.get("project"), params.get(SPEC)));
  }

  /**
   * A run's log and its stop pass this box's handle so the operation's provenance guard can refuse
   * a run that executed elsewhere.
   */
  private ApiResponse runLog(Call call) {
    return ApiResponse.from(
        operations.runLog(
            call.param("run"), QueryParameters.from(call.uri()).tail(), operations.boxFde()));
  }

  private ApiResponse stopRun(Call call) {
    return ApiResponse.from(operations.stopRun(call.param("run"), operations.boxFde()));
  }

  /** The run's log as a stream, which {@link AgentLogStreamer} answers and closes itself. */
  private ApiResponse streamRunLog(Call call) throws IOException {
    agentStreamer.stream(call.exchange(), call.param("run"));
    return null;
  }

  private static ApiResponse refuseStreamMethod(Call call) throws IOException {
    AgentLogStreamer.refuseMethod(call.exchange());
    return null;
  }

  /** Whether the caller sent the {@code --no-sync} opt-out header for this request. */
  private static boolean noSyncRequested(HttpExchange exchange) {
    return "true"
        .equalsIgnoreCase(exchange.getRequestHeaders().getFirst(SyncControl.NO_SYNC_HEADER));
  }

  /**
   * Resolves the {@code assignee} filter value, expanding the sentinel {@code "me"} to the acting
   * principal so {@code spec list --assignee me} returns the caller's own specs. Left unchanged
   * when the actor is unknown, or for any other value.
   */
  static String resolveAssignee(String assignee, String actor) {
    return "me".equals(assignee) && actor != null ? actor : assignee;
  }

  /**
   * Reflects the authenticated caller back: {@code fde} is present only for a credential that acts
   * as an FDE, {@code name} is the credential's name, and {@code display_name} and {@code email}
   * are present only on a passkey session (the {@link SessionAwareAuth} path resolves the FDE
   * record). Its role and capabilities are {@link Whoami}'s view of the caller, so clients gate UI
   * on a capability rather than a hardcoded role→power map. Marked {@code Cache-Control: no-store}
   * because the response is per-credential session state.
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

  /**
   * Who {@code me} names in a list filter: the caller's FDE when it acts as one, otherwise the
   * token's name (a machine credential).
   */
  private static String caller(HttpExchange exchange) {
    var fde = ApiAuth.actorOf(exchange).handle();
    if (fde != null) {
      return fde;
    }
    var name = exchange.getAttribute("token.name");
    return name == null ? null : name.toString();
  }

  private static int clampedLimit(String value, int fallback, int maximum) {
    if (Strings.isBlank(value)) {
      return fallback;
    }
    try {
      return Math.clamp(Integer.parseInt(value), 1, maximum);
    } catch (NumberFormatException e) {
      throw new ApiException(ErrorCode.BAD_REQUEST, "limit must be an integer");
    }
  }

  private static ApiException methodNotAllowed() {
    return new ApiException(
        ErrorCode.METHOD_NOT_ALLOWED, "HTTP method is not allowed for this endpoint.");
  }

  static ApiException notFound() {
    return new ApiException(ErrorCode.NOT_FOUND, "API endpoint was not found.");
  }

  /**
   * Loads a spec and returns the response with an {@code ETag} header set to its {@code updated_at}
   * timestamp. Clients echo that value back via {@code If-Match} on subsequent {@code PUT}/{@code
   * DELETE} to get optimistic-concurrency protection — the server rejects the write with {@code 412
   * Precondition Failed} if anyone modified the row in the meantime.
   */
  /**
   * A spec's detail, with its measures when asked; a measured detail carries no ETag, since its
   * measures change with rows the spec's {@code updated_at} does not follow.
   */
  private ApiResponse globalSpec(Call call) {
    var specId = call.param(SPEC);
    return SpecMeasures.asked(call.query().get("measures"))
        ? ApiResponse.from(operations.measuredSpec(specId))
        : withEtag(operations.globalSpec(specId));
  }

  private static ApiResponse withEtag(Result<GlobalSpecDetailResponse> result) {
    var response = ApiResponse.from(result);
    if (result instanceof Result.Success<?> success
        && success.value() instanceof GlobalSpecDetailResponse detail) {
      var etag = etagOf(detail.spec().updatedAt());
      if (etag != null) {
        return response.withHeader("ETag", etag);
      }
    }
    return response;
  }

  /**
   * Enforces optimistic-concurrency when the caller sent {@code If-Match}. Absent header = no
   * check, last-write-wins (preserves CLI ergonomics). Present header must equal the current spec's
   * {@code updated_at}, otherwise the write is rejected with {@code 412}.
   */
  private void checkIfMatch(HttpExchange exchange, String specId) {
    var ifMatchHeaders = exchange.getRequestHeaders().get("If-Match");
    if (ifMatchHeaders == null || ifMatchHeaders.isEmpty()) {
      return;
    }
    var ifMatch = ifMatchHeaders.getFirst();
    if (Strings.isBlank(ifMatch) || "*".equals(ifMatch.trim())) {
      return;
    }
    var detail = operations.globalSpec(specId);
    if (detail instanceof Result.Failure<?> failure) {
      throw ApiException.of(failure);
    }
    var current = ((Result.Success<GlobalSpecDetailResponse>) detail).value();
    var currentEtag = etagOf(current.spec().updatedAt());
    if (!ifMatch.trim().equals(currentEtag)) {
      throw new ApiException(
          ErrorCode.PRECONDITION_FAILED,
          "Spec '" + specId + "' was modified by another writer.",
          "Re-GET the spec, replay your changes against the fresh ETag, then retry.");
    }
  }

  private static String etagOf(String updatedAt) {
    if (Strings.isBlank(updatedAt)) {
      return null;
    }
    return "\"" + updatedAt + "\"";
  }

  private static void write(HttpExchange exchange, ApiResponse response) throws IOException {
    var headers = exchange.getResponseHeaders();
    headers.set("Content-Type", "application/json; charset=utf-8");
    for (var entry : response.headers().entrySet()) {
      headers.set(entry.getKey(), entry.getValue());
    }
    if (response.status() == 304 || response.status() == 204) {
      exchange.sendResponseHeaders(response.status(), -1);
      return;
    }
    if (response.content() != null) {
      try (var input = response.content()) {
        var size = Long.parseLong(response.headers().get("Content-Length"));
        exchange.sendResponseHeaders(response.status(), size == 0 ? -1 : size);
        try (var output = exchange.getResponseBody()) {
          input.transferTo(output);
        }
      }
      return;
    }
    var body =
        YamlUtil.dumpJson(new LinkedHashMap<>(response.body())).getBytes(StandardCharsets.UTF_8);
    exchange.sendResponseHeaders(response.status(), body.length == 0 ? -1 : body.length);
    try (var output = exchange.getResponseBody()) {
      output.write(body);
    }
  }

  private record QueryParameters(Map<String, String> values) {
    static QueryParameters from(URI uri) {
      var query = uri.getRawQuery();
      if (Strings.isBlank(query)) {
        return new QueryParameters(Map.of());
      }
      var values = new LinkedHashMap<String, String>();
      for (var part : query.split("&")) {
        var separator = part.indexOf('=');
        var name = separator >= 0 ? part.substring(0, separator) : part;
        var value = separator >= 0 ? part.substring(separator + 1) : "";
        values.put(decode(name), decode(value));
      }
      return new QueryParameters(values);
    }

    int tail() {
      var value = values.get(TAIL);
      if (value == null) {
        return DEFAULT_TAIL;
      }
      try {
        var tail = Integer.parseInt(value);
        if (tail >= MIN_TAIL && tail <= MAX_TAIL) {
          return tail;
        }
      } catch (NumberFormatException ignored) {
      }
      throw new ApiException(ErrorCode.INVALID_TAIL, "tail must be between 1 and 5000.");
    }

    private static String decode(String value) {
      return URLDecoder.decode(value, StandardCharsets.UTF_8);
    }
  }
}
