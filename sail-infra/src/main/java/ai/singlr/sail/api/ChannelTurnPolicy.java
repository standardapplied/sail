/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.capability.IntegrationStore;
import ai.singlr.sail.engine.CapabilityMaterializer;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ContainerSailBinary;
import ai.singlr.sail.engine.PersonAuthStore;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.harness.HarnessChat;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.mainloop.TurnLifecycle;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineSummaries;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerRpc;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.TurnStore;
import java.io.IOException;
import java.time.Duration;
import java.time.InstantSource;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.TimeoutException;

/**
 * Wires fail-closed MCP tool policies ({@link IntegrationStore#evaluateToolPolicy}), container
 * capability materialization ({@link CapabilityMaterializer}), channel pause enforcement, and
 * routine approval policies and budget caps ({@link RoutineStore}) into thread turns.
 */
final class ChannelTurnPolicy implements TurnPolicy {

  private static final java.util.Set<String> COMPANY_CLI_SKILLS =
      java.util.Set.of("sail-company", "sail-office");

  private final Sqlite db;
  private final RoutineStore routines;
  private final IntegrationStore integrations;
  private final ThreadMessages messages;
  private final InstantSource clock;
  private final CapabilityMaterializer materializer;
  private final ShellExec shell;
  private final TurnLifecycle lifecycle;
  private final RunnerStore runners;
  private final RunnerRegistry registry;
  private final PersonAuthStore personAuth;
  private final Map<String, String> remoteFingerprints = CapabilityMaterializer.boundedLru();
  private final Map<String, String> remoteMcpFingerprints = CapabilityMaterializer.boundedLru();

  ChannelTurnPolicy(
      Sqlite db,
      RoutineStore routines,
      IntegrationStore integrations,
      ThreadMessages messages,
      InstantSource clock) {
    this(db, routines, integrations, messages, clock, null, null, TurnLifecycle.NOOP, null, null);
  }

  ChannelTurnPolicy(
      Sqlite db,
      RoutineStore routines,
      IntegrationStore integrations,
      ThreadMessages messages,
      InstantSource clock,
      CapabilityMaterializer materializer,
      ShellExec shell) {
    this(
        db,
        routines,
        integrations,
        messages,
        clock,
        materializer,
        shell,
        TurnLifecycle.NOOP,
        null,
        null);
  }

  ChannelTurnPolicy(
      Sqlite db,
      RoutineStore routines,
      IntegrationStore integrations,
      ThreadMessages messages,
      InstantSource clock,
      CapabilityMaterializer materializer,
      ShellExec shell,
      TurnLifecycle lifecycle) {
    this(db, routines, integrations, messages, clock, materializer, shell, lifecycle, null, null);
  }

  ChannelTurnPolicy(
      Sqlite db,
      RoutineStore routines,
      IntegrationStore integrations,
      ThreadMessages messages,
      InstantSource clock,
      CapabilityMaterializer materializer,
      ShellExec shell,
      TurnLifecycle lifecycle,
      RunnerStore runners,
      RunnerRegistry registry) {
    this(
        db,
        routines,
        integrations,
        messages,
        clock,
        materializer,
        shell,
        lifecycle,
        runners,
        registry,
        null);
  }

  ChannelTurnPolicy(
      Sqlite db,
      RoutineStore routines,
      IntegrationStore integrations,
      ThreadMessages messages,
      InstantSource clock,
      CapabilityMaterializer materializer,
      ShellExec shell,
      TurnLifecycle lifecycle,
      RunnerStore runners,
      RunnerRegistry registry,
      PersonAuthStore personAuth) {
    this.db = Objects.requireNonNull(db, "db");
    this.routines = Objects.requireNonNull(routines, "routines");
    this.integrations = Objects.requireNonNull(integrations, "integrations");
    this.messages = Objects.requireNonNull(messages, "messages");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.materializer = materializer;
    this.shell = shell;
    this.lifecycle = Objects.requireNonNull(lifecycle, "lifecycle");
    this.runners = runners;
    this.registry = registry;
    this.personAuth = personAuth;
  }

  @Override
  public boolean isChannelPaused(String channelId) {
    return routines.isChannelPaused(channelId);
  }

