/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.ThreadAgents;
import java.io.IOException;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Seam routing thread agent turns to a remote runner over {@link RunnerRegistry} when the thread's
 * computer is assigned a {@code runner_id}, and falling back to the local box chat delegate
 * otherwise. Enforces the strict owner-only gate on {@code personal_mac} runners: nobody other than
 * the runner's owner (not even an admin) may run an agent turn or open a terminal on another
 * person's Mac, {@code actingPersonId} is required for {@code open}/{@code say}/{@code answer}, and
 * {@code direct_effective} must remain {@link ThreadAgents.Direct#OWNER}.
 */
public final class HybridChatOfThread {

  public static final Duration DEFAULT_RPC_TIMEOUT = Duration.ofSeconds(30);

  /**
   * Local box chat operations invoked when a thread runs on the local host ({@code runner_id ==
   * null}).
   */
  public interface LocalDelegate {
    LocalDelegate REMOTE_ONLY =
        new LocalDelegate() {
          @Override
          public String open(
              String threadId,
              String ownerId,
              String project,
              String workspace,
              String harness,
              boolean stored) {
            throw new UnsupportedOperationException("No local chat delegate configured.");
          }

          @Override
          public void say(String session, String text, String clientId) {
            throw new UnsupportedOperationException("No local chat delegate configured.");
          }

          @Override
          public void answer(String session, String requestId, ChatWire.Reply reply) {
            throw new UnsupportedOperationException("No local chat delegate configured.");
          }

          @Override
          public boolean stop(String session) {
            throw new UnsupportedOperationException("No local chat delegate configured.");
          }

          @Override
          public void end(String session) {
            throw new UnsupportedOperationException("No local chat delegate configured.");
          }
        };

    String open(
        String threadId,
        String ownerId,
        String project,
        String workspace,
        String harness,
        boolean stored);

    void say(String session, String text, String clientId);

    void answer(String session, String requestId, ChatWire.Reply reply);

    boolean stop(String session);

    void end(String session);
  }

  /** Context required to authorize and route a turn or terminal operation for a thread. */
  public record Context(
      String threadId,
      String threadOwnerId,
      String actingPersonId,
      ThreadAgents.Direct directEffective) {

    public Context {
      Objects.requireNonNull(threadId, "threadId");
      Objects.requireNonNull(threadOwnerId, "threadOwnerId");
      Objects.requireNonNull(directEffective, "directEffective");
    }
  }

  private final LocalDelegate local;
  private final RunnerStore runners;
  private final RunnerRegistry registry;
  private final Duration rpcTimeout;

  public HybridChatOfThread(LocalDelegate local, RunnerStore runners, RunnerRegistry registry) {
    this(local, runners, registry, DEFAULT_RPC_TIMEOUT);
  }

  public HybridChatOfThread(
      LocalDelegate local, RunnerStore runners, RunnerRegistry registry, Duration rpcTimeout) {
    this.local = Objects.requireNonNull(local, "local");
    this.runners = Objects.requireNonNull(runners, "runners");
    this.registry = Objects.requireNonNull(registry, "registry");
    this.rpcTimeout = Objects.requireNonNull(rpcTimeout, "rpcTimeout");
  }

  /**
   * Strictly enforces owner-only isolation for {@code personal_mac} runners: the runner's owner
   * must equal the thread's owner; when {@code requireActor} is true ({@code open}/{@code
   * say}/{@code answer}), {@code actingPersonId} must be non-null and equal the owner (even an
   * admin is refused) and {@code directEffective} must be {@link ThreadAgents.Direct#OWNER}; for
   * system-initiated teardown ({@code stop}/{@code end}, {@code requireActor} false), null actor is
   * allowed while any non-owner actor is still refused.
   */
  public static void enforcePersonalMacGate(
      RunnerStore.Runner runner, Context context, boolean requireActor) {
    Objects.requireNonNull(runner, "runner");
    Objects.requireNonNull(context, "context");
    if (!runner.isPersonalMac()) {
      return;
    }
    if (!runner.ownerId().equals(context.threadOwnerId())) {
      throw new MessagingRefusedException(
          "Personal Mac runners are strictly private to their owner.");
    }
    if (requireActor) {
      if (context.actingPersonId() == null || !runner.ownerId().equals(context.actingPersonId())) {
        throw new MessagingRefusedException(
            "Personal Mac runners are strictly private to their owner.");
      }
      if (context.directEffective() != ThreadAgents.Direct.OWNER) {
        throw new MessagingRefusedException(
            "Personal Mac runners require owner-only agent direction.");
      }
    } else if (context.actingPersonId() != null
        && !runner.ownerId().equals(context.actingPersonId())) {
      throw new MessagingRefusedException(
          "Personal Mac runners are strictly private to their owner.");
    }
  }

  /**
   * Strictly enforces owner-only isolation for opening a terminal or files stream on a {@code
   * personal_mac} runner: nobody other than the runner's owner (not even an admin) may access it.
   */
  public static void enforceTerminalAccess(
      RunnerStore.Runner runner, String threadOwnerId, String callerPersonId) {
    Objects.requireNonNull(runner, "runner");
    if (!runner.isPersonalMac()) {
      return;
    }
    if (callerPersonId == null
        || !runner.ownerId().equals(threadOwnerId)
        || !runner.ownerId().equals(callerPersonId)) {
      throw new MessagingRefusedException(
          "Only a Personal Mac runner's owner may open a terminal or files on it.");
    }
  }

  public String open(
      Context context, String project, String workspace, String harness, boolean stored)
      throws Exception {
    return open(context, project, workspace, harness, null, null, stored, Map.of(), false);
  }

  public String open(
      Context context,
      String project,
      String workspace,
      String harness,
      String mode,
      String model,
      boolean stored,
      Map<String, String> loginEnv,
      boolean companySocket)
      throws Exception {
    var remote = remoteRunner(context, true);
    if (remote.isEmpty()) {
      return local.open(
          context.threadId(), context.threadOwnerId(), project, workspace, harness, stored);
    }
    var params = new LinkedHashMap<String, Object>();
    params.put("thread_id", context.threadId());
    params.put("owner_id", context.threadOwnerId());
    params.put("project", project);
    params.put("workspace", workspace);
    params.put("harness", harness);
    if (mode != null && !mode.isBlank()) {
      params.put("mode", mode);
    }
    if (model != null && !model.isBlank()) {
      params.put("model", model);
    }
    params.put("stored", stored);
    if (stored && loginEnv != null && !loginEnv.isEmpty()) {
      params.put("login_env", loginEnv);
    }
    if (companySocket) {
      params.put("company_socket", true);
    }
    var result = RunnerRpc.invoke(registry, remote.get().id(), "turn.open", params, rpcTimeout);
    if (!(result.get("session") instanceof String session) || session.isBlank()) {
      throw new IOException("Remote runner returned no session id for turn.open.");
    }
    return session;
  }

  public void say(Context context, String session, String text, String clientId) throws Exception {
    var remote = remoteRunner(context, true);
    if (remote.isEmpty()) {
      local.say(session, text, clientId);
      return;
    }
    RunnerRpc.invoke(
        registry,
        remote.get().id(),
        "turn.say",
        Map.of(
            "session",
            session,
            "thread_id",
            context.threadId(),
            "text",
            text,
            "client_id",
            clientId),
        rpcTimeout);
  }

  /** Verifies that the remote runner assigned to {@code context} is permitted and online. */
  public void verifyOnline(Context context) {
    var remote = remoteRunner(context, true);
    if (remote.isPresent() && !registry.isOnline(remote.get().id())) {
      throw new MessagingConflictException(
          "Runner '" + remote.get().name() + "' is currently offline.");
    }
  }

  public void answer(Context context, String session, String requestId, ChatWire.Reply reply)
      throws Exception {
    var remote = remoteRunner(context, true);
    if (remote.isEmpty()) {
      local.answer(session, requestId, reply);
      return;
    }
    RunnerRpc.invoke(
        registry,
        remote.get().id(),
        "turn.answer",
        Map.of(
            "session",
            session,
            "thread_id",
            context.threadId(),
            "request_id",
            requestId,
            "reply",
            ChatWire.replyFields(reply)),
        rpcTimeout);
  }

  public boolean stop(Context context, String session) throws Exception {
    var remote = remoteRunner(context, false);
    if (remote.isEmpty()) {
      return local.stop(session);
    }
    var result =
        RunnerRpc.invoke(
            registry,
            remote.get().id(),
            "turn.stop",
            Map.of("session", session, "thread_id", context.threadId()),
            rpcTimeout);
    return Boolean.TRUE.equals(result.get("stopping"));
  }

  public void end(Context context, String session) throws Exception {
    var remote = remoteRunner(context, false);
    if (remote.isEmpty()) {
      local.end(session);
      return;
    }
    RunnerRpc.invoke(
        registry,
        remote.get().id(),
        "turn.end",
        Map.of("session", session, "thread_id", context.threadId()),
        rpcTimeout);
  }

  private Optional<RunnerStore.Runner> remoteRunner(Context context, boolean requireActor) {
    var runner = RunnerRpc.assignedRunner(runners, context.threadId());
    runner.ifPresent(found -> enforcePersonalMacGate(found, context, requireActor));
    return runner;
  }
}
