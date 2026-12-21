/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.TerminalSessionTitleStore;
import ai.singlr.sail.store.ThreadStore;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * A thread's computer to its owner, by the thread alone: which workspace it is, and a terminal or
 * files ticket in it. The server decides which workspace backs a thread (its computer) and which
 * session a thread's terminal attaches to, so a client names neither: the owner's own newest live
 * shell there with no client attached, never an agent's, else a new shell. The ticket itself is the
 * terminal door's ({@link TerminalTickets#issue}), decided by the terminal host as every ticket is;
 * for a terminal a stopped computer is started first, as its owner's {@code computer:start} starts
 * it, once the door is known to be offered and the credential may write. A files ticket starts
 * nothing.
 */
final class ThreadComputers {

  /**
   * A ticket into the place {@code at} (a thread's computer, or a channel's template): a terminal's
   * names the session it starts as, attaching to it or opening it there; a files ticket names none.
   */
  record Ticket(
      TicketResponse ticket, Optional<Session> session, ComputerMaker.Place at, long seq) {

    /** The session a terminal ticket starts as, and whether it opens it or attaches to it. */
    record Session(String name, boolean opens) {}

    Map<String, Object> toMap() {
      var map = new LinkedHashMap<>(ticket.toMap());
      session.ifPresent(
          started -> {
            map.put("session", started.name());
            map.put("start", started.opens() ? "open" : "attach");
          });
      var place = new LinkedHashMap<String, Object>();
      place.put("project", at.project());
      place.put("workspace", at.workspace());
      map.put("place", place);
      return map;
    }
  }

  /** What a thread's computer is refused in, to anyone but its owner and while it has none. */
  record Words(String notOwner, String none) {

    static final Words TERMINAL =
        new Words(
            "Only the thread's owner opens its Terminal and Files.",
            "This thread has no computer yet: Start computer creates one.");

    static final Words FILES =
        new Words(
            "Only this thread's owner opens its files. Ask them, or start a thread of your own.",
            "This thread has no computer yet: start it to open its files.");
  }

  /** What a thread's computer, gone since it was made or another person's since, is said to be. */
  static final String GONE = "This thread's computer is gone: Start computer creates another.";

  static final String COULD_NOT_START =
      "This thread's computer could not start: Start computer tries again.";

  private final ComputerStore computers;
  private final TerminalSessionTitleStore sessionTitles;
  private final FdeStore fdes;
  private final Optional<TerminalTickets> terminal;
  private final RemoteThreadTerminals remote;
  private final MessagingRouter.Turns turns;

  ThreadComputers(
      ComputerStore computers,
      TerminalSessionTitleStore sessionTitles,
      FdeStore fdes,
      Optional<TerminalTickets> terminal,
      RemoteThreadTerminals remote,
      MessagingRouter.Turns turns) {
    this.computers = Objects.requireNonNull(computers, "computers");
    this.sessionTitles = Objects.requireNonNull(sessionTitles, "sessionTitles");
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.terminal = Objects.requireNonNull(terminal, "terminal");
    this.remote = Objects.requireNonNull(remote, "remote");
    this.turns = Objects.requireNonNull(turns, "turns");
  }

  /**
   * The thread's computer as its owner is told it: its state, which workspace of which project it
   * is, and, while it is failed, why.
   */
  Positioned<Map<String, Object>> computer(String personId, String threadId) {
    var own = held(personId, threadId, Words.TERMINAL);
    return new Positioned<>(
        MessagingObjects.ownComputerObject(
            own.value().computer(), own.value().reason(), own.value().ended()),
        own.seq());
  }