  @Override
  public boolean dispatchCompanyAgentTurn(TurnStore.Waiting waiting, long handedTo) {
    var routine = routines.findById(waiting.agent()).orElse(null);
    if (routine == null) {
      return true;
    }
    if (!routine.enabled()
        || routines.isCompanyPaused()
        || routines.isChannelPaused(waiting.channelId())
        || routines.isChannelPaused(routine.channelId())) {
      return false;
    }
    var budgetRefusal = RoutineSummaries.checkDailyBudgetExceeded(db, routine, clock.instant());
    if (budgetRefusal.isPresent()) {
      messages.note(
          waiting.threadId(),
          "sail",
          "Could not wake " + routine.name() + ": " + budgetRefusal.get());
      return true;
    }
    var container =
        waiting.computer() != null
                && waiting.computer().state() == ComputerStore.State.RUNNING
                && !waiting.computer().shared()
            ? PortalsAndDocs.containerName(waiting.computer())
            : null;
    var prompt = formatBatch(waiting, waiting.messages(), container);
    return lifecycle.onCompanyAgentMentioned(routine, waiting, handedTo, prompt);
  }

  @Override
  public String formatBatch(
      TurnStore.Waiting waiting, List<TurnStore.WaitingMessage> handed, String container) {
    return ReferenceExpander.formatForPolicy(
        db, shell, runners, registry, waiting, handed, container);
  }

  @Override
  public boolean prepareTurn(
      String threadId,
      String channelId,
      String project,
      String workspace,
      String harness,
      boolean force) {
    var skillOwnerId = threadId == null ? null : personalSkillOwner(threadId);
    var sharedComputer =
        threadId != null
            && db.read(
                () ->
                    db.queryOne(
                            "SELECT shared FROM thread_computers WHERE thread_id = ?1",
                            row -> row.integer(0) != 0,
                            threadId)
                        .orElse(false));
    if (runners != null && registry != null && threadId != null) {
      var runnerOpt = RunnerRpc.assignedRunner(runners, threadId);
      if (runnerOpt.isPresent()) {
        return prepareRemoteTurn(
            runnerOpt.get(),
            threadId,
            channelId,
            skillOwnerId,
            project,
            workspace,
            harness,
            force,
            sharedComputer);
      }
    }
    var container = project + "-" + workspace;
    var mcpChanged =
        prepareLocalTurn(channelId, skillOwnerId, container, harness, force, sharedComputer);
    TurnPersonAuth.seedLocal(
        shell,
        TurnPersonAuth.resolveStore(db, personAuth),
        container,
        TurnPersonAuth.threadOwner(db, threadId));
    return mcpChanged;
  }

  private boolean prepareRemoteTurn(
      RunnerStore.Runner runner,
      String threadId,
      String channelId,
      String ownerId,
      String project,
      String workspace,
      String harness,
      boolean force,
      boolean sharedComputer) {
    var mcpChanged = false;
    if (materializer != null) {
      var excluded = sharedComputer ? COMPANY_CLI_SKILLS : java.util.Set.<String>of();
      var bundle = materializer.renderBundle(channelId, ownerId, ownerId != null, excluded);
      var key = runner.id() + ":" + project + "/" + workspace + ":" + harness;
      var prevFp = remoteFingerprints.get(key);
      var prevMcp = remoteMcpFingerprints.get(key);
      if (force || !bundle.fingerprint().equals(prevFp)) {
        var params = new LinkedHashMap<String, Object>();
        params.put("project", project);
        params.put("workspace", workspace);
        params.put("thread_id", threadId);
        params.put("harness", harness);
        params.put("skills", bundle.skillsMd());
        if (bundle.mcpJson() != null) {
          params.put("mcp_json", bundle.mcpJson());
        }
        try {
          RunnerRpc.invoke(registry, runner.id(), "turn.prepare", params, Duration.ofSeconds(30));
        } catch (InterruptedException e) {
          Thread.currentThread().interrupt();
          throw new ApiException(
              ErrorCode.CONTAINER_ERROR, "Interrupted while materializing remote capabilities.");
        } catch (Exception e) {
          throw new ApiException(
              ErrorCode.CONTAINER_ERROR,
              "Failed to materialize capabilities on runner '"
                  + runner.name()
                  + "': "
                  + e.getMessage());
        }
        remoteFingerprints.put(key, bundle.fingerprint());
        remoteMcpFingerprints.put(key, bundle.mcpFingerprint());
        mcpChanged = prevMcp != null && !bundle.mcpFingerprint().equals(prevMcp);
      }
    }
    if (runner.kind() == RunnerStore.Kind.CLOUD_INCUS) {
      seedRemotePersonAuth(runner, threadId, project, workspace);
    }
    return mcpChanged;
  }

