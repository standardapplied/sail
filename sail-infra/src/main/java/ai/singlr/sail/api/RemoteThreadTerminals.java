/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.runner.HybridChatOfThread;
import ai.singlr.sail.runner.RemoteTerminalRelay;
import ai.singlr.sail.runner.RunnerRpc;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.TerminalSessionTitleStore;
import ai.singlr.sail.store.ThreadStore;
import java.io.IOException;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Helper encapsulating remote runner terminal access checks, session listing, and single-use
 * terminal/files ticket issuance on behalf of {@link ThreadComputers} and {@link
 * ComputerEndpoints}.
 */
final class RemoteThreadTerminals {

  private final RunnerStore runners;
  private final Optional<RemoteTerminalRelay> relay;
  private final TerminalSessionTitleStore sessionTitles;
  private final MessagingRouter.Turns turns;

  RemoteThreadTerminals(
      RunnerStore runners,
      Optional<RemoteTerminalRelay> relay,
      TerminalSessionTitleStore sessionTitles,
      MessagingRouter.Turns turns) {
    this.runners = Objects.requireNonNull(runners, "runners");
    this.relay = Objects.requireNonNull(relay, "relay");
    this.sessionTitles = Objects.requireNonNull(sessionTitles, "sessionTitles");
    this.turns = Objects.requireNonNull(turns, "turns");
  }

  void enforceRunnerAccess(String runnerId, String ownerId, String personId) {
    if (runnerId == null) {
      return;
    }
    runners
        .findById(runnerId)
        .ifPresent(runner -> HybridChatOfThread.enforceTerminalAccess(runner, ownerId, personId));
  }

  boolean hasRunner(String runnerId) {
    return runnerId != null && runners.findById(runnerId).isPresent();
  }

  List<WorkspaceSessionsResponse.Session> listSessions(
      String runnerId, String handle, String project, String workspace) {
    return relay
        .map(
            r ->
                r.listSessions(runnerId, handle, project, workspace).stream()
                    .map(WorkspaceSessionsResponse.Session::of)
                    .toList())
        .orElse(List.of());
  }

  List<WorkspaceSessionsResponse.Session> requireListedSessions(
      String runnerId, String handle, String project, String workspace) {
    var activeRelay = relay.orElseThrow(TerminalTickets::notOffered);
    return activeRelay.listSessions(runnerId, handle, project, workspace).stream()
        .map(WorkspaceSessionsResponse.Session::of)
        .toList();
  }

  ThreadComputers.Ticket terminalTicket(
      String personId,
      String handle,
      String threadId,
      Positioned<ComputerStore.Owned> own,
      ThreadStore.Computer computer,
      ComputerMaker.Place place,
      String session,
      boolean open) {
    var runnerId = own.value().runnerId();
    RunnerRpc.assignedRunner(runners, threadId);
    var activeRelay = relay.orElseThrow(TerminalTickets::notOffered);
    switch (computer.state()) {
      case STARTING -> throw new MessagingConflictException("This thread's computer is starting.");
      case FAILED -> throw new MessagingConflictException(ThreadComputers.COULD_NOT_START);
      case STOPPED -> {
        Gate.MEMBERSHIP_WRITES.admit(Actor.current());
        turns.computers().start(personId, threadId);
      }
      default -> {}
    }
    if (!open) {
      var listed =
          activeRelay.listSessions(runnerId, handle, place.project(), place.workspace()).stream()
              .map(WorkspaceSessionsResponse.Session::of)
              .toList();
      var mine = listed.stream().filter(row -> row.attachableBy(handle));
      var chosen =
          session != null
              ? mine.filter(row -> row.name().equals(session))
                  .findFirst()
                  .orElseThrow(
                      () -> MessagingNotFoundException.session(session, "this thread's computer"))
              : mine.filter(row -> row.agent().none() && row.attached() == 0)
                  .findFirst()
                  .orElse(null);
      if (chosen != null) {
        var ticket =
            issueTicket(
                activeRelay,
                runnerId,
                personId,
                handle,
                "attach",
                place.project(),
                place.workspace(),
                chosen.name());
        return new ThreadComputers.Ticket(
            ticket,
            Optional.of(new ThreadComputers.Ticket.Session(chosen.name(), false)),
            place,
            own.seq());
      }
    }
    var ticket =
        issueTicket(
            activeRelay,
            runnerId,
            personId,
            handle,
            "open",
            place.project(),
            place.workspace(),
            null);
    var newSession = newSessionName();
    var seq = sessionTitles.notifySessionsChanged(personId, threadId);
    return new ThreadComputers.Ticket(
        ticket, Optional.of(new ThreadComputers.Ticket.Session(newSession, true)), place, seq);
  }

  static String newSessionName() {
    return "app-" + Ids.newId().toString().replace("-", "").substring(24);
  }

  static void requireValidSessionName(String sessionName) {
    ai.singlr.sail.engine.NameValidator.requireValidSessionName(sessionName);
  }

  ThreadComputers.Ticket filesTicket(
      String personId,
      String handle,
      String threadId,
      Positioned<ComputerStore.Owned> own,
      ComputerMaker.Place place) {
    RunnerRpc.assignedRunner(runners, threadId);
    var activeRelay = relay.orElseThrow(TerminalTickets::notOffered);
    var ticket =
        issueTicket(
            activeRelay,
            own.value().runnerId(),
            personId,
            handle,
            "files",
            place.project(),
            place.workspace(),
            null);
    return new ThreadComputers.Ticket(ticket, Optional.empty(), place, own.seq());
  }

  static TicketResponse issueTicket(
      RemoteTerminalRelay relay,
      String runnerId,
      String ownerId,
      String handle,
      String action,
      String project,
      String workspace,
      String session) {
    try {
      var issued =
          relay.issueTicket(runnerId, ownerId, handle, action, project, workspace, session);
      return new TicketResponse(
          issued.ticket(), issued.address(), issued.expiresAt(), issued.wsUrl());
    } catch (IOException unavailable) {
      throw new ApiException(ErrorCode.TERMINAL_UNAVAILABLE, unavailable.getMessage(), unavailable);
    }
  }
}