  /**
   * Caller {@code personId}'s own running thread computers (filtered from {@code active}) paired
   * with their thread state and live terminal sessions on the terminal host (agent and shell
   * sessions alike, newest first; empty session list when no terminal door is offered).
   */
  Positioned<List<Map<String, Object>>> terminals(
      String personId, String credential, Positioned<List<ThreadStore.ActiveThread>> active) {
    var owned =
        active.value().stream()
            .filter(
                entry -> {
                  var thread = entry.thread();
                  return thread.ownerId().equals(personId)
                      && thread.computer() != null
                      && thread.computer().state() == ComputerStore.State.RUNNING;
                })
            .sorted(
                (a, b) -> {
                  var cmp = b.thread().computer().since().compareTo(a.thread().computer().since());
                  return cmp != 0 ? cmp : a.thread().id().compareTo(b.thread().id());
                })
            .toList();
    if (owned.isEmpty()) {
      return new Positioned<>(List.of(), active.seq());
    }
    var handle = handleOf(personId);
    var allSessions = terminal.map(door -> door.allSessions(credential)).orElse(List.of());
    var titlesByThread =
        sessionTitles.titlesForThreads(owned.stream().map(e -> e.thread().id()).toList());
    var items =
        owned.stream()
            .map(
                activeThread -> {
                  var thread = activeThread.thread();
                  var computer = thread.computer();
                  var entry = new LinkedHashMap<String, Object>();
                  entry.put("thread_id", thread.id());
                  entry.put("channel_id", thread.channelId());
                  entry.put("title", thread.title());
                  entry.put(
                      "thread_state",
                      MessagingObjects.threadState(
                          thread, personId, activeThread.channelAgentsPaused()));
                  entry.put("computer", Map.of("state", computer.state().wire()));
                  var threadTitles = titlesByThread.getOrDefault(thread.id(), Map.of());
                  List<Map<String, Object>> sessions;
                  if (computer.runnerId() != null) {
                    if (remote.hasRunner(computer.runnerId())) {
                      remote.enforceRunnerAccess(computer.runnerId(), thread.ownerId(), personId);
                      var remoteListed =
                          remote.listSessions(
                              computer.runnerId(),
                              handle,
                              computer.project(),
                              computer.workspace());
                      sessions =
                          WorkspaceSessionsResponse.Session.threadSessions(
                              remoteListed, handle, threadTitles);
                    } else {
                      sessions = List.of();
                    }
                  } else {
                    sessions =
                        WorkspaceSessionsResponse.Session.threadSessionsFor(
                            allSessions,
                            computer.project(),
                            computer.workspace(),
                            handle,
                            threadTitles);
                  }
                  entry.put("sessions", sessions);
                  return (Map<String, Object>) entry;
                })
            .toList();
    return new Positioned<>(items, active.seq());
  }

  /**
   * Live terminal sessions on the thread's computer for its owner ({@code GET
   * /v1/threads/{t}/terminal/sessions}), agent sessions included, newest first. When the computer
   * is not running (none, starting, stopped, failed, or gone), answers an empty session list beside
   * its state rather than a refusal.
   */
  Positioned<Map<String, Object>> terminalSessions(
      String personId, String credential, String threadId) {
    var own = computers.owned(personId, threadId, Words.TERMINAL.notOwner());
    enforceRunnerAccess(own.value(), personId);
    var computer = own.value().computer();
    if (computer == null || !computer.present()) {
      return new Positioned<>(terminalSessionsBody("none", List.of()), own.seq());
    }
    if (computer.state() != ComputerStore.State.RUNNING) {
      return new Positioned<>(terminalSessionsBody(computer.state().wire(), List.of()), own.seq());
    }
    if (!turns.holds(
        personId, computer.project(), computer.workspace(), computer.shared() ? null : threadId)) {
      return new Positioned<>(terminalSessionsBody("gone", List.of()), own.seq());
    }
    var handle = handleOf(personId);
    var listed =
        own.value().runnerId() != null
            ? remote.listSessions(
                own.value().runnerId(), handle, computer.project(), computer.workspace())
            : terminal
                .map(
                    door ->
                        door.sessions(credential, computer.project(), computer.workspace(), null)
                            .sessions())
                .orElse(List.of());
    var titles = sessionTitles.titlesForThread(threadId);
    var sessions = WorkspaceSessionsResponse.Session.threadSessions(listed, handle, titles);
    return new Positioned<>(terminalSessionsBody(computer.state().wire(), sessions), own.seq());
  }