  void seedRemotePersonAuth(
      RunnerStore.Runner runner, String threadId, String project, String workspace) {
    TurnPersonAuth.seedRemote(
        runners,
        registry,
        TurnPersonAuth.resolveStore(db, personAuth),
        runner,
        threadId,
        project,
        workspace);
  }

  @Override
  public void seedThreadPersonAuth(String threadId) {
    TurnPersonAuth.seedThread(
        db, shell, runners, registry, TurnPersonAuth.resolveStore(db, personAuth), threadId);
  }

  @Override
  public void ensureLocalSignInAuthMount(String container, String personId) {
    TurnPersonAuth.seedLocal(
        shell, TurnPersonAuth.resolveStore(db, personAuth), container, personId);
  }

  @Override
  public boolean captureLocalSignInAuth(String container, String personId, String harness) {
    return TurnPersonAuth.captureLocal(
        db,
        shell,
        TurnPersonAuth.resolveStore(db, personAuth),
        container,
        personId,
        harness,
        clock.instant());
  }

  @Override
  public boolean prepareTurn(String channelId, String container, String harness, boolean force) {
    return prepareLocalTurn(channelId, null, container, harness, force, false);
  }

  private boolean prepareLocalTurn(
      String channelId,
      String ownerId,
      String container,
      String harness,
      boolean force,
      boolean sharedComputer) {
    if (materializer == null || shell == null) {
      return false;
    }
    try {
      var excludedBuiltIns = java.util.Set.<String>of();
      if (sharedComputer || !ContainerSailBinary.ensureAvailableForCompanySkill(shell, container)) {
        excludedBuiltIns = COMPANY_CLI_SKILLS;
        if (!sharedComputer) {
          System.err.println(
              "  [turn] Warning: "
                  + ContainerSailBinary.CONTAINER_BINARY_PATH
                  + " is unavailable in "
                  + container
                  + "; withholding sail-company and sail-office skills.");
        }
      }
      return materializer
          .materializeContainer(
              shell,
              container,
              Harnesses.of(harness),
              channelId,
              ownerId,
              ownerId != null,
              force,
              excludedBuiltIns)
          .mcpChanged();
    } catch (IOException | TimeoutException e) {
      throw new ApiException(
          ErrorCode.CONTAINER_ERROR,
          "Failed to materialize channel skills or MCP configuration: " + e.getMessage());
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new ApiException(
          ErrorCode.CONTAINER_ERROR, "Interrupted while materializing channel capabilities.");
    }
  }

  private String personalSkillOwner(String threadId) {
    var found =
        db.read(
            () ->
                db.queryOne(
                    "SELECT owner_id, direct FROM threads WHERE id = ?1",
                    row -> new String[] {row.text(0), row.text(1)},
                    threadId));
    return found
        .filter(row -> "owner".equals(row[1]))
        .map(
            row -> {
              var ownerId = row[0];
              var activeRun = routines.activeRunForThread(threadId);
              if (activeRun.isPresent()) {
                return activeRun.get().isOwnerTriggered(ownerId) ? ownerId : null;
              }
              return ownerId;
            })
        .orElse(null);
  }

  @Override
  public Decision decide(String threadId, ChatItem.Request request) {
    if (request instanceof ChatItem.Permission permission) {
      return decidePermission(threadId, permission);
    }
    if (request instanceof ChatItem.Plan) {
      return RoutineSummaries.approvalPolicyForThread(db, threadId)
          .filter(policy -> policy == ApprovalPolicy.AUTO)
          .map(ignored -> Decision.ALLOW)
          .orElse(Decision.ASK_INBOX);
    }
    return Decision.ASK_INBOX;
  }

  @Override
  public void onTurnStarting(String threadId, String session, String container) {
    lifecycle.onTurnStarting(threadId, session, container);
  }

  @Override
  public boolean hasPendingApproval(String threadId) {
    return lifecycle.hasPendingApproval(threadId);
  }

  @Override
  public void onAskOpened(String threadId) {
    routines.markWaitingApproval(threadId);
    lifecycle.onAskOpened(threadId);
  }

  @Override
  public void onAskAnswered(String threadId) {
    onAskAnswered(threadId, null, null, null);
  }

