/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.runner.RemoteTerminalRelay;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.StreamLog;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;

/**
 * HTTP handler for {@code POST /v1/agents/{harness}:sign-in-ticket} (AUTH-1/AUTH-2, P3): opens a
 * new interactive subscription sign-in terminal or reattaches to the caller's live (or freshly
 * ended, on explicit {@code session}) sign-in session across local and remote {@code cloud_incus}
 * hosts without cold-starting stopped containers on gone-session reconnects.
 */
final class SignInTicketEndpoint {

  private final MessagingRouter.Turns turns;
  private final ComputerStore computerStore;
  private final RunnerStore runnerStore;
  private final StreamLog streamLog;
  private final ThreadComputers computers;
  private final Optional<TerminalTickets> terminal;
  private final Optional<RemoteTerminalRelay> remoteTerminal;

  SignInTicketEndpoint(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      ThreadComputers computers,
      Optional<TerminalTickets> terminal,
      Optional<RemoteTerminalRelay> remoteTerminal) {
    this.turns = Objects.requireNonNull(turns, "turns");
    this.computerStore = stores.computers();
    this.runnerStore = stores.runners();
    this.streamLog = stores.streamLog();
    this.computers = Objects.requireNonNull(computers, "computers");
    this.terminal = Objects.requireNonNull(terminal, "terminal");
    this.remoteTerminal = Objects.requireNonNull(remoteTerminal, "remoteTerminal");
  }

