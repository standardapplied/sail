/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.api.MessagingRouter;
import ai.singlr.sail.api.PortalsAndDocs;
import ai.singlr.sail.config.ApnsConfig;
import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.GracefulShutdown;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.mainloop.EventTriggerDispatcher;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.push.ApnsClient;
import ai.singlr.sail.push.PushNotificationDispatcher;
import ai.singlr.sail.runner.RemoteTerminalRelay;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Optional;
import java.util.function.ToLongFunction;

/**
 * Resolves host/CLI APNs configuration and boots {@link ApnsClient} + {@link
 * PushNotificationDispatcher} for {@link ServerStartCommand}, bridging both local {@code
 * sail-pty-host} sessions (via host dispatch authority) and remote runner sessions for host-side
 * terminal attention pushes.
 */
final class ServerPush {

  private ServerPush() {}

  static ApnsConfig resolveConfig(String keyId, String teamId, String keyPath, String topic)
      throws IOException {
    var hostConfigPath = SailPaths.hostConfigPath();
    var base =
        Files.exists(hostConfigPath)
            ? HostYaml.fromMap(YamlUtil.parseFile(hostConfigPath)).apns()
            : ApnsConfig.disabled();
    var effectiveKeyId = keyId != null ? keyId : base.keyId();
    var effectiveTeamId = teamId != null ? teamId : base.teamId();
    var effectiveKeyPath = keyPath != null ? keyPath : base.keyPath();
    var effectiveTopic = topic != null ? topic : base.topic();
    if (effectiveKeyId != null && effectiveKeyPath != null) {
      if (effectiveTeamId == null) {
        effectiveTeamId = ApnsConfig.DEFAULT_TEAM_ID;
      }
      if (effectiveTopic == null) {
        effectiveTopic = ApnsConfig.DEFAULT_TOPIC;
      }
    }
    return new ApnsConfig(effectiveKeyId, effectiveTeamId, effectiveKeyPath, effectiveTopic);
  }

  /** Result of wiring push + server-owned badge tracking on server startup. */
  record Wired(Optional<String> apnsTopic, ToLongFunction<String> terminalAttentionCount) {}

  static Optional<PushNotificationDispatcher> boot(
      ApnsConfig config,
      MessagingRouter.Stores messaging,
      Optional<RemoteTerminalRelay> remoteTerminal,
      ToLongFunction<String> terminalAttentionCount,
      GracefulShutdown shutdown)
      throws IOException {
    if (!config.isConfigured()) {
      return Optional.empty();
    }
    var client = ApnsClient.fromConfig(config, messaging.clock());
    var dispatcher =
        new PushNotificationDispatcher(
            messaging.devices(),
            messaging.inbox(),
            client,
            messaging.hub()::isPersonViewingThread,
            (personId, threadId) ->
                readTerminalSessions(
                    messaging, remoteTerminal, SailPaths.ptySocketPath(), personId, threadId),
            terminalAttentionCount,
            messaging.runners()::threadOwner);
    messaging.hub().setHasExternalPushSubscribers(dispatcher::hasRegisteredDevices);
    // GracefulShutdown closes in LIFO order: close dispatcher first to drain in-flight sends,
    // then close the underlying HTTP/2 APNs client.
    shutdown.register(client).register(dispatcher);
    return Optional.of(dispatcher);
  }

  static Wired wire(
      String keyId,
      String teamId,
      String keyPath,
      String topic,
      MessagingRouter.Stores messaging,
      Optional<RemoteTerminalRelay> remoteTerminal,
      EventTriggerDispatcher eventTriggers,
      PortalsAndDocs portalsAndDocs,
      GracefulShutdown shutdown)
      throws IOException {
    var attention =
        new TerminalAttentionService(messaging, remoteTerminal, SailPaths.ptySocketPath());
    shutdown.register(attention);
    var config = resolveConfig(keyId, teamId, keyPath, topic);
    var dispatcher =
        boot(config, messaging, remoteTerminal, attention::countUnattachedAttention, shutdown);
    messaging
        .hub()
        .setOnAppended(
            (event, audience) -> {
              eventTriggers.onStreamEvent(event, audience);
              portalsAndDocs.onStreamEvent(event);
              attention.onStreamEvent(event, audience);
              dispatcher.ifPresent(push -> push.onStreamEvent(event, audience));
            });
    return new Wired(
        config.isConfigured() ? Optional.of(config.topic()) : Optional.empty(),
        attention::countUnattachedAttention);
  }

  static Optional<List<PushNotificationDispatcher.TerminalSnapshot>> readTerminalSessions(
      MessagingRouter.Stores messaging,
      Optional<RemoteTerminalRelay> remoteTerminal,
      Path ptySocketPath,
      String personId,
      String threadId) {
    try {
      var owned = messaging.computers().owned(personId, threadId, "Not owner.").value();
      var computer = owned.computer();
      if (computer == null || computer.state() != ComputerStore.State.RUNNING) {
        return Optional.of(List.of());
      }
      var handle = messaging.fdes().byId(personId).map(FdeStore.Fde::handle).orElse("");
      if (handle.isBlank()) {
        return Optional.empty();
      }
      var project = computer.project();
      var workspace = computer.workspace();
      var place = "main".equals(workspace) ? "" : workspace;
      List<PtyMessage.SessionInfo> sessions;
      if (owned.runnerId() != null) {
        if (remoteTerminal.isEmpty()) {
          return Optional.empty();
        }
        var remote = remoteTerminal.get().tryListSessions(owned.runnerId(), handle, project, place);
        if (remote.isEmpty()) {
          return Optional.empty();
        }
        sessions = remote.get();
      } else {
        if (!Files.exists(ptySocketPath)) {
          return Optional.of(List.of());
        }
        try (var client =
            SessionClient.connect(ptySocketPath, PtyHostYield.dispatchCredential(ptySocketPath))) {
          sessions = client.list();
        }
      }
      var threadTitle =
          messaging
              .db()
              .read(
                  () ->
                      messaging
                          .db()
                          .queryOne(
                              "SELECT title FROM threads WHERE id = ?",
                              row -> row.text(0),
                              threadId)
                          .orElse(""));
      var userTitles = messaging.terminalSessionTitles(threadId);
      return Optional.of(
          filterOwnedTerminalSnapshots(sessions, handle, project, place, threadTitle, userTitles));
    } catch (MessagingNotFoundException | MessagingRefusedException gone) {
      // Thread, channel, or ownership is authoritatively gone: return empty so any prior
      // terminal_attention alerts withdraw cleanly.
      return Optional.of(List.of());
    } catch (Exception e) {
      System.err.println(
          "  [push] failed to read terminal sessions for " + threadId + ": " + e.getMessage());
      return Optional.empty();
    }
  }

  static List<PushNotificationDispatcher.TerminalSnapshot> filterOwnedTerminalSnapshots(
      List<PtyMessage.SessionInfo> sessions,
      String handle,
      String project,
      String place,
      String threadTitle,
      java.util.Map<String, String> userTitles) {
    return sessions.stream()
        .filter(
            info ->
                info.live()
                    && !info.agent().signIn()
                    && handle.equals(info.opener())
                    && info.project().equals(project)
                    && info.workspace().equals(place))
        .map(
            info ->
                new PushNotificationDispatcher.TerminalSnapshot(
                    threadTitle,
                    info.name(),
                    userTitles.get(info.name()),
                    info.attached(),
                    info.attention()))
        .toList();
  }
}