  /**
   * Sets or clears ({@code title == null}) the owner's display title for {@code sessionName} in
   * {@code threadId}. Clearing succeeds regardless of computer or session liveness; setting
   * requires the computer to be running and {@code sessionName} to be a live attachable session of
   * the owner's there.
   */
  Positioned<Map<String, Object>> renameTerminalSession(
      String personId, String credential, String threadId, String sessionName, String title) {
    var own = computers.owned(personId, threadId, Words.TERMINAL.notOwner());
    enforceRunnerAccess(own.value(), personId);
    RemoteThreadTerminals.requireValidSessionName(sessionName);
    if (title == null) {
      var seq = sessionTitles.clearTitle(personId, threadId, sessionName);
      return new Positioned<>(Map.of("session", sessionName), seq);
    }
    TerminalSessionTitleStore.validateTitle(title);
    var computer = own.value().computer();
    if (computer == null || !computer.present()) {
      throw new MessagingConflictException(Words.TERMINAL.none());
    }
    if (computer.state() != ComputerStore.State.RUNNING) {
      throw new MessagingConflictException("This thread's computer is not running.");
    }
    if (!turns.holds(
        personId, computer.project(), computer.workspace(), computer.shared() ? null : threadId)) {
      throw new MessagingConflictException(GONE);
    }
    var handle = handleOf(personId);
    List<WorkspaceSessionsResponse.Session> listed;
    if (own.value().runnerId() != null) {
      listed =
          remote.requireListedSessions(
              own.value().runnerId(), handle, computer.project(), computer.workspace());
    } else {
      var door = terminal.orElseThrow(TerminalTickets::notOffered);
      listed = door.sessions(credential, computer.project(), computer.workspace(), null).sessions();
    }
    var live =
        listed.stream().anyMatch(row -> row.attachableBy(handle) && row.name().equals(sessionName));
    if (!live) {
      throw MessagingNotFoundException.session(sessionName, "this thread's computer");
    }
    var saved = sessionTitles.setTitle(personId, threadId, sessionName, title);
    var body = new LinkedHashMap<String, Object>();
    body.put("session", sessionName);
    body.put("title", saved.value());
    return new Positioned<>(body, saved.seq());
  }

  private static Map<String, Object> terminalSessionsBody(
      String state, List<Map<String, Object>> sessions) {
    var body = new LinkedHashMap<String, Object>();
    body.put("computer", Map.of("state", state));
    body.put("sessions", sessions);
    return body;
  }

  /** Verifies {@code personId} owns {@code threadId} and has runner access to it. */
  void checkLocalThreadOwner(String personId, String threadId) {
    var own = computers.owned(personId, threadId, Words.TERMINAL.notOwner());
    enforceRunnerAccess(own.value(), personId);
  }

  String handleOf(String personId) {
    return fdes.byId(personId).map(FdeStore.Fde::handle).orElse(personId);
  }

  private void enforceRunnerAccess(ComputerStore.Owned owned, String personId) {
    remote.enforceRunnerAccess(owned.runnerId(), owned.ownerId(), personId);
  }

  /**
   * The thread's computer to its owner ({@link ComputerStore#owned}): in conflict while it has
   * none; and one running or stopped while it is still theirs now, so one gone, or whose name is
   * another person's since, is no computer, and no other person's workspace is ever named to them.
   * Refused in {@code words}.
   */
  private Positioned<ComputerStore.Owned> held(String personId, String threadId, Words words) {
    var own = computers.owned(personId, threadId, words.notOwner());
    enforceRunnerAccess(own.value(), personId);
    var computer = own.value().computer();
    if (computer == null || !computer.present()) {
      throw new MessagingConflictException(words.none());
    }
    var made =
        computer.state() == ComputerStore.State.RUNNING
            || computer.state() == ComputerStore.State.STOPPED;
    if (made
        && !turns.holds(
            personId,
            computer.project(),
            computer.workspace(),
            computer.shared() ? null : threadId)) {
      throw new MessagingConflictException(GONE);
    }
    return own;
  }

  /**
   * A ticket to the thread's terminal for its owner, holding {@code credential}: attaching to
   * {@code session} when they name the one they hold already (a reconnect), opening a new one when
   * {@code open}, and otherwise as the server chooses.
   */
  Ticket terminal(
      String personId, String credential, String threadId, String session, boolean open) {
    var own = held(personId, threadId, Words.TERMINAL);
    var computer = own.value().computer();
    if (own.value().runnerId() != null) {
      return remote.terminalTicket(
          personId, handleOf(personId), threadId, own, computer, placeOf(computer), session, open);
    }
    var door = terminal.orElseThrow(TerminalTickets::notOffered);
    switch (computer.state()) {
      case STARTING -> throw new MessagingConflictException("This thread's computer is starting.");
      case FAILED -> throw new MessagingConflictException(COULD_NOT_START);
      case STOPPED -> {
        Gate.MEMBERSHIP_WRITES.admit(Actor.current());
        turns.computers().start(personId, threadId);
      }
      default -> {}
    }
    var handle = handleOf(personId);
    var issued =
        seated(
            door,
            credential,
            handle,
            new Seat(placeOf(computer), "this thread's computer", own.seq()),
            session,
            open);
    if (issued.session().map(Ticket.Session::opens).orElse(false)) {
      var seq = sessionTitles.notifySessionsChanged(personId, threadId);
      return new Ticket(issued.ticket(), issued.session(), issued.at(), seq);
    }
    return issued;
  }

