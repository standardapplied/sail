/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Function;

/** Test double for {@link MessagingRouter.Turns} recording interrupt, holds and lock calls. */
final class RecordingTurns implements MessagingRouter.Turns {

  final AtomicInteger interrupts = new AtomicInteger();
  final AtomicInteger locks = new AtomicInteger();
  volatile boolean holds = true;
  volatile Runnable onInterrupt = () -> {};
  volatile Runnable onBeforeLock = () -> {};
  MessagingRouter.Stores stores;

  @Override
  public void posted(String threadId, String authorId, boolean now) {}

  @Override
  public void settle() {}

  @Override
  public Positioned<ThreadStore.Thread> interrupt(String personId, String threadId) {
    interrupts.incrementAndGet();
    onInterrupt.run();
    return stores.threads().thread(personId, threadId);
  }

  @Override
  public Map<String, Object> turnOf(ThreadStore.Thread thread) {
    return Map.of();
  }

  @Override
  public ThreadTurns.Steps steps(String personId, String threadId, String messageId, long after) {
    return new ThreadTurns.Steps(List.of(), null, 0L);
  }

  @Override
  public ChannelStore.Flagged<Created<ThreadMessages.Message>> answer(
      String personId, String threadId, String messageId, String clientId, ChatWire.Reply reply) {
    throw new UnsupportedOperationException();
  }

  @Override
  public boolean holds(String ownerId, String project, String workspace, String threadId) {
    return holds;
  }

  @Override
  public ComputerDoors computers() {
    return ComputerDoors.none(stores);
  }

  @Override
  public void underLock(String threadId, Runnable work) {
    locks.incrementAndGet();
    onBeforeLock.run();
    work.run();
  }

  static ShellExec shellFor(Function<List<String>, ShellExec.Result> fn) {
    return new ShellExec() {
      @Override
      public Result exec(List<String> command) {
        return fn.apply(command);
      }

      @Override
      public Result exec(List<String> command, Path workDir, Duration timeout) {
        return fn.apply(command);
      }

      @Override
      public boolean isDryRun() {
        return false;
      }
    };
  }

  static DocumentBackend emptyBackend(Optional<String> gitHead) {
    return new DocumentBackend() {
      @Override
      public List<ListeningPort> listListeningPorts(String containerName) {
        return List.of();
      }

      @Override
      public List<WorkspaceFile> listWorkspaceFiles(
          String containerName, int maxDepth, int maxFiles) {
        return List.of();
      }

      @Override
      public FileRead readCurrentFile(String containerName, String relativePath, int maxBytes) {
        return new FileRead.Missing();
      }

      @Override
      public FileRead readGitHeadFile(String containerName, String relativePath, int maxBytes) {
        return new FileRead.Missing();
      }

      @Override
      public FileRead readSnapshotFile(
          String containerName, String snapshotName, String relativePath, int maxBytes) {
        return new FileRead.Missing();
      }

      @Override
      public Optional<String> gitHead(String containerName) {
        return gitHead;
      }
    };
  }
}
