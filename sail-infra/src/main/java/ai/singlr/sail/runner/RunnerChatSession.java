/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.harness.BoundedLineReader;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.HarnessChat;
import java.io.IOException;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Consumer;

/**
 * Single worker-side chat session holding pending harness requests and lock-free I/O dispatch:
 * {@code synchronized (this)} guards only in-memory state transitions and never spans blocking pipe
 * writes or outbound WebSocket {@code turn.event} sends.
 */
final class RunnerChatSession {

  static final int MAX_LINE_CHARS = 1024 * 1024;
  private static final long REAP_JOIN_MILLIS = 2000L;

  @FunctionalInterface
  interface ProcessStarter {
    LocalRunnerChatExecutor.RunningProcess start(
        String project, String workspace, Harness harness, HarnessChat.Launch launch)
        throws IOException;
  }

  private record StartedProcess(
      LocalRunnerChatExecutor.RunningProcess process, List<String> opening) {}

  private record LineOutcome(
      LocalRunnerChatExecutor.RunningProcess process,
      List<String> replies,
      List<Map<String, Object>> events,
      boolean stop) {}

  final String id;
  final String threadId;
  private final String project;
  private final String workspace;
  private final Harness harness;
  private final HarnessChat chat;
  private final String mode;
  private final String model;
  private final boolean stored;
  private final ProcessStarter starter;
  private final Consumer<Map<String, Object>> eventSink;
  private final RunnerChatLog log;
  private final Object writeLock = new Object();
  private final Map<String, HarnessChat.Asked> pendingRequests = new ConcurrentHashMap<>();
  private LocalRunnerChatExecutor.RunningProcess process;
  private HarnessChat.Wire wire;
  private Thread readerThread;
  private boolean turnOpen;
  private boolean closed;

  RunnerChatSession(
      String id,
      String threadId,
      String project,
      String workspace,
      Harness harness,
      HarnessChat chat,
      String mode,
      String model,
      boolean stored,
      ProcessStarter starter,
      Consumer<Map<String, Object>> eventSink) {
    this.id = id;
    this.threadId = threadId;
    this.project = project;
    this.workspace = workspace;
    this.harness = harness;
    this.chat = chat;
    this.mode = mode;
    this.model = model;
    this.stored = stored;
    this.starter = starter;
    this.eventSink = eventSink;
    this.log = new RunnerChatLog(id, threadId);
  }

  long sendMessage(String text, String clientId) throws IOException {
    LocalRunnerChatExecutor.RunningProcess activeProcess;
    List<String> toWrite;
    RunnerChatLog.Appended logged;
    synchronized (this) {
      requireOpen();
      log.recordClientId(clientId);
      logged = log.append(new ChatWire.Message(text, false, clientId, null));
      var started = ensureProcessLocked();
      activeProcess = started.process();
      toWrite = new ArrayList<>(started.opening());
      turnOpen = true;
      toWrite.addAll(wire.message(text, List.of()));
    }
    emit(logged.event());
    writeLines(activeProcess, toWrite);
    return logged.seq();
  }

  void answerRequest(String requestId, ChatWire.Reply reply) throws IOException {
    LocalRunnerChatExecutor.RunningProcess activeProcess;
    String responseLine;
    Map<String, Object> event;
    synchronized (this) {
      requireOpen();
      var asked = pendingRequests.get(requestId);
      if (asked == null) {
        throw new IllegalArgumentException("Unknown or expired request: " + requestId);
      }
      responseLine = asked.answer(reply);
      pendingRequests.remove(requestId, asked);
      activeProcess = process;
      event =
          log.append(
                  new ChatWire.Answered(
                      requestId, reply.decision(), reply.message(), reply.answers(), null))
              .event();
    }
    emit(event);
    writeLines(activeProcess, List.of(responseLine));
  }

  boolean stopTurn() {
    LocalRunnerChatExecutor.RunningProcess activeProcess;
    Thread reader;
    synchronized (this) {
      if (!turnOpen) {
        return false;
      }
      activeProcess = process;
      reader = readerThread;
      clearProcessLocked();
    }
    reap(activeProcess, reader);
    return true;
  }

  void shutdown() {
    LocalRunnerChatExecutor.RunningProcess activeProcess;
    Thread reader;
    synchronized (this) {
      closed = true;
      activeProcess = process;
      reader = readerThread;
      clearProcessLocked();
    }
    reap(activeProcess, reader);
  }

