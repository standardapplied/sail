/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.helios;

import ai.singlr.sail.engine.CompanySocketMount;
import ai.singlr.sail.mainloop.CompanySkill;
import ai.singlr.sail.mainloop.LiveWakeExecutor;
import ai.singlr.sail.mainloop.MainLoopLifecycle;
import ai.singlr.sail.mainloop.OfficeSkill;
import ai.singlr.sail.mainloop.WakeExecutor;
import ai.singlr.sail.store.DatabaseCatalog;
import com.standardapplied.helios.core.common.CostCalculator;
import com.standardapplied.helios.session.AgentSession;
import com.standardapplied.helios.session.ResultMessage;
import com.standardapplied.helios.session.SessionLimits;
import com.standardapplied.helios.session.SessionOptions;
import com.standardapplied.helios.session.ToolOutputSpillover;
import com.standardapplied.helios.session.TurnMeter;
import com.standardapplied.helios.session.UserMessage;
import com.standardapplied.helios.session.execution.ExecutionProvider;
import com.standardapplied.helios.session.permissions.Permission;
import com.standardapplied.helios.session.permissions.PermissionMode;
import java.nio.file.Path;
import java.time.Duration;
import java.time.InstantSource;
import java.util.Objects;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.function.BooleanSupplier;

/**
 * In-process Helios Native {@link WakeExecutor}: runs proactive turns on {@link AgentSession} with
 * host-side API keys, conservative {@link HeliosPricing} cost accounting, opt-in reversible PII
 * {@link com.standardapplied.helios.core.cloak.Cloak}, crash-proof {@link ColdTraceSessionStore}
 * resumption, scoped {@code SAIL_COMPANY_SOCKET} access via {@link IncusExecutionProvider},
 * two-tier prompt caching, and FreeHand-lite primitives ({@link TurnMeter}, {@link
 * ToolOutputSpillover}).
 */
public final class HeliosWakeExecutor implements WakeExecutor {

  /** Default wall-clock ceiling for one Helios proactive turn. */
  public static final Duration DEFAULT_TURN_TIMEOUT = Duration.ofMinutes(30);

  /** Default maximum agentic turns per Helios wake. */
  public static final int DEFAULT_MAX_TURNS = 40;

  private static final String STATIC_SYSTEM_PROMPT =
      """
      You are an autonomous Sail company teammate running inside an isolated workspace computer.
      Use the workspace tools freely to inspect files, run scripts, and verify your work.
      For company state, spawning child threads, posting to other threads, updating tasks, or asking
      the owner for approval, follow the company CLI instructions below over `SAIL_COMPANY_SOCKET`.

      """
          + CompanySkill.SKILL_MD
          + "\n\n"
          + OfficeSkill.BODY_MD;

  /** Seam resolving a {@link HeliosModelResolver.ResolvedModel} for a model spec. */
  @FunctionalInterface
  public interface ModelFactory {
    HeliosModelResolver.ResolvedModel resolve(String modelSpec);
  }

  /** Seam constructing an {@link ExecutionProvider} for a container and its company socket path. */
  @FunctionalInterface
  public interface ExecutionProviderFactory {
    ExecutionProvider create(String container, String companySocketPath);
  }

  /** Sink receiving streamed assistant text deltas and step labels for one Helios turn. */
  public interface WordsSink {
    void say(String text);

    void flush();

    /** Optional step-level doing label reported on {@code QueryEvent.ToolUse} (N1). */
    default void doing(String label) {}
  }

  /** Seam creating a {@link WordsSink} so focused SSE clients receive live Helios {@code words}. */
  @FunctionalInterface
  public interface WordsStreamFactory {
    WordsSink open(String threadId, String agent, String turnId);
  }

  private final DatabaseCatalog catalog;
  private final ColdTraceSessionStore sessionStore;
  private final MainLoopLifecycle lifecycle;
  private final InstantSource clock;
  private final BooleanSupplier isClosing;
  private final ModelFactory modelFactory;
  private final ExecutionProviderFactory executionFactory;
  private final CostCalculator costCalculator;
  private final Path spilloverDir;
  private final Duration turnTimeout;
  private final ai.singlr.sail.capability.SkillRegistryStore skills;
  private final WordsStreamFactory wordsStreamFactory;

