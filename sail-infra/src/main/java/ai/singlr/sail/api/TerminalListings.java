/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.TerminalSessionTitleStore;
import ai.singlr.sail.store.ThreadStore;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;

/**
 * Assembles the sorted {@code GET /v1/terminals} response across all caller-owned present sandboxes
 * ({@code running}, {@code starting}, and {@code stopped}), pinning {@code keep_alive} sandboxes
 * first and attaching live sessions for running sandboxes only.
 */
final class TerminalListings {

  private TerminalListings() {}

  static Positioned<List<Map<String, Object>>> list(
      String personId,
      String handle,
      String credential,
      Positioned<List<ThreadStore.ActiveThread>> active,
      Optional<TerminalTickets> terminal,
      RemoteThreadTerminals remote,
      TerminalSessionTitleStore sessionTitles) {
    var owned =
        active.value().stream()
            .filter(
                entry -> {
                  var thread = entry.thread();
                  var computer = thread.computer();
                  return thread.ownerId().equals(personId)
                      && computer != null
                      && (computer.state() == ComputerStore.State.RUNNING
                          || computer.state() == ComputerStore.State.STARTING
                          || computer.state() == ComputerStore.State.STOPPED);
                })
            .sorted(TerminalListings::compareEntry)
            .toList();
    if (owned.isEmpty()) {
      return new Positioned<>(List.of(), active.seq());
    }
    var hasLocalRunning =
        owned.stream()
            .anyMatch(
                entry -> {
                  var c = entry.thread().computer();
                  return c.state() == ComputerStore.State.RUNNING && c.runnerId() == null;
                });
    var allSessions =
        hasLocalRunning
            ? terminal.map(door -> door.allSessions(credential)).orElse(List.of())
            : List.<PtyMessage.SessionInfo>of();
    var titlesByThread =
        sessionTitles.titlesForThreads(owned.stream().map(e -> e.thread().id()).toList());
    var items =
        owned.stream()
            .map(
                activeThread ->
                    entryOf(activeThread, personId, handle, allSessions, titlesByThread, remote))
            .toList();
    return new Positioned<>(items, active.seq());
  }

  private static int compareEntry(ThreadStore.ActiveThread a, ThreadStore.ActiveThread b) {
    var ca = a.thread().computer();
    var cb = b.thread().computer();
    var byKeepAlive = Boolean.compare(cb.keepAlive(), ca.keepAlive());
    if (byKeepAlive != 0) {
      return byKeepAlive;
    }
    var byState = Integer.compare(stateRank(ca.state()), stateRank(cb.state()));
    if (byState != 0) {
      return byState;
    }
    var bySince = cb.since().compareTo(ca.since());
    return bySince != 0 ? bySince : a.thread().id().compareTo(b.thread().id());
  }

  private static int stateRank(ComputerStore.State state) {
    return switch (state) {
      case RUNNING -> 0;
      case STARTING -> 1;
      default -> 2;
    };
  }

  private static Map<String, Object> entryOf(
      ThreadStore.ActiveThread activeThread,
      String personId,
      String handle,
      List<PtyMessage.SessionInfo> allSessions,
      Map<String, Map<String, String>> titlesByThread,
      RemoteThreadTerminals remote) {
    var thread = activeThread.thread();
    var computer = thread.computer();
    var entry = new LinkedHashMap<String, Object>();
    entry.put("thread_id", thread.id());
    entry.put("channel_id", thread.channelId());
    entry.put("title", thread.title());
    entry.put(
        "thread_state",
        MessagingObjects.threadState(thread, personId, activeThread.channelAgentsPaused()));
    entry.put("computer", Map.of("state", computer.state().wire()));
    if (computer.keepAlive()) {
      entry.put("keep_alive", true);
    }
    entry.put("template_name", computer.project());
    entry.put(
        "runner_id",
        computer.runnerId() != null ? computer.runnerId() : RunnerStore.LOCAL_RUNNER_ID);
    entry.put(
        "runner_name",
        computer.runnerName() != null
            ? computer.runnerName()
            : (computer.runnerId() == null ? RunnerStore.LOCAL_RUNNER_NAME : computer.runnerId()));
    var runnerKind =
        computer.runnerKind() != null
            ? computer.runnerKind()
            : (computer.runnerId() == null ? RunnerStore.LOCAL_RUNNER_KIND : null);
    if (runnerKind != null) {
      entry.put("runner_kind", runnerKind);
    }
    var threadTitles = titlesByThread.getOrDefault(thread.id(), Map.of());
    List<Map<String, Object>> sessions;
    if (computer.state() != ComputerStore.State.RUNNING) {
      sessions = List.of();
    } else if (computer.runnerId() != null) {
      if (remote.hasRunner(computer.runnerId())) {
        remote.enforceRunnerAccess(computer.runnerId(), thread.ownerId(), personId);
        var remoteListed =
            remote.listSessions(
                computer.runnerId(), handle, computer.project(), computer.workspace());
        sessions =
            WorkspaceSessionsResponse.Session.threadSessions(remoteListed, handle, threadTitles);
      } else {
        sessions = List.of();
      }
    } else {
      sessions =
          WorkspaceSessionsResponse.Session.threadSessionsFor(
              allSessions, computer.project(), computer.workspace(), handle, threadTitles);
    }
    entry.put("sessions", sessions);
    return entry;
  }
}
