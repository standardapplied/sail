/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.ThreadStore;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * A thread's computer to its owner, by the thread alone: which workspace it is, and a terminal
 * ticket in it. The server decides which workspace backs a thread (its computer) and which session
 * a thread's terminal attaches to, so a client names neither: the owner's own newest live shell
 * there with no client attached, never an agent's, else a new shell. The ticket itself is the
 * terminal door's ({@link TerminalTickets#issue}), decided by the terminal host as every ticket is.
 */
final class ThreadComputers {

  /** What a thread's terminal starts as: attaching to its session, or opening it there. */
  record Ticket(
      TicketResponse ticket, String session, boolean opens, ThreadStore.Computer at, long seq) {

    Map<String, Object> toMap() {
      var map = new LinkedHashMap<>(ticket.toMap());
      map.put("session", session);
      map.put("start", opens ? "open" : "attach");
      var place = new LinkedHashMap<String, Object>();
      place.put("project", at.project());
      place.put("workspace", at.workspace());
      map.put("place", place);
      return map;
    }
  }

  private final ThreadStore threads;
  private final FdeStore fdes;
  private final Optional<TerminalTickets> terminal;
  private final MessagingRouter.Turns turns;

  ThreadComputers(
      ThreadStore threads,
      FdeStore fdes,
      Optional<TerminalTickets> terminal,
      MessagingRouter.Turns turns) {
    this.threads = Objects.requireNonNull(threads, "threads");
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.terminal = Objects.requireNonNull(terminal, "terminal");
    this.turns = Objects.requireNonNull(turns, "turns");
  }

  /** The thread's computer as its owner is told it: kind, state, project and workspace. */
  Positioned<Map<String, Object>> computer(String personId, String threadId) {
    var own = held(personId, threadId);
    return new Positioned<>(MessagingObjects.ownComputerObject(own.value()), own.seq());
  }

  /**
   * The thread's computer, its owner's ({@link ThreadStore#ownComputer}) and still theirs now: one
   * gone, or whose name is another person's since, is no computer until the agent's next turn gives
   * it another, so no other person's workspace is ever named to the thread's owner.
   */
  private Positioned<ThreadStore.Computer> held(String personId, String threadId) {
    var own = threads.ownComputer(personId, threadId);
    if (!turns.holds(personId, own.value().project(), own.value().workspace())) {
      throw new MessagingConflictException(
          "This thread's computer is gone: its agent's next turn gives it another.");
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
    var own = held(personId, threadId);
    var computer = own.value();
    var door = terminal.orElseThrow(TerminalTickets::notOffered);
    if (open) {
      return opened(door, credential, computer, own.seq());
    }
    var handle = fdes.byId(personId).map(FdeStore.Fde::handle).orElse(personId);
    var listed =
        door.sessions(credential, computer.project(), computer.workspace(), null).sessions();
    var mine = listed.stream().filter(row -> row.live() && row.opener().equals(handle));
    var chosen =
        session != null
            ? mine.filter(row -> row.name().equals(session))
                .findFirst()
                .orElseThrow(() -> MessagingNotFoundException.session(session))
            : mine.filter(row -> row.agent().none() && row.attached() == 0)
                .findFirst()
                .orElse(null);
    if (chosen == null) {
      return opened(door, credential, computer, own.seq());
    }
    var ticket = door.issue(credential, Map.of("action", "attach", "session", chosen.name()));
    return new Ticket(ticket, chosen.name(), false, computer, own.seq());
  }

  private static Ticket opened(
      TerminalTickets door, String credential, ThreadStore.Computer computer, long seq) {
    var ticket =
        door.issue(
            credential,
            Map.of(
                "action",
                "open",
                "project",
                computer.project(),
                "workspace",
                computer.workspace()));
    var session = "app-" + Ids.newId().toString().replace("-", "").substring(24);
    return new Ticket(ticket, session, true, computer, seq);
  }
}
