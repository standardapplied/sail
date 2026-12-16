/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.TurnStore;
import java.io.IOException;
import java.nio.file.Path;
import java.time.InstantSource;
import java.util.ArrayDeque;
import java.util.Deque;
import java.util.EnumMap;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Runtime-agnostic proactive Main-Loop orchestrator. Drives the exact same Thread/Turn/Inbox/Wake
 * lifecycle regardless of whether an agent runs on {@link RuntimeKind#HELIOS} or {@link
 * RuntimeKind#HARNESS}.
 */
public final class MainLoopCoordinator {

  /** Internal wake event enqueued automatically when a child thread settles. */
  public record ChildSettledWake(
      String parentThreadId, String childThreadId, String status, String summary) {}

  private final String companyId;
  private final RuntimeKind.CompanyPolicy companyPolicy;
  private final SailCompanyActions.Stores stores;
  private final ChatStore chatStore;
  private final TurnStore turnStore;
  private final ColdTraceSessionStore traceStore;
  private final Path runtimeDir;
  private final InstantSource clock;
  private final Map<RuntimeKind, AgentRuntime> runtimes = new EnumMap<>(RuntimeKind.class);
  private final Map<String, Set<String>> approvedKeysByThread = new ConcurrentHashMap<>();
  private final Map<String, String> activeChatSessionByThread = new ConcurrentHashMap<>();
  private final Deque<ChildSettledWake> parentWakeQueue = new ArrayDeque<>();

  public MainLoopCoordinator(
      String companyId,
      RuntimeKind.CompanyPolicy companyPolicy,
      SailCompanyActions.Stores stores,
      ChatStore chatStore,
      TurnStore turnStore,
      ColdTraceSessionStore traceStore,
      Path runtimeDir,
      InstantSource clock,
      AgentRuntime... availableRuntimes) {
    this.companyId = Objects.requireNonNull(companyId, "companyId");
    this.companyPolicy = Objects.requireNonNull(companyPolicy, "companyPolicy");
    this.stores = Objects.requireNonNull(stores, "stores");
    this.chatStore = Objects.requireNonNull(chatStore, "chatStore");
    this.turnStore = Objects.requireNonNull(turnStore, "turnStore");
    this.traceStore = Objects.requireNonNull(traceStore, "traceStore");
    this.runtimeDir = Objects.requireNonNull(runtimeDir, "runtimeDir");
    this.clock = Objects.requireNonNull(clock, "clock");
    for (var runtime : availableRuntimes) {
      this.runtimes.put(runtime.kind(), runtime);
    }
  }

  /** Wakes an agent on a Sail thread using its configured {@link RuntimeKind}. */
  public AgentRuntime.RunResult wake(
      RuntimeKind.AgentProfile agent,
      String threadId,
      String sessionId,
      String prompt,
      Path workspaceDir)
      throws IOException {
    var thread = stores.threads().thread(agent.ownerId(), threadId).value();
    var link =
        stores
            .hierarchy()
            .linkOf(threadId)
            .orElse(new ThreadHierarchy.Link(threadId, null, 0, null));
    var chatSessionId = ensureOpenTurn(agent, threadId);
    var runId = "run-" + Ids.newId();
    var approvedKeys =
        approvedKeysByThread.computeIfAbsent(threadId, ignored -> ConcurrentHashMap.newKeySet());

    var scope =
        new SailCompanyActions.Scope(
            threadId,
            thread.channelId(),
            agent.ownerId(),
            agent.slug(),
            chatSessionId,
            agent.approvalPolicy(),
            link.spawnDepth(),
            SailCompanyActions.DEFAULT_MAX_SPAWNS_PER_RUN);
    var actions = new SailCompanyActions(stores, scope, approvedKeys, null);

    var cliDir = runtimeDir.resolve("bin");
    SailCompanySocket.installCli(cliDir, workspaceDir);
    var socketPath = runtimeDir.resolve("co-" + Ids.newId().toString().substring(0, 8) + ".sock");

    AgentRuntime.RunResult result;
    try (var ignoredSocket = SailCompanySocket.start(socketPath, actions)) {
      var runtime = runtimes.get(agent.runtimeKind());
      if (runtime == null) {
        throw new IllegalStateException("No runtime registered for " + agent.runtimeKind());
      }
      result =
          runtime.execute(
              new AgentRuntime.RunRequest(
                  sessionId,
                  runId,
                  companyId,
                  companyPolicy,
                  agent,
                  threadId,
                  thread.channelId(),
                  prompt,
                  workspaceDir,
                  socketPath,
                  cliDir,
                  actions,
                  link.cloakOverride(),
                  traceStore));
    }

    if (result.status() == AgentRuntime.Status.COMPLETED) {
      if (result.finalText() != null && !result.finalText().isBlank()) {
        stores
            .messages()
            .postMessage(
                agent.ownerId(),
                threadId,
                "turn-final-" + runId,
                result.finalText(),
                ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
                java.util.List.of());
      }
      closeTurn(threadId, chatSessionId);
      traceStore.recordReward(result.traceId(), null, "done");
      if (link.parentThreadId() != null) {
        parentWakeQueue.addLast(
            new ChildSettledWake(link.parentThreadId(), threadId, "completed", result.finalText()));
      }
    }
    return result;
  }

  /**
   * Human approves an open Sail Inbox approval card and resumes the suspended thread (opening a
   * brand-new {@code AgentSession} from {@link ColdTraceSessionStore} on Helios, or re-invoking the
   * CLI on Harness).
   */
  public AgentRuntime.RunResult approveAndResume(
      RuntimeKind.AgentProfile agent,
      String threadId,
      String sessionId,
      String approvalRequestId,
      long askSeq,
      String pausedTraceId,
      Path workspaceDir)
      throws IOException {
    stores
        .asks()
        .answered(
            agent.ownerId(),
            threadId,
            askSeq,
            "approve-" + Ids.newId(),
            new ChatWire.Reply(ChatWire.Decision.ALLOW, null, java.util.List.of()),
            clock.instant());
    approvedKeysByThread
        .computeIfAbsent(threadId, ignored -> ConcurrentHashMap.newKeySet())
        .add(approvalRequestId);
    if (pausedTraceId != null) {
      traceStore.recordReward(pausedTraceId, true, null);
    }
    var resumed =
        wake(
            agent,
            threadId,
            sessionId,
            "Human approved request " + approvalRequestId + ". Complete the action and finish.",
            workspaceDir);
    traceStore.recordReward(resumed.traceId(), true, "done");
    return resumed;
  }

  /** Polls the next queued {@code child_thread.settled} wake event, if any. */
  public ChildSettledWake pollParentWake() {
    return parentWakeQueue.pollFirst();
  }

  private String ensureOpenTurn(RuntimeKind.AgentProfile agent, String threadId) {
    var harnessName = "claude-code";
    var chatSessionId = activeChatSessionByThread.get(threadId);
    if (chatSessionId != null && stores.asks().openTurnThreadId(chatSessionId).isPresent()) {
      return chatSessionId;
    }
    if (chatSessionId == null) {
      chatSessionId = "chat-" + Ids.newId();
      chatStore.open(
          new ChatStore.Chat(
              chatSessionId,
              agent.ownerId(),
              "app",
              "main",
              harnessName,
              "default",
              false,
              null,
              false,
              false,
              0,
              clock.instant(),
              null,
              threadId));
      activeChatSessionByThread.put(threadId, chatSessionId);
    }
    var handedFrom =
        stores.hierarchy().ensureThreadAgent(threadId, harnessName, clock.instant().toEpochMilli());
    var thread = stores.threads().thread(agent.ownerId(), threadId).value();
    var lastSeq = thread.last() == null ? 0L : thread.last().seq();
    if (lastSeq <= handedFrom) {
      var posted =
          stores
              .messages()
              .postMessage(
                  agent.ownerId(),
                  threadId,
                  "wake-" + Ids.newId(),
                  "Proactive wake triggered for @" + agent.slug(),
                  ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
                  java.util.List.of())
              .value();
      lastSeq = posted.seq();
    }
    turnStore
        .claim(threadId, harnessName, chatSessionId, handedFrom, lastSeq)
        .orElseThrow(() -> new IllegalStateException("Failed to claim turn on thread " + threadId));
    return chatSessionId;
  }

  private void closeTurn(String threadId, String chatSessionId) {
    turnStore.closed(
        chatSessionId, 0L, new TurnStore.Usage(0L, 0L, 0.0, 1L), clock.instant(), null);
  }
}
