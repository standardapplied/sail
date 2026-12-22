/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.api.MessagingRouter;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.runner.RemoteTerminalRelay;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.FdeStore;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.Executor;
import java.util.function.Supplier;

/**
 * Counts live, non-sign-in terminal sessions owned by a person across their running visible Cloud
 * thread computers (local {@code sail-pty-host} and online remote runners) whose {@code
 * attention.kind} is non-empty and whose shown subscriber count {@code attached == 0}.
 *
 * <p>Reports whether every required host and runner answered ({@link CountResult#complete()}) so
 * callers never mistake a transient runner or local-host failure for an authoritative {@code 0}.
 */
final class TerminalAttentionCounter {

  /** Result of counting unattached attending terminal sessions across local and remote hosts. */
  record CountResult(long count, boolean complete) {
    static final CountResult ZERO = new CountResult(0L, true);
  }

  private record PlaceKey(String project, String workspace) {}

  private static final Duration REMOTE_LIST_TIMEOUT = Duration.ofMillis(1500);
  private static final Executor VIRTUAL_FANOUT =
      task -> Thread.ofVirtual().name("sail-badge-rpc").start(task);

  private final MessagingRouter.Stores messaging;
  private final Optional<RemoteTerminalRelay> remoteTerminal;
  private final Supplier<Optional<List<PtyMessage.SessionInfo>>> localSessions;

  TerminalAttentionCounter(
      MessagingRouter.Stores messaging,
      Optional<RemoteTerminalRelay> remoteTerminal,
      Path ptySocketPath) {
    this(messaging, remoteTerminal, () -> listLocalSessions(ptySocketPath));
  }

  TerminalAttentionCounter(
      MessagingRouter.Stores messaging,
      Optional<RemoteTerminalRelay> remoteTerminal,
      Supplier<Optional<List<PtyMessage.SessionInfo>>> localSessions) {
    this.messaging = Objects.requireNonNull(messaging, "messaging");
    this.remoteTerminal = Objects.requireNonNull(remoteTerminal, "remoteTerminal");
    this.localSessions = Objects.requireNonNull(localSessions, "localSessions");
  }

  /** Must be called outside any SQLite read or write transaction. */
  CountResult countUnattachedAttention(String personId) {
    if (Strings.isBlank(personId)) {
      return CountResult.ZERO;
    }
    var active = messaging.threads().runningActive(personId).value();
    var localPlaces = new HashSet<PlaceKey>();
    var remotePlaces = new HashMap<String, Set<PlaceKey>>();
    for (var entry : active) {
      var thread = entry.thread();
      var computer = thread.computer();
      if (!thread.ownerId().equals(personId)
          || computer == null
          || computer.state() != ComputerStore.State.RUNNING) {
        continue;
      }
      var place = "main".equals(computer.workspace()) ? "" : computer.workspace();
      var key = new PlaceKey(computer.project(), place);
      if (computer.runnerId() != null) {
        remotePlaces.computeIfAbsent(computer.runnerId(), ignored -> new HashSet<>()).add(key);
      } else {
        localPlaces.add(key);
      }
    }
    if (localPlaces.isEmpty() && remotePlaces.isEmpty()) {
      return CountResult.ZERO;
    }
    var handle = messaging.fdes().byId(personId).map(FdeStore.Fde::handle).orElse("");
    if (handle.isBlank()) {
      return CountResult.ZERO;
    }
    var count = 0L;
    var complete = true;
    if (!localPlaces.isEmpty()) {
      var local = localSessions.get();
      if (local.isPresent()) {
        count += countMatching(local.get(), handle, localPlaces);
      } else {
        complete = false;
      }
    }
    if (!remotePlaces.isEmpty()) {
      if (remoteTerminal.isEmpty()) {
        complete = false;
      } else {
        var remote = countRemote(remoteTerminal.get(), handle, remotePlaces);
        count += remote.count();
        complete &= remote.complete();
      }
    }
    return new CountResult(count, complete);
  }

  private static CountResult countRemote(
      RemoteTerminalRelay relay, String handle, Map<String, Set<PlaceKey>> remotePlaces) {
    if (remotePlaces.size() == 1) {
      var only = remotePlaces.entrySet().iterator().next();
      var listed = relay.tryListSessions(only.getKey(), handle, null, null, REMOTE_LIST_TIMEOUT);
      return listed.isPresent()
          ? new CountResult(countMatching(listed.get(), handle, only.getValue()), true)
          : new CountResult(0L, false);
    }
    var futures = new ArrayList<CompletableFuture<CountResult>>(remotePlaces.size());
    for (var entry : remotePlaces.entrySet()) {
      var runnerId = entry.getKey();
      var places = entry.getValue();
      futures.add(
          CompletableFuture.supplyAsync(
              () -> {
                var listed =
                    relay.tryListSessions(runnerId, handle, null, null, REMOTE_LIST_TIMEOUT);
                return listed.isPresent()
                    ? new CountResult(countMatching(listed.get(), handle, places), true)
                    : new CountResult(0L, false);
              },
              VIRTUAL_FANOUT));
    }
    var total = 0L;
    var complete = true;
    for (var future : futures) {
      var partial = future.join();
      total += partial.count();
      complete &= partial.complete();
    }
    return new CountResult(total, complete);
  }

  private static long countMatching(
      List<PtyMessage.SessionInfo> sessions, String handle, Set<PlaceKey> places) {
    if (sessions == null || sessions.isEmpty()) {
      return 0L;
    }
    var count = 0L;
    for (var info : sessions) {
      if (info.live()
          && !info.agent().signIn()
          && info.attached() == 0
          && info.attention() != null
          && !info.attention().isEmpty()
          && handle.equals(info.opener())
          && places.contains(new PlaceKey(info.project(), info.workspace()))) {
        count++;
      }
    }
    return count;
  }

  private static Optional<List<PtyMessage.SessionInfo>> listLocalSessions(Path ptySocketPath) {
    if (ptySocketPath == null || !Files.exists(ptySocketPath)) {
      return Optional.of(List.of());
    }
    try (var client =
        SessionClient.connect(ptySocketPath, PtyHostYield.dispatchCredential(ptySocketPath))) {
      return Optional.of(client.list());
    } catch (Exception e) {
      System.err.println("  [badge] failed to list local terminal sessions: " + e.getMessage());
      return Optional.empty();
    }
  }
}
