/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.api.RouteTable.Served;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ChannelCandidates;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TaskBoard;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.io.IOException;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * HTTP router for channels, members, a channel's Environment, threads, participants, messages, a
 * thread's computer, the inbox and {@code GET /v1/me}. Mounted beside {@link ApiRouter} on {@code
 * /v1/me}, {@code /v1/channels}, {@code /v1/threads} and {@code /v1/inbox}; shares {@link
 * ApiExchange}'s error ladder and response writer and declares {@link Gate#MEMBERSHIP} on every
 * route but a thread's terminal and files tickets, which declare {@link Gate#TERMINAL}, the
 * terminal door's own gate.
 */
public final class MessagingRouter implements HttpHandler, RouteTable {

  private static final String GET = "GET";
  private static final String POST = "POST";
  private static final String PUT = "PUT";
  private static final String PATCH = "PATCH";
  private static final String DELETE = "DELETE";

  private static final String CHANNEL = "/v1/channels/{channel}";
  private static final String THREAD = "/v1/threads/{thread}";
  private static final String INBOX = "/v1/inbox";

  /**
   * The stores, stream log and fan-out hub a {@link MessagingRouter} and {@link StreamHandler}
   * share, built once from the box's database.
   */
  public record Stores(
      FdeStore fdes,
      StreamLog streamLog,
      StreamHub hub,
      ChannelStore channels,
      ChannelCandidates candidates,
      ThreadStore threads,
      ThreadMessages messages,
      ThreadAgents agents,
      TaskStore tasks,
      TaskBoard board,
      InboxStore inbox,
      ComputerStore computers,
      EnvironmentStore environments,
      RunnerStore runners,
      InstantSource clock) {

    private static final InstantSource SYSTEM_CLOCK = InstantSource.system();

    public Stores {
      Objects.requireNonNull(fdes, "fdes");
      Objects.requireNonNull(streamLog, "streamLog");
      Objects.requireNonNull(hub, "hub");
      Objects.requireNonNull(channels, "channels");
      Objects.requireNonNull(candidates, "candidates");
      Objects.requireNonNull(threads, "threads");
      Objects.requireNonNull(messages, "messages");
      Objects.requireNonNull(agents, "agents");
      Objects.requireNonNull(tasks, "tasks");
      Objects.requireNonNull(board, "board");
      Objects.requireNonNull(inbox, "inbox");
      Objects.requireNonNull(computers, "computers");
      Objects.requireNonNull(environments, "environments");
      Objects.requireNonNull(runners, "runners");
      Objects.requireNonNull(clock, "clock");
    }

    public static Stores open(Sqlite db) {
      return open(db, new StreamHub(StreamHub.Limits.DEFAULT), SYSTEM_CLOCK);
    }

    static Stores open(Sqlite db, StreamHub hub, InstantSource clock) {
      Objects.requireNonNull(db, "db");
      Objects.requireNonNull(hub, "hub");
      Objects.requireNonNull(clock, "clock");
      db.streamListener(hub);
      var log = new StreamLog(db, hub);
      return new Stores(
          new FdeStore(db),
          log,
          hub,
          new ChannelStore(db, log),
          new ChannelCandidates(db, log),
          new ThreadStore(db, log),
          new ThreadMessages(db, log),
          new ThreadAgents(db, log),
          new TaskStore(db, log, clock),
          new TaskBoard(db, log),
          new InboxStore(db, log, clock),
          new ComputerStore(db, log, clock),
          new EnvironmentStore(db, log, clock),
          new RunnerStore(db, log, clock),
          clock);
    }
  }

  /**
   * Seam through which messaging endpoints trigger and inspect agent turns ({@link ThreadTurns}
   * when a chat engine is wired, or {@link #none(Stores)} when routes run without one).
   */
  public interface Turns {

    void posted(String threadId, String authorId, boolean now);

    void settle();

    Positioned<ThreadStore.Thread> interrupt(String personId, String threadId);

    Map<String, Object> turnOf(ThreadStore.Thread thread);

    ThreadTurns.Steps steps(String personId, String threadId, String messageId, long after);

    ChannelStore.Flagged<Created<ThreadMessages.Message>> answer(
        String personId, String threadId, String messageId, String clientId, ChatWire.Reply reply);

    /**
     * Whether workspace {@code workspace} of {@code project} is still {@code ownerId}'s, as a
     * thread keeps its computer: not once it is gone, or its name is another person's; and, for
     * thread {@code threadId}'s own computer (null for a shared one), only while labelled for it.
     */
    boolean holds(String ownerId, String project, String workspace, String threadId);