  public HeliosWakeExecutor(
      DatabaseCatalog catalog,
      ColdTraceSessionStore sessionStore,
      MainLoopLifecycle lifecycle,
      InstantSource clock,
      BooleanSupplier isClosing) {
    this(catalog, sessionStore, lifecycle, clock, isClosing, null, null);
  }

  public HeliosWakeExecutor(
      DatabaseCatalog catalog,
      ColdTraceSessionStore sessionStore,
      MainLoopLifecycle lifecycle,
      InstantSource clock,
      BooleanSupplier isClosing,
      ai.singlr.sail.capability.SkillRegistryStore skills) {
    this(catalog, sessionStore, lifecycle, clock, isClosing, skills, null);
  }

  public HeliosWakeExecutor(
      DatabaseCatalog catalog,
      ColdTraceSessionStore sessionStore,
      MainLoopLifecycle lifecycle,
      InstantSource clock,
      BooleanSupplier isClosing,
      ai.singlr.sail.capability.SkillRegistryStore skills,
      WordsStreamFactory wordsStreamFactory) {
    this(
        catalog,
        sessionStore,
        lifecycle,
        clock,
        isClosing,
        new HeliosModelResolver()::resolve,
        IncusExecutionProvider::new,
        HeliosPricing.DEFAULT,
        null,
        DEFAULT_TURN_TIMEOUT,
        skills,
        wordsStreamFactory);
  }

  public HeliosWakeExecutor(
      DatabaseCatalog catalog,
      ColdTraceSessionStore sessionStore,
      MainLoopLifecycle lifecycle,
      InstantSource clock,
      BooleanSupplier isClosing,
      ModelFactory modelFactory,
      ExecutionProviderFactory executionFactory,
      Path spilloverDir,
      Duration turnTimeout) {
    this(
        catalog,
        sessionStore,
        lifecycle,
        clock,
        isClosing,
        modelFactory,
        executionFactory,
        HeliosPricing.DEFAULT,
        spilloverDir,
        turnTimeout,
        null,
        null);
  }

  public HeliosWakeExecutor(
      DatabaseCatalog catalog,
      ColdTraceSessionStore sessionStore,
      MainLoopLifecycle lifecycle,
      InstantSource clock,
      BooleanSupplier isClosing,
      ModelFactory modelFactory,
      ExecutionProviderFactory executionFactory,
      CostCalculator costCalculator,
      Path spilloverDir,
      Duration turnTimeout) {
    this(
        catalog,
        sessionStore,
        lifecycle,
        clock,
        isClosing,
        modelFactory,
        executionFactory,
        costCalculator,
        spilloverDir,
        turnTimeout,
        null,
        null);
  }

  public HeliosWakeExecutor(
      DatabaseCatalog catalog,
      ColdTraceSessionStore sessionStore,
      MainLoopLifecycle lifecycle,
      InstantSource clock,
      BooleanSupplier isClosing,
      ModelFactory modelFactory,
      ExecutionProviderFactory executionFactory,
      CostCalculator costCalculator,
      Path spilloverDir,
      Duration turnTimeout,
      ai.singlr.sail.capability.SkillRegistryStore skills) {
    this(
        catalog,
        sessionStore,
        lifecycle,
        clock,
        isClosing,
        modelFactory,
        executionFactory,
        costCalculator,
        spilloverDir,
        turnTimeout,
        skills,
        null);
  }

