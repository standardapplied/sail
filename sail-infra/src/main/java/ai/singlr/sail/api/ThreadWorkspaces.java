/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerRpc;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessageId;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.TurnStore;
import java.io.IOException;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.OptionalLong;
import java.util.concurrent.TimeoutException;
import java.util.regex.Pattern;
import java.util.stream.Collectors;

/**
 * Whether a shared workspace is still its owner's, deterministic turn client ids, waiting-message
 * batching and the owner's name for {@link ThreadTurns}.
 */
final class ThreadWorkspaces {

  private static final Pattern LINE_END = Pattern.compile("\\R");

  private ThreadWorkspaces() {}

  /**
   * Whether workspace {@code workspace} of {@code project} is {@code ownerId}'s, whole or still
   * being made, as a thread keeps the workspace it shares with its owner's other threads (rule 9):
   * never another person's, nor a spec's, whose runs whoever operates them attaches to; and, for a
   * thread's own computer ({@code threadId} not null), only while it is labelled for that thread.
   * Incus that does not answer is said in fixed words, its own on the server's log.
   */
  static ThreadTurns.WorkspaceHolder holder(BoxInstances instances) {
    return holder(instances, null, null);
  }

  /**
   * Runner-aware workspace holder: checks the assigned remote runner via {@code computer.inspect}
   * when {@code threadId} is bound to a remote runner, and falls back to local {@link BoxInstances}
   * otherwise.
   */
  static ThreadTurns.WorkspaceHolder holder(
      BoxInstances instances, RunnerStore runners, RunnerRegistry registry) {
    Objects.requireNonNull(instances, "instances");
    return (ownerId, project, workspace, threadId) -> {
      if (runners != null && registry != null && threadId != null) {
        var assignedId = runners.runnerOfThread(threadId);
        if (assignedId.isPresent()) {
          return holdsRemote(
              runners, registry, assignedId.get(), ownerId, project, workspace, threadId);
        }
      }
      List<BoxInstances.Instance> owned;
      try {
        owned = instances.all();
      } catch (IOException | TimeoutException unreachable) {
        ApiLog.unexpected("listing the workspaces of " + project, unreachable);
        throw new ApiException(ErrorCode.CONTAINER_ERROR, IncusComputers.UNREACHABLE, unreachable);
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
        throw new ApiException(
            ErrorCode.CONTAINER_ERROR,
            "Interrupted while listing workspaces for " + project + ".",
            interrupted);
      }
      return owned.stream()
          .anyMatch(
              instance ->
                  instance.kind() instanceof BoxInstances.Workspace held
                      && held.project().equals(project)
                      && held.workspace().equals(workspace)
                      && instance.key(BoxInstances.SPEC_KEY).isEmpty()
                      && instance.key(BoxInstances.OWNER_ID_KEY).filter(ownerId::equals).isPresent()
                      && (threadId == null
                          || instance.key(BoxInstances.THREAD_KEY).equals(Optional.of(threadId))));
    };
  }

  private static boolean holdsRemote(
      RunnerStore runners,
      RunnerRegistry registry,
      String runnerId,
      String ownerId,
      String project,
      String workspace,
      String threadId) {
    var runnerOpt = runners.findById(runnerId);
    if (runnerOpt.isEmpty()) {
      // Allow holdings/delete cleanup on revoked runners; live endpoints enforce assignedRunner.
      return true;
    }
    var runner = runnerOpt.get();
    RunnerRpc.enforceOwnerGate(runner, ownerId);
    if (!registry.isOnline(runner.id())) {
      throw new ApiException(
          ErrorCode.CONTAINER_ERROR, "Runner '" + runner.name() + "' is currently offline.");
    }
    try {
      var res =
          RunnerRpc.invoke(
              registry,
              runner.id(),
              "computer.inspect",
              Map.of("project", project, "workspace", workspace),
              Duration.ofSeconds(10));
      if (!Boolean.TRUE.equals(res.get("exists"))) {
        return false;
      }
      var recorded = res.get("thread_id") instanceof String tid ? tid : null;
      return Strings.isBlank(recorded) || recorded.equals(threadId);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw new ApiException(
          ErrorCode.CONTAINER_ERROR,
          "Interrupted while checking workspace on runner '" + runner.name() + "'.",
          interrupted);
    } catch (Exception failed) {
      ApiLog.unexpected("inspecting workspace on runner " + runner.id(), failed);
      throw new ApiException(
          ErrorCode.CONTAINER_ERROR,
          "Could not reach runner '" + runner.name() + "': " + failed.getMessage(),
          failed);
    }
  }

  /** Whether {@code ownerId} has a stored login that {@code agent} starts with. */
  static boolean hasStoredLogin(FdeStore fdes, String ownerId, String agent) {
    return fdes.logins().defaultFor(ownerId, Harnesses.of(agent)).isPresent();
  }

  /**
   * What a turn is handed: each message as {@code @handle (Name): text}, a blank line between two.
   * The handle comes first because it is the part no one else can have: a name may be another
   * person's, or hold a colon. Every line of a message after its first is indented, whatever ends a
   * line, and a name is one line, so a line at the margin is the start of a message and no text can
   * pass for another author's.
   */
  static String batch(List<TurnStore.WaitingMessage> messages) {
    return messages.stream()
        .map(
            msg ->
                "@"
                    + msg.handle()
                    + " ("
                    + LINE_END.matcher(msg.authorName()).replaceAll(" ")
                    + "): "
                    + LINE_END.matcher(msg.text()).replaceAll("\n    "))
        .collect(Collectors.joining("\n\n"));
  }

  static String clientIdOf(String turnId) {
    return Ids.named(turnId).toString();
  }

  /**
   * Parses {@code messageId} and returns its seq when it belongs to {@code threadId}, else empty.
   */
  static OptionalLong messageSeqOf(String threadId, String messageId) {
    try {
      var parsed = MessageId.parse(messageId);
      return parsed.threadId().equals(threadId)
          ? OptionalLong.of(parsed.seq())
          : OptionalLong.empty();
    } catch (IllegalArgumentException malformed) {
      return OptionalLong.empty();
    }
  }

  /** What a thread is told when its agent's process ended holding a message it never took. */
  static String neverTaken(String agent) {
    return Harnesses.displayName(agent)
        + "'s process ended before it took the last message; the next message here starts it"
        + " again.";
  }

  /** The name thread owner {@code ownerId} goes by here: their display name, else handle. */
  static String ownerName(FdeStore fdes, String ownerId) {
    return fdes.byId(ownerId)
        .map(fde -> Strings.isNotBlank(fde.displayName()) ? fde.displayName() : fde.handle())
        .orElse(ownerId);
  }
}