    /** The owner's doors of a thread's computer ({@link ComputerDoors}). */
    ComputerDoors computers();

    static Turns none(Stores stores) {
      return new NoTurns(stores);
    }
  }

  private static final class NoTurns implements Turns {
    private final Stores stores;

    private NoTurns(Stores stores) {
      this.stores = Objects.requireNonNull(stores, "stores");
    }

    @Override
    public void posted(String threadId, String authorId, boolean now) {}

    @Override
    public void settle() {}

    /** No turns, so no workspace: no thread's computer is held here. */
    @Override
    public boolean holds(String ownerId, String project, String workspace, String threadId) {
      return false;
    }

    /** No turns, so no computers: the thread's owner is told this server makes none. */
    @Override
    public ComputerDoors computers() {
      return ComputerDoors.none(stores);
    }

    @Override
    public Positioned<ThreadStore.Thread> interrupt(String personId, String threadId) {
      return TurnRunner.authorizeInterrupt(stores, personId, threadId);
    }

    @Override
    public Map<String, Object> turnOf(ThreadStore.Thread thread) {
      return Map.of();
    }

    @Override
    public ThreadTurns.Steps steps(String personId, String threadId, String messageId, long after) {
      stores.threads().thread(personId, threadId);
      throw MessagingNotFoundException.steps();
    }

    @Override
    public ChannelStore.Flagged<Created<ThreadMessages.Message>> answer(
        String personId, String threadId, String messageId, String clientId, ChatWire.Reply reply) {
      stores.threads().thread(personId, threadId);
      throw MessagingNotFoundException.ask();
    }
  }

  private final MessagingEndpoints endpoints;
  private final ComputerEndpoints computerEndpoints;
  private final TaskEndpoints taskEndpoints;
  private final InboxEndpoints inboxEndpoints;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final List<Route<MessagingEndpoints.Endpoint>> routes;

  public MessagingRouter(Stores stores, ApiAuth auth, RateLimitGate rateLimits) {
    this(
        stores,
        Turns.none(stores),
        Environments.withoutEngine(stores),
        Optional.empty(),
        auth,
        rateLimits);
  }

  /**
   * The routes over {@code stores}, channels' Environments through {@code environments}, a thread's
   * terminal tickets through {@code terminal}.
   */
  public MessagingRouter(
      Stores stores,
      Turns turns,
      Environments environments,
      Optional<TerminalTickets> terminal,
      ApiAuth auth,
      RateLimitGate rateLimits) {
    this.endpoints = new MessagingEndpoints(stores, turns);
    this.computerEndpoints = new ComputerEndpoints(stores, turns, terminal);
    this.taskEndpoints = new TaskEndpoints(stores.tasks(), stores.board());
    this.inboxEndpoints = new InboxEndpoints(stores.inbox());
    this.auth = Objects.requireNonNull(auth, "auth");
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    this.routes = table(environments, terminal);
  }

  @Override
  public List<Route<?>> routes() {
    return List.copyOf(routes);
  }

  @Override
  public void handle(HttpExchange exchange) throws IOException {
    ApiExchange.handle(exchange, () -> route(exchange));
  }

  private ApiResponse route(HttpExchange exchange) throws Exception {
    auth.require(exchange);
    rateLimits.require(exchange);
    var path = ApiRouter.canonical(exchange.getRequestURI());
    return switch (RouteTable.serve(routes, exchange.getRequestMethod(), path)) {
      case Served.NotFound<MessagingEndpoints.Endpoint> none -> throw ApiRouter.notFound();
      case Served.MethodNotAllowed<MessagingEndpoints.Endpoint> wrong ->
          throw ApiRouter.methodNotAllowed();
      case Served.Match<MessagingEndpoints.Endpoint>(var route, var params) -> {
        var actor = ApiAuth.actorOf(exchange);
        yield Actor.call(
            actor,
            () -> {
              route.gate().admit(actor);
              return endpoints.invoke(route.handler(), exchange, params);
            });
      }
    };
  }

  /**
   * A member removed from a channel, or leaving it, may be the editor of its template's open edit:
   * {@code environments} stops a template its editor no longer types in.
   */
  private MessagingEndpoints.Endpoint removingMember(Environments environments) {
    return (personId, exchange, params) -> {
      var removed = endpoints.removeMember(personId, exchange, params);
      environments.membersChanged();
      return removed;
    };
  }