  synchronized Map<String, Object> readItems(long from, long to, long after, int limit) {
    return log.read(from, to, after, limit);
  }

  synchronized boolean wasSent(String clientId) {
    return log.wasSent(clientId);
  }

  synchronized boolean isIdle() {
    return !turnOpen && (process == null || !process.isAlive());
  }

  private void clearProcessLocked() {
    process = null;
    wire = null;
    readerThread = null;
    turnOpen = false;
    pendingRequests.clear();
  }

  private StartedProcess ensureProcessLocked() throws IOException {
    if (process != null && process.isAlive()) {
      return new StartedProcess(process, List.of());
    }
    var launch = new HarnessChat.Launch(mode, model, null, null, stored);
    var launched = starter.start(project, workspace, harness, launch);
    var createdWire = chat.wire(launch);
    this.process = launched;
    this.wire = createdWire;
    this.readerThread =
        Thread.ofVirtual()
            .name("sail-runner-chat-" + id)
            .start(() -> readLoop(launched, createdWire));
    return new StartedProcess(launched, List.copyOf(createdWire.opening()));
  }

  private void readLoop(
      LocalRunnerChatExecutor.RunningProcess activeProcess, HarnessChat.Wire activeWire) {
    try (var bounded = new BoundedLineReader(activeProcess.stdout(), MAX_LINE_CHARS)) {
      String line;
      while ((line = readNextLine(bounded)) != null) {
        var outcome = handleWireLine(activeProcess, activeWire, line);
        outcome.events().forEach(this::emit);
        writeLines(outcome.process(), outcome.replies());
        if (outcome.stop()) {
          stopTurn();
          break;
        }
      }
    } catch (IOException ignored) {
      var unused = ignored;
    } finally {
      synchronized (this) {
        if (this.process == activeProcess) {
          clearProcessLocked();
        }
      }
      activeProcess.close();
    }
  }

  private static String readNextLine(BoundedLineReader reader) throws IOException {
    try {
      return reader.readLine();
    } catch (BoundedLineReader.LineTooLongException tooLong) {
      return null;
    }
  }

  private synchronized LineOutcome handleWireLine(
      LocalRunnerChatExecutor.RunningProcess activeProcess,
      HarnessChat.Wire activeWire,
      String line) {
    if (this.process != activeProcess || closed) {
      return new LineOutcome(activeProcess, List.of(), List.of(), false);
    }
    var heard = activeWire.read(line);
    if (heard.began()) {
      turnOpen = true;
    }
    var events = new ArrayList<Map<String, Object>>();
    for (var item : heard.items()) {
      recordItemLocked(item, heard);
      if (item instanceof Record record) {
        events.add(log.append(record).event());
      }
    }
    return new LineOutcome(activeProcess, List.copyOf(heard.replies()), events, heard.stop());
  }

  private void recordItemLocked(ChatItem item, HarnessChat.Heard heard) {
    if (item instanceof ChatItem.Request request) {
      pendingRequests.put(request.id(), heard.asked());
    } else if (item instanceof ChatItem.Withdrawn withdrawn) {
      pendingRequests.remove(withdrawn.id());
    } else if (item instanceof ChatItem.TurnEnded) {
      turnOpen = false;
      pendingRequests.clear();
    }
  }

  private void requireOpen() {
    if (closed) {
      throw new IllegalStateException("Chat session is closed: " + id);
    }
  }

  private void emit(Map<String, Object> event) {
    try {
      eventSink.accept(event);
    } catch (RuntimeException ignored) {
      var unused = ignored;
    }
  }

  private void writeLines(LocalRunnerChatExecutor.RunningProcess activeProcess, List<String> lines)
      throws IOException {
    if (activeProcess == null || lines.isEmpty()) {
      return;
    }
    synchronized (writeLock) {
      var writer = activeProcess.stdin();
      for (var line : lines) {
        writer.write(line);
        writer.newLine();
      }
      writer.flush();
    }
  }

  private static void reap(LocalRunnerChatExecutor.RunningProcess activeProcess, Thread reader) {
    if (activeProcess != null) {
      activeProcess.close();
    }
    if (reader != null && reader != Thread.currentThread()) {
      try {
        reader.join(REAP_JOIN_MILLIS);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
      }
    }
  }
}