  ApiResponse handle(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, Set.of("thread_id", "session"));
    var threadId = MessagingRequest.optionalString(body, "thread_id");
    if (threadId != null) {
      MessagingLimits.requireThreadId(threadId);
    }
    var requestedSession = MessagingRequest.optionalString(body, "session");
    if (requestedSession != null) {
      RemoteThreadTerminals.requireValidSessionName(requestedSession);
    }
    Gate.MEMBERSHIP_WRITES.admit(Actor.current());
    var harness = requireSignInHarness(params.get("harness"));
    var credential = ApiAuth.credentialOf(exchange);
    var handle = computers.handleOf(personId);
    if (threadId == null) {
      return standaloneSignIn(personId, credential, handle, harness, requestedSession);
    }
    computers.checkLocalThreadOwner(personId, threadId);
    if (requestedSession != null) {
      return reattachThreadSignIn(
          personId, credential, handle, harness, threadId, requestedSession);
    }
    var target = turns.computers().prepareSignIn(personId, harness, threadId);
    if (target.runnerId() == null) {
      turns.ensureLocalSignInAuthMount(target.project() + "-" + target.workspace(), personId);
    }
    return signInOnTarget(target, personId, credential, handle, harness);
  }

  private ApiResponse standaloneSignIn(
      String personId, String credential, String handle, String harness, String requestedSession) {
    var localAvailable = terminal.isPresent() && !(turns.computers() instanceof NoComputers);
    if (localAvailable) {
      var local = findLocalSignIn(terminal.get(), credential, handle, harness, requestedSession);
      if (local != null) {
        return local;
      }
    }
    if (remoteTerminal.isPresent()) {
      var remote =
          findRemoteSignIn(remoteTerminal.get(), personId, handle, harness, requestedSession);
      if (remote != null) {
        return remote;
      }
    }
    if (requestedSession != null) {
      if (!localAvailable && remoteTerminal.isEmpty()) {
        throw new MessagingConflictException(NoComputers.SIGN_IN_UNAVAILABLE);
      }
      throw MessagingNotFoundException.session(requestedSession, "agent sign-in");
    }
    var target = turns.computers().prepareSignIn(personId, harness, null);
    if (target.runnerId() == null) {
      turns.ensureLocalSignInAuthMount(target.project() + "-" + target.workspace(), personId);
    }
    return openSignIn(target, personId, credential, handle, harness);
  }

  private ApiResponse reattachThreadSignIn(
      String personId,
      String credential,
      String handle,
      String harness,
      String threadId,
      String requestedSession) {
    var owned = computerStore.owned(personId, threadId, ThreadComputers.Words.TERMINAL.notOwner());
    var runnerId = owned.value().runnerId();
    if (runnerId != null) {
      SignInComputers.requireSignInRunner(runnerStore, runnerId, harness);
      var held = owned.value().computer();
      if (held == null || held.state() != ComputerStore.State.RUNNING) {
        throw MessagingNotFoundException.session(requestedSession, "agent sign-in");
      }
      var relay = remoteTerminal.orElseThrow(TerminalTickets::notOffered);
      var matched =
          WorkspaceSessionsResponse.Session.matchSignIn(
              relay.listSessions(runnerId, handle, held.project(), held.workspace()),
              handle,
              harness,
              requestedSession);
      if (matched == null) {
        throw MessagingNotFoundException.session(requestedSession, "agent sign-in");
      }
      return attachRemote(relay, runnerId, personId, handle, matched, owned.seq(), harness);
    }
    if (turns.computers() instanceof NoComputers) {
      throw new MessagingConflictException(NoComputers.SIGN_IN_UNAVAILABLE);
    }
    var local =
        findLocalSignIn(
            terminal.orElseThrow(TerminalTickets::notOffered),
            credential,
            handle,
            harness,
            requestedSession);
    if (local != null) {
      return local;
    }
    throw MessagingNotFoundException.session(requestedSession, "agent sign-in");
  }

  private ApiResponse findLocalSignIn(
      TerminalTickets door,
      String credential,
      String handle,
      String harness,
      String requestedSession) {
    var chosen =
        WorkspaceSessionsResponse.Session.matchSignIn(
            door.allSessions(credential), handle, harness, requestedSession);
    return chosen == null
        ? null
        : attachLocal(door, credential, chosen, streamLog.position(), harness);
  }

  private ApiResponse findRemoteSignIn(
      RemoteTerminalRelay relay,
      String personId,
      String handle,
      String harness,
      String requestedSession) {
    for (var runner : runnerStore.listVisible(personId).value()) {
      if (runner.kind() != RunnerStore.Kind.CLOUD_INCUS) {
        continue;
      }
      var listed = relay.tryListSessions(runner.id(), handle, null, null);
      if (listed.isEmpty()) {
        continue;
      }
      var chosen =
          WorkspaceSessionsResponse.Session.matchSignIn(
              listed.get(), handle, harness, requestedSession);
      if (chosen != null) {
        return attachRemote(
            relay, runner.id(), personId, handle, chosen, streamLog.position(), harness);
      }
    }
    return null;
  }

  private ApiResponse signInOnTarget(
      ComputerDoors.SignInPlace target,
      String personId,
      String credential,
      String handle,
      String harness) {
    if (target.runnerId() != null) {
      var relay = remoteTerminal.orElseThrow(TerminalTickets::notOffered);
      var existing =
          WorkspaceSessionsResponse.Session.matchSignIn(
              relay.listSessions(target.runnerId(), handle, target.project(), target.workspace()),
              handle,
              harness,
              null);
      return existing != null
          ? attachRemote(
              relay, target.runnerId(), personId, handle, existing, target.seq(), harness)
          : openSignIn(target, personId, null, handle, harness);
    }
    var door = terminal.orElseThrow(TerminalTickets::notOffered);
    var inPlace =
        door.allSessions(credential).stream()
            .filter(
                info ->
                    target.project().equals(info.project())
                        && target.workspace().equals(info.workspace()))
            .toList();
    var existing = WorkspaceSessionsResponse.Session.matchSignIn(inPlace, handle, harness, null);
    return existing != null
        ? attachLocal(door, credential, existing, target.seq(), harness)
        : openSignIn(target, null, credential, handle, harness);
  }

  private ApiResponse attachLocal(
      TerminalTickets door,
      String credential,
      PtyMessage.SessionInfo chosen,
      long seq,
      String harness) {
    var ticket = door.issue(credential, Map.of("action", "attach", "session", chosen.name()));
    return signInResponse(
        ticket,
        chosen.name(),
        false,
        new ComputerMaker.Place(chosen.project(), chosen.workspace()),
        seq,
        harness);
  }

  private ApiResponse attachRemote(
      RemoteTerminalRelay relay,
      String runnerId,
      String personId,
      String handle,
      PtyMessage.SessionInfo chosen,
      long seq,
      String harness) {
    var ticket =
        RemoteThreadTerminals.issueTicket(
            relay,
            runnerId,
            personId,
            handle,
            "attach",
            chosen.project(),
            chosen.workspace(),
            chosen.name());
    return signInResponse(
        ticket,
        chosen.name(),
        false,
        new ComputerMaker.Place(chosen.project(), chosen.workspace()),
        seq,
        harness);
  }

  private ApiResponse openSignIn(
      ComputerDoors.SignInPlace target,
      String personId,
      String credential,
      String handle,
      String harness) {
    TicketResponse ticket =
        target.runnerId() != null
            ? RemoteThreadTerminals.issueTicket(
                remoteTerminal.orElseThrow(TerminalTickets::notOffered),
                target.runnerId(),
                personId,
                handle,
                "open",
                target.project(),
                target.workspace(),
                null)
            : terminal
                .orElseThrow(TerminalTickets::notOffered)
                .issue(
                    credential,
                    Map.of(
                        "action",
                        "open",
                        "project",
                        target.project(),
                        "workspace",
                        target.workspace()));
    var id = Ids.newId().toString();
    return signInResponse(
        ticket,
        "signin-" + id.substring(id.length() - 8),
        true,
        new ComputerMaker.Place(target.project(), target.workspace()),
        target.seq(),
        harness);
  }

  private static ApiResponse signInResponse(
      TicketResponse ticket,
      String sessionName,
      boolean opens,
      ComputerMaker.Place place,
      long seq,
      String harness) {
    var responseBody =
        new ThreadComputers.Ticket(
                ticket,
                Optional.of(new ThreadComputers.Ticket.Session(sessionName, opens)),
                place,
                seq)
            .toMap();
    responseBody.put("harness", harness);
    return MessagingViews.at(ApiResponse.created(responseBody), seq);
  }

  private static String requireSignInHarness(String harnessName) {
    try {
      return Harnesses.of(harnessName).yamlName();
    } catch (IllegalArgumentException unknown) {
      throw MessagingNotFoundException.agent(harnessName);
    }
  }
}