  private List<Route<MessagingEndpoints.Endpoint>> table(
      Environments environments, Optional<TerminalTickets> terminal) {
    var environment = new EnvironmentEndpoints(environments);
    var template = new TemplateEndpoints(environments, terminal);
    var ofTemplate = CHANNEL + "/environment/template";
    var membership = Gate.MEMBERSHIP;
    var writes = Gate.MEMBERSHIP_WRITES;
    return List.of(
        route(GET, "/v1/me", membership, endpoints::me),
        route(PATCH, "/v1/server", Gate.PEOPLE, endpoints::updateServer),
        route(GET, "/v1/tasks", membership, taskEndpoints::tasks),
        route(GET, "/v1/running", membership, computerEndpoints::running),
        route(GET, "/v1/terminals", membership, computerEndpoints::terminals),
        route(POST, "/v1/channels", writes, endpoints::createChannel),
        route(POST, CHANNEL + ":read", membership, endpoints::readChannel),
        route(PATCH, CHANNEL, writes, endpoints::updateChannel),
        route(GET, CHANNEL + "/members", membership, endpoints::members),
        route(GET, CHANNEL + "/candidates", writes, endpoints::candidates),
        route(POST, CHANNEL + "/members", writes, endpoints::addMember),
        route(DELETE, CHANNEL + "/members/{id}", writes, removingMember(environments)),
        route(GET, CHANNEL + "/threads", membership, endpoints::threads),
        route(POST, CHANNEL + "/threads", writes, endpoints::createThread),
        route(GET, CHANNEL + "/board", membership, taskEndpoints::board),
        route(GET, CHANNEL + "/environment", membership, environment::read),
        route(PUT, CHANNEL + "/environment", writes, environment::change),
        route(POST, ofTemplate + ":build", writes, template::build),
        route(POST, ofTemplate + ":edit", writes, template::edit),
        route(POST, ofTemplate + ":save", writes, template::save),
        route(POST, ofTemplate + ":discard", writes, template::discard),
        route(POST, ofTemplate + ":take-over", writes, template::takeOver),
        route(POST, ofTemplate + "/terminal:ticket", Gate.TERMINAL, template::terminalTicket),
        route(POST, THREAD + "/participants", writes, endpoints::addParticipant),
        route(DELETE, THREAD + "/participants/{id}", writes, endpoints::removeParticipant),
        route(POST, THREAD + "/agents", writes, endpoints::addAgent),
        route(DELETE, THREAD + "/agents/{id}", writes, endpoints::removeAgent),
        route(PUT, THREAD + "/direct", writes, endpoints::setDirect),
        route(PUT, THREAD + "/task", writes, taskEndpoints::put),
        route(DELETE, THREAD + "/task", writes, taskEndpoints::remove),
        route(POST, THREAD + "/task:claim", writes, taskEndpoints::claim),
        route(POST, THREAD + "/task:renew", writes, taskEndpoints::renew),
        route(POST, THREAD + "/task:release", writes, taskEndpoints::release),
        route(POST, THREAD + ":read", membership, endpoints::readThread),
        route(POST, THREAD + ":interrupt", writes, endpoints::interrupt),
        route(GET, THREAD, membership, endpoints::thread),
        route(GET, THREAD + "/messages", membership, endpoints::messages),
        route(POST, THREAD + "/messages", writes, endpoints::postMessage),
        route(POST, THREAD + "/messages/{message}:answer", writes, endpoints::answerAsk),
        route(GET, THREAD + "/steps/{message}", membership, endpoints::steps),
        route(GET, THREAD + "/computer", membership, computerEndpoints::computer),
        route(POST, THREAD + "/computer:start", writes, computerEndpoints::startComputer),
        route(POST, THREAD + "/computer:stop", writes, computerEndpoints::stopComputer),
        route(GET, THREAD + "/computer/holdings", writes, computerEndpoints::holdings),
        route(POST, THREAD + "/computer:delete", writes, computerEndpoints::deleteComputer),
        route(POST, THREAD + "/terminal:ticket", Gate.TERMINAL, computerEndpoints::terminalTicket),
        route(POST, THREAD + "/files:ticket", Gate.TERMINAL, computerEndpoints::filesTicket),
        route(GET, INBOX, membership, inboxEndpoints::page),
        route(POST, INBOX + "/{item}:snooze", writes, inboxEndpoints::snooze),
        route(POST, INBOX + "/{item}:done", writes, inboxEndpoints::done));
  }

  private static Route<MessagingEndpoints.Endpoint> route(
      String method, String pattern, Gate gate, MessagingEndpoints.Endpoint handler) {
    return new Route<>(method, pattern, gate, handler);
  }
}
