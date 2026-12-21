/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.util.Objects;

/**
 * Resolves the live chat session and target computer for interactive and proactive thread turns,
 * ending stale sessions, materializing channel capabilities, and handling refusal reporting.
 */
final class TurnSessions {

  record Target(String session, ThreadStore.Computer computer) {}

  record Resolution(Target target, String refusedReason) {}

  private final MessagingRouter.Stores stores;
  private final ChatOfThread seam;
  private final TurnComputers computers;
  private final ThreadTurnTap tap;

  TurnSessions(
      MessagingRouter.Stores stores,
      ChatOfThread seam,
      TurnComputers computers,
      ThreadTurnTap tap) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.seam = Objects.requireNonNull(seam, "seam");
    this.computers = Objects.requireNonNull(computers, "computers");
    this.tap = Objects.requireNonNull(tap, "tap");
  }

  Resolution resolve(TurnStore.Waiting waiting, boolean recordFailure) {
    return resolve(waiting, waiting.agent(), recordFailure);
  }

  Resolution resolve(TurnStore.Waiting waiting, String sessionHarness, boolean recordFailure) {
    var logicalAgent = waiting.agent();
    var ownerAgent = logicalAgent.equals(sessionHarness) ? null : logicalAgent;
    for (var open : seam.openSessions(waiting.threadId())) {
      var openAgent = open.logicalAgent();
      if (!openAgent.equals(logicalAgent)
          && !stores.agents().participating(waiting.threadId(), openAgent)) {
        seam.end(open.id());
      }
    }
    var existing = seam.openSession(waiting.threadId(), logicalAgent).orElse(null);
    ThreadStore.Computer computer;
    try {
      computer = computers.of(waiting);
    } catch (ApiException | IllegalArgumentException refused) {
      return refused(waiting, refused.getMessage(), recordFailure);
    }
    if (computer == null) {
      if (existing != null && !waitsIn(existing, waiting, sessionHarness)) {
        seam.end(existing.id());
      }
      return new Resolution(null, null);
    }
    var sameBox =
        existing != null
            && existing.logicalAgent().equals(logicalAgent)
            && existing.harness().equals(sessionHarness)
            && existing.project().equals(computer.project())
            && existing.workspace().equals(computer.workspace());
    boolean mcpChanged;
    try {
      mcpChanged =
          tap.policy()
              .prepareTurn(
                  waiting.threadId(),
                  waiting.channelId(),
                  computer.project(),
                  computer.workspace(),
                  sessionHarness,
                  !sameBox);
    } catch (ApiException | IllegalArgumentException refused) {
      return refused(waiting, refused.getMessage(), recordFailure);
    }
    if (sameBox && !mcpChanged) {
      return new Resolution(new Target(existing.id(), computer), null);
    }
    if (existing != null) {
      seam.end(existing.id());
    }
    try {
      var session =
          seam.open(
              waiting.threadId(),
              waiting.ownerId(),
              computer.project(),
              computer.workspace(),
              sessionHarness,
              ownerAgent,
              ThreadWorkspaces.hasStoredLogin(stores.fdes(), waiting.ownerId(), sessionHarness));
      tap.track(session);
      return new Resolution(new Target(session, computer), null);
    } catch (ApiException | IllegalArgumentException refused) {
      return refused(waiting, refused.getMessage(), recordFailure);
    }
  }

  private Resolution refused(TurnStore.Waiting waiting, String reason, boolean recordFailure) {
    if (recordFailure) {
      stores.messages().note(waiting.threadId(), waiting.agent(), reason);
      tap.policy().onTurnFailed(waiting.threadId(), reason);
    }
    return new Resolution(null, reason);
  }

  private static boolean waitsIn(
      ChatStore.Chat existing, TurnStore.Waiting waiting, String sessionHarness) {
    var held = waiting.computer();
    return held != null
        && held.present()
        && existing.logicalAgent().equals(waiting.agent())
        && existing.harness().equals(sessionHarness)
        && existing.project().equals(held.project())
        && existing.workspace().equals(held.workspace());
  }
}