  @Override
  public void onAskAnswered(
      String threadId, String approvedKey, String editedKey, String editedText) {
    routines.markResumed(threadId);
    lifecycle.onAskAnswered(threadId, approvedKey, editedKey, editedText);
  }

  @Override
  public void onAskWithdrawn(String threadId) {
    routines.markResumed(threadId);
  }

  @Override
  public void onTurnClosed(
      String threadId,
      String session,
      long lastItemSeq,
      TurnStore.Usage usage,
      boolean wroteVisible) {
    if (lifecycle.hasPendingApproval(threadId)) {
      routines.markWaitingApproval(threadId);
    } else {
      var billingSource =
          session == null
              ? null
              : new ChatStore(db)
                  .find(session)
                  .map(chat -> chat.inside() ? "subscription" : "api_key")
                  .orElse(null);
      var effectiveVisible = wroteVisible || lifecycle.performedSideEffect(threadId);
      finishRoutineTurn(threadId, usage, billingSource, effectiveVisible);
    }
    lifecycle.onTurnClosed(threadId, session, lastItemSeq, usage);
  }

  @Override
  public void onTurnClosed(String threadId, TurnStore.Usage usage) {
    finishRoutineTurn(threadId, usage, null, true);
  }

  private void finishRoutineTurn(
      String threadId, TurnStore.Usage usage, String billingSource, boolean wroteVisible) {
    var addedCents =
        usage != null && usage.costUsd() != null ? Math.round(usage.costUsd() * 100.0) : 0L;
    routines
        .finishTurnForThread(threadId, addedCents, billingSource, wroteVisible, clock.instant())
        .ifPresent(
            cap ->
                messages.note(
                    threadId,
                    "sail",
                    "Routine stopped: budget cap of " + cap + " cents exceeded."));
  }

  @Override
  public void onTurnCut(String threadId, String session, String reason) {
    if (!lifecycle.isAwaitingProactive(threadId)) {
      routines.failActiveRunForThread(threadId, reason, clock.instant());
    }
    lifecycle.onTurnCut(threadId, session, reason);
  }

  @Override
  public void onTurnFailed(String threadId, String reason) {
    onTurnFailed(threadId, null, reason);
  }

  @Override
  public void onTurnFailed(String threadId, String session, String reason) {
    if (!lifecycle.isAwaitingProactive(threadId)) {
      routines.failActiveRunForThread(threadId, reason, clock.instant());
    }
    lifecycle.onTurnFailed(threadId, session, reason);
  }

  private Decision decidePermission(String threadId, ChatItem.Permission permission) {
    if (HarnessChat.isDisallowedPersonalConnector(permission)) {
      return Decision.DENY;
    }
    var approvalPolicy = RoutineSummaries.approvalPolicyForThread(db, threadId);
    if (permission.kind() == ChatItem.ToolKind.MCP) {
      var channelId =
          db.read(
                  () ->
                      db.queryOne(
                          "SELECT channel_id FROM threads WHERE id = ?1",
                          row -> row.text(0),
                          threadId))
              .orElse("");
      var toolName =
          permission.detail() instanceof ChatItem.Detail.Other other
              ? other.name()
              : permission.words();
      var policy = integrations.evaluateToolPolicy(channelId, toolName);
      if (policy == ToolPolicy.DENY) {
        return Decision.DENY;
      }
      if (policy == ToolPolicy.ASK_INBOX) {
        return Decision.ASK_INBOX;
      }
      if (approvalPolicy.isPresent()) {
        var approval = approvalPolicy.get();
        if (approval == ApprovalPolicy.ASK_ALL || approval == ApprovalPolicy.ASK_OUTBOUND) {
          return Decision.ASK_INBOX;
        }
      }
      return Decision.ALLOW;
    }
    if (approvalPolicy.isEmpty()) {
      return Decision.ASK_INBOX;
    }
    return switch (approvalPolicy.get()) {
      case AUTO, ASK_BLUEPRINT -> Decision.ALLOW;
      case ASK_OUTBOUND ->
          permission.kind() == ChatItem.ToolKind.WEB
                  || permission.kind() == ChatItem.ToolKind.COMMAND
              ? Decision.ASK_INBOX
              : Decision.ALLOW;
      case ASK_ALL -> Decision.ASK_INBOX;
    };
  }
}