  public HeliosWakeExecutor(
      DatabaseCatalog catalog,
      ColdTraceSessionStore sessionStore,
      MainLoopLifecycle lifecycle,
      InstantSource clock,
      BooleanSupplier isClosing,
      ModelFactory modelFactory,
      ExecutionProviderFactory executionFactory,
      CostCalculator costCalculator,
      Path spilloverDir,
      Duration turnTimeout,
      ai.singlr.sail.capability.SkillRegistryStore skills,
      WordsStreamFactory wordsStreamFactory) {
    this.catalog = Objects.requireNonNull(catalog, "catalog");
    this.sessionStore = Objects.requireNonNull(sessionStore, "sessionStore");
    this.lifecycle = Objects.requireNonNull(lifecycle, "lifecycle");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.isClosing = Objects.requireNonNull(isClosing, "isClosing");
    this.modelFactory = Objects.requireNonNull(modelFactory, "modelFactory");
    this.executionFactory = Objects.requireNonNull(executionFactory, "executionFactory");
    this.costCalculator = Objects.requireNonNull(costCalculator, "costCalculator");
    this.spilloverDir = spilloverDir;
    this.turnTimeout = Objects.requireNonNull(turnTimeout, "turnTimeout");
    this.skills = skills;
    this.wordsStreamFactory = wordsStreamFactory;
    if (turnTimeout.toMillis() < 1L) {
      throw new IllegalArgumentException("turnTimeout must be at least 1ms: " + turnTimeout);
    }
  }

  @Override
  public WakeOutcome execute(WakeContext context) {
    Objects.requireNonNull(context, "context");
    if (isClosing.getAsBoolean()) {
      return WakeOutcome.transientFailure("Server shutting down.");
    }
    var thread = context.thread();
    var sessionId = context.turn().session();
    var modelSpec = HeliosOutcomeMapper.resolveModelSpec(context);
    var container = HeliosOutcomeMapper.resolveContainer(context);
    if (thread.computer() != null && container == null) {
      return HeliosOutcomeMapper.unavailableContainerOutcome(thread.computer());
    }
    var approvedKey = HeliosOutcomeMapper.stringField(context.payload(), "approved_key", null);
    var editedKey = HeliosOutcomeMapper.stringField(context.payload(), "approved_edited_key", null);
    var editedText =
        HeliosOutcomeMapper.stringField(context.payload(), "approved_edited_text", null);
    if (approvedKey != null) {
      lifecycle.grantApproval(thread.id(), approvedKey, editedKey, editedText);
    }

    HeliosModelResolver.ResolvedModel resolved;
    try {
      resolved = modelFactory.resolve(modelSpec);
    } catch (RuntimeException failed) {
      return WakeOutcome.hardFailure(
          HeliosOutcomeMapper.errorMessage(null, failed, "Failed to resolve Helios model."));
    }

    var traceId = context.trace() == null ? null : context.trace().traceId();
    var traceBound = false;
    try {
      if (traceId != null) {
        sessionStore.bindTrace(sessionId, traceId);
        traceBound = true;
      }
      if (container != null) {
        lifecycle.onTurnStarting(thread.id(), sessionId, container);
      }
      return runSession(context, resolved, container);
    } catch (TimeoutException timedOut) {
      return WakeOutcome.transientFailure("Helios turn timed out after " + turnTimeout + ".");
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return WakeOutcome.transientFailure("Interrupted while running Helios turn.");
    } catch (ExecutionException failed) {
      var cause = failed.getCause() == null ? failed : failed.getCause();
      return WakeOutcome.hardFailure(
          HeliosOutcomeMapper.errorMessage(
              resolved.secretRegistry(), cause, "Helios turn failed."));
    } catch (RuntimeException failed) {
      return WakeOutcome.hardFailure(
          HeliosOutcomeMapper.errorMessage(
              resolved.secretRegistry(), failed, "Helios turn failed."));
    } finally {
      if (traceBound) {
        sessionStore.unbindTrace(sessionId, traceId);
      }
      lifecycle.closeSocket(thread.id(), sessionId);
      closeQuietly(resolved);
    }
  }

