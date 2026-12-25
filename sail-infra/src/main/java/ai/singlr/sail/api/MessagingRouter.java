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
public final class MessagingRouter implements HttpHandler, RouteTable, AutoCloseable {

  /**
   * The stores, stream log and fan-out hub a {@link MessagingRouter} and {@link StreamHandler}
   * share, built once from the box's database.
   */
  public record Stores(
      Sqlite db,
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
      Objects.requireNonNull(db, "db");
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

    /**
     * Announces a {@code terminal_sessions.changed} event for {@code personId} on {@code threadId}.
     */
    public void notifyTerminalSessionsChanged(String personId, String threadId) {
      new ai.singlr.sail.store.TerminalSessionTitleStore(db, streamLog, clock)
          .notifySessionsChanged(personId, threadId);
    }

    /** Returns user-set terminal session titles for {@code threadId}. */
    public Map<String, String> terminalSessionTitles(String threadId) {
      return new ai.singlr.sail.store.TerminalSessionTitleStore(db, streamLog, clock)
          .titlesForThread(threadId);
    }

    /** Returns the per-person APNs device registration store backed by this database. */
    public ai.singlr.sail.store.DeviceStore devices() {
      return new ai.singlr.sail.store.DeviceStore(db, clock);
    }

    static Stores open(Sqlite db, StreamHub hub, InstantSource clock) {
      Objects.requireNonNull(db, "db");
      Objects.requireNonNull(hub, "hub");
      Objects.requireNonNull(clock, "clock");
      db.streamListener(hub);
      var log = new StreamLog(db, hub);
      return new Stores(
          db,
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

    /**
     * Runs {@code work} serialized under thread {@code threadId}'s computer lock, bounded by the
     * request lock wait so a long-running computer start fails fast with busy conflict.
     */
    default void underLock(String threadId, Runnable work) {
      work.run();
    }

    /**
     * Ensures {@code sail-person-auth} is attached on a local sign-in container before sign-in
     * starts (U1).
     */
    default void ensureLocalSignInAuthMount(String container, String personId) {}

    /**
     * Fallback local capture after guided sign-in exits 0 if durable capture has not landed yet
     * (U1).
     */
    default boolean captureLocalSignInAuth(String container, String personId, String harness) {
      return false;
    }

    /**
     * Re-seeds the running container for {@code threadId} and bounces stale chat sessions for
     * {@code harness} so the next turn starts signed in (U1).
     */
    default void onSignInCompletedForThread(String threadId, String harness) {}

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

  /**
   * Fallback dispatch for sub-paths mounted under {@code /v1/channels} owned by sibling routers.
   */
  @FunctionalInterface
  interface Fallback {
    ApiResponse dispatch(HttpExchange exchange) throws Exception;
  }

  private final MessagingEndpoints endpoints;
  private final ApiAuth auth;
  private final RateLimitGate rateLimits;
  private final Fallback fallback;
  private final GuidedSignInManager guidedSignIn;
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
    this(stores, turns, environments, terminal, auth, rateLimits, null);
  }

  MessagingRouter(
      Stores stores,
      Turns turns,
      Environments environments,
      Optional<TerminalTickets> terminal,
      ApiAuth auth,
      RateLimitGate rateLimits,
      Fallback fallback) {
    this(
        stores,
        turns,
        environments,
        terminal,
        Optional.empty(),
        SailApiServer.PrivateNetwork.NO_TERMINAL_ATTENTION,
        auth,
        rateLimits,
        fallback);
  }

  MessagingRouter(
      Stores stores,
      Turns turns,
      Environments environments,
      Optional<TerminalTickets> terminal,
      Optional<ai.singlr.sail.runner.RemoteTerminalRelay> remoteTerminal,
      java.util.function.ToLongFunction<String> terminalAttentionCount,
      ApiAuth auth,
      RateLimitGate rateLimits,
      Fallback fallback) {
    this.endpoints = new MessagingEndpoints(stores, turns, terminalAttentionCount);
    this.auth = Objects.requireNonNull(auth, "auth");
    this.rateLimits = Objects.requireNonNull(rateLimits, "rateLimits");
    this.fallback = fallback;
    this.guidedSignIn = GuidedSignInEndpoint.live(stores, turns, terminal, remoteTerminal);
    this.routes =
        MessagingRoutes.table(
            endpoints, stores, turns, environments, terminal, remoteTerminal, guidedSignIn);
  }

  @Override
  public void close() {
    guidedSignIn.close();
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
      case Served.NotFound<MessagingEndpoints.Endpoint> none -> {
        var delegated = fallback == null ? null : fallback.dispatch(exchange);
        if (delegated != null) {
          yield delegated;
        }
        throw ApiRouter.notFound();
      }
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
}
