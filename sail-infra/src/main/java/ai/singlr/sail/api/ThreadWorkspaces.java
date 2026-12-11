/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessageId;
import ai.singlr.sail.store.TurnStore;
import java.io.IOException;
import java.util.Comparator;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.OptionalLong;
import java.util.concurrent.TimeoutException;
import java.util.regex.Pattern;
import java.util.stream.Collectors;

/**
 * Owner workspace lookup, deterministic turn client ids, waiting-message batching and no-workspace
 * notice formatting for {@link ThreadTurns}.
 */
final class ThreadWorkspaces {

  private static final Pattern LINE_END = Pattern.compile("\\R");

  private ThreadWorkspaces() {}

  /**
   * Finds {@code ownerId}'s workspace {@code bound} in {@code project} while they have it, whole or
   * still being made, so a thread keeps the computer its first turn ran in, else their most
   * recently started whole one (ties by instance name), never returning another person's workspace
   * nor a spec's, whose runs whoever operates them attaches to, so it is never a thread's computer.
   */
  static ThreadTurns.WorkspaceFinder finder(BoxInstances instances) {
    Objects.requireNonNull(instances, "instances");
    return (ownerId, project, bound) -> {
      List<BoxInstances.Instance> owned;
      try {
        owned = instances.all();
      } catch (IOException | TimeoutException unreachable) {
        throw new ApiException(
            ErrorCode.CONTAINER_ERROR,
            "Could not list workspaces for " + project + ": " + unreachable.getMessage(),
            unreachable);
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
        throw new ApiException(
            ErrorCode.CONTAINER_ERROR,
            "Interrupted while listing workspaces for " + project + ".",
            interrupted);
      }
      var theirs =
          owned.stream()
              .filter(
                  instance ->
                      instance.kind() instanceof BoxInstances.Workspace ws
                          && ws.project().equals(project)
                          && instance.key(BoxInstances.SPEC_KEY).isEmpty()
                          && instance
                              .key(BoxInstances.OWNER_ID_KEY)
                              .filter(ownerId::equals)
                              .isPresent())
              .toList();
      if (theirs.stream().anyMatch(instance -> workspaceOf(instance).workspace().equals(bound))) {
        return Optional.of(bound);
      }
      return theirs.stream()
          .filter(instance -> workspaceOf(instance).ready())
          .min(
              Comparator.comparing(BoxInstances.Instance::lastStarted)
                  .reversed()
                  .thenComparing(BoxInstances.Instance::name))
          .map(instance -> workspaceOf(instance).workspace());
    };
  }

  private static BoxInstances.Workspace workspaceOf(BoxInstances.Instance instance) {
    return (BoxInstances.Workspace) instance.kind();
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

  static String noWorkspaceSentence(FdeStore fdes, String ownerId, String project, String agent) {
    var ownerName =
        fdes.byId(ownerId)
            .map(fde -> Strings.isNotBlank(fde.displayName()) ? fde.displayName() : fde.handle())
            .orElse(ownerId);
    return ownerName
        + " has no workspace in "
        + project
        + ", so "
        + Harnesses.displayName(agent)
        + " cannot work in this thread. "
        + ownerName
        + " creates one there, and the next message here starts it.";
  }
}