  private WakeOutcome runSession(
      WakeContext context, HeliosModelResolver.ResolvedModel resolved, String container)
      throws InterruptedException, ExecutionException, TimeoutException {
    var options = buildOptions(context, resolved, container);
    var silentOnNoop = HeliosOutcomeMapper.isSilentOnNoop(context);
    try (var session = AgentSession.open(options);
        var events = session.events()) {
      var pump = HeliosEventPump.start(context.turn(), events, wordsStreamFactory, silentOnNoop);
      ResultMessage result;
      var completedNormally = false;
      try {
        var prompt = LiveWakeExecutor.buildPrompt(context);
        var future = session.send(UserMessage.text(prompt));
        result = awaitResult(session, future);
        completedNormally = true;
      } finally {
        pump.finish(completedNormally);
      }
      if (lifecycle.hasPendingApproval(context.thread().id())) {
        var tokensIn = result.usage() == null ? 0L : result.usage().promptTokens();
        var tokensOut = result.usage() == null ? 0L : result.usage().outputTokens();
        var costMicro = result.cost() == null ? 0L : result.cost().microUsd();
        return WakeOutcome.suspendedDirectOnApproval(tokensIn, tokensOut, costMicro)
            .withSteps(pump.steps());
      }
      return HeliosOutcomeMapper.mapResult(context, result, resolved.secretRegistry())
          .withPerformedSideEffect(lifecycle.performedSideEffect(context.thread().id()))
          .withSteps(pump.steps());
    }
  }

  private SessionOptions buildOptions(
      WakeContext context, HeliosModelResolver.ResolvedModel resolved, String container) {
    var thread = context.thread();
    var sessionId = context.turn().session();
    var builder =
        SessionOptions.newBuilder()
            .withModel(resolved.model())
            .withSessionId(sessionId)
            .withStore(sessionStore)
            .withClock(clock)
            .withCostCalculator(costCalculator)
            .withSecretRegistry(resolved.secretRegistry())
            .withPermission(Permission.empty(PermissionMode.BYPASS_PERMISSIONS))
            .withSystemPrompt(
                HeliosOutcomeMapper.buildSystemPrompt(
                    STATIC_SYSTEM_PROMPT,
                    context,
                    skills == null
                        ? java.util.List.of()
                        : skills.effectiveForChannel(thread.channelId())))
            .withDynamicSystemPrompt(
                HeliosOutcomeMapper.buildDynamicPrompt(context, clock.instant()))
            .withLimits(buildLimits(context))
            .withMeter(TurnMeter.standard());

    var cloakMode = HeliosOutcomeMapper.stringField(context.payload(), "cloak_mode", null);
    HeliosCloak.forThread(catalog.cloakDefault(), cloakMode, thread.cloakOverride())
        .ifPresent(builder::withCloak);

    if (container != null) {
      var sockPath = CompanySocketMount.containerSocketPath(sessionId);
      builder.withExecutionProvider(executionFactory.create(container, sockPath));
    }
    if (spilloverDir != null && resolved.frontier()) {
      builder.withToolOutputSpillover(ToolOutputSpillover.toDirectory(spilloverDir));
    }
    return builder.build();
  }

  private SessionLimits buildLimits(WakeContext context) {
    var limits =
        SessionLimits.newBuilder().withMaxTurns(DEFAULT_MAX_TURNS).withMaxWallClock(turnTimeout);
    var budgetMicroUsd = HeliosOutcomeMapper.resolveBudgetMicroUsd(context);
    if (budgetMicroUsd > 0L) {
      limits.withMaxBudgetMicroUsd(budgetMicroUsd);
    }
    return limits.build();
  }

  private ResultMessage awaitResult(AgentSession session, CompletableFuture<ResultMessage> future)
      throws InterruptedException, ExecutionException, TimeoutException {
    var deadlineNanos = System.nanoTime() + turnTimeout.toNanos();
    while (true) {
      if (isClosing.getAsBoolean()) {
        session.interrupt();
        throw new InterruptedException("Server shutting down.");
      }
      var remainingMs = TimeUnit.NANOSECONDS.toMillis(deadlineNanos - System.nanoTime());
      if (remainingMs <= 0L) {
        session.interrupt();
        throw new TimeoutException("Helios turn exceeded wall-clock timeout.");
      }
      try {
        return future.get(Math.min(remainingMs, 250L), TimeUnit.MILLISECONDS);
      } catch (TimeoutException pollTick) {
        var unused = pollTick;
      } catch (InterruptedException interrupted) {
        session.interrupt();
        throw interrupted;
      }
    }
  }

  private static void closeQuietly(HeliosModelResolver.ResolvedModel resolved) {
    try {
      resolved.model().close();
    } catch (RuntimeException ignored) {
      var unused = ignored;
    }
  }
}