  /**
   * Where a terminal ticket leads: the place, what a person calls it ({@code where}, in a refusal's
   * words), and the cursor the answer is true at.
   */
  record Seat(ComputerMaker.Place place, String where, long seq) {}

  /**
   * A terminal ticket into {@code seat}'s place for person {@code handle}, holding {@code
   * credential}, as the server chooses its session: {@code session} when they name any live
   * attachable session of theirs there (shell or agent), a new one when {@code open}, else their
   * own newest live shell there no client holds, else a new one.
   */
  static Ticket seated(
      TerminalTickets door,
      String credential,
      String handle,
      Seat seat,
      String session,
      boolean open) {
    var place = seat.place();
    var where = seat.where();
    var seq = seat.seq();
    if (open) {
      return opened(door, credential, place, seq);
    }
    var listed = door.sessions(credential, place.project(), place.workspace(), null).sessions();
    var mine = listed.stream().filter(row -> row.attachableBy(handle));
    var chosen =
        session != null
            ? mine.filter(row -> row.name().equals(session))
                .findFirst()
                .orElseThrow(() -> MessagingNotFoundException.session(session, where))
            : mine.filter(row -> row.agent().none() && row.attached() == 0)
                .findFirst()
                .orElse(null);
    if (chosen == null) {
      return opened(door, credential, place, seq);
    }
    var ticket = door.issue(credential, Map.of("action", "attach", "session", chosen.name()));
    return new Ticket(ticket, Optional.of(new Ticket.Session(chosen.name(), false)), place, seq);
  }

  private static ComputerMaker.Place placeOf(ThreadStore.Computer computer) {
    return new ComputerMaker.Place(computer.project(), computer.workspace());
  }

  /**
   * A files ticket to the thread's computer for its owner, holding {@code credential}, while it
   * runs: the host decides it as every files ticket (its owner's alone, {@code USE_WORKSPACE},
   * which a viewer is refused anyway). It saves, uploads and deletes, so a read-only credential is
   * refused here; and it starts nothing, so a computer starting, failed or stopped is refused, a
   * stopped one in the code the host gives a stopped workspace's files, so a client reads one.
   */
  Ticket files(String personId, String credential, String threadId) {
    var own = held(personId, threadId, Words.FILES);
    var computer = own.value().computer();
    if (own.value().runnerId() != null) {
      Gate.MEMBERSHIP_WRITES.admit(Actor.current());
      requireRunningForFiles(computer);
      return remote.filesTicket(personId, handleOf(personId), threadId, own, placeOf(computer));
    }
    var door = terminal.orElseThrow(TerminalTickets::notOffered);
    Gate.MEMBERSHIP_WRITES.admit(Actor.current());
    requireRunningForFiles(computer);
    var ticket = door.issue(credential, asked("files", placeOf(computer)));
    return new Ticket(ticket, Optional.empty(), placeOf(computer), own.seq());
  }

  private static void requireRunningForFiles(ThreadStore.Computer computer) {
    switch (computer.state()) {
      case STARTING ->
          throw new MessagingConflictException(
              "This thread's computer is starting: its files open once it runs.");
      case FAILED -> throw new MessagingConflictException(COULD_NOT_START);
      case STOPPED ->
          throw new ApiException(
              ErrorCode.WORKSPACE_STOPPED,
              "This thread's computer is stopped: start it to open its files.");
      default -> {}
    }
  }

  private static Ticket opened(
      TerminalTickets door, String credential, ComputerMaker.Place place, long seq) {
    var ticket = door.issue(credential, asked("open", place));
    var session = RemoteThreadTerminals.newSessionName();
    return new Ticket(ticket, Optional.of(new Ticket.Session(session, true)), place, seq);
  }

  /** The door's request for {@code action} in {@code place}, its workspace named. */
  private static Map<String, Object> asked(String action, ComputerMaker.Place place) {
    return Map.of("action", action, "project", place.project(), "workspace", place.workspace());
  }
}
