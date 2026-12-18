/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.helios;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.traces.ColdTraceStore;
import com.standardapplied.helios.core.model.CloseableIterator;
import com.standardapplied.helios.core.model.FinishReason;
import com.standardapplied.helios.core.model.Message;
import com.standardapplied.helios.core.model.Model;
import com.standardapplied.helios.core.model.ModelChunk;
import com.standardapplied.helios.core.model.Response;
import com.standardapplied.helios.core.tool.Tool;
import com.standardapplied.helios.session.AgentSession;
import com.standardapplied.helios.session.ResultMessage;
import com.standardapplied.helios.session.SessionOptions;
import com.standardapplied.helios.session.UserMessage;
import com.standardapplied.helios.session.store.SessionConflictException;
import com.standardapplied.helios.session.store.SessionEntry;
import com.standardapplied.helios.session.store.SessionStoreException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.util.List;
import java.util.concurrent.CopyOnWriteArrayList;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

final class ColdTraceSessionStoreTest {

  private static final Instant NOW = Instant.parse("2026-12-18T00:00:00Z");

  @TempDir Path tempDir;

  @Test
  void persistsAndResumesAgentSessionAcrossFreshOpensAndMirrorsToColdTraces() throws Exception {
    try (var traces = new ColdTraceStore(tempDir.resolve("traces"), () -> NOW)) {
      var sessionStore = ColdTraceSessionStore.of(traces);
      var trace =
          traces.openRun(
              new ColdTraceStore.OpenRun(
                  "trace-helios-1",
                  "turn-1",
                  "acme",
                  "th_1",
                  "chief-of-staff",
                  "helios",
                  "anthropic:claude-opus-4-6",
                  false,
                  true,
                  false));
      var sessionId = "sess-resume-1";
      var seenHistories = new CopyOnWriteArrayList<List<String>>();

      sessionStore.bindTrace(sessionId, trace.traceId());
      try (var first =
          AgentSession.open(
              SessionOptions.newBuilder()
                  .withModel(recordingModel(seenHistories, "First reply"))
                  .withSessionId(sessionId)
                  .withStore(sessionStore)
                  .withClock(() -> NOW)
                  .build())) {
        var r1 = first.runBlocking(UserMessage.text("Remember code word: ORION."));
        assertTrue(r1 instanceof ResultMessage.Success);
      } finally {
        sessionStore.unbindTrace(sessionId, trace.traceId());
      }

      var mirrored = traces.readEvents(trace.traceId());
      assertFalse(mirrored.isEmpty(), "Appended Helios session entries should mirror to trace");
      assertTrue(
          mirrored.stream().anyMatch(line -> line.contains("ORION")),
          "Mirrored cold trace should preserve trajectory content");

      try (var resumed =
          AgentSession.open(
              SessionOptions.newBuilder()
                  .withModel(recordingModel(seenHistories, "Second reply"))
                  .withSessionId(sessionId)
                  .withStore(sessionStore)
                  .withClock(() -> NOW)
                  .build())) {
        var r2 = resumed.runBlocking(UserMessage.text("What was the code word?"));
        assertTrue(r2 instanceof ResultMessage.Success);
      }

      assertEquals(2, seenHistories.size());
      assertTrue(
          seenHistories.get(1).stream().anyMatch(msg -> msg.contains("ORION")),
          "Resumed session must reload full prior history from compressed GZIP JSONL");
      assertTrue(
          seenHistories.get(1).stream().anyMatch(msg -> msg.contains("First reply")),
          "Resumed session must include prior assistant reply");
      var loaded = sessionStore.load(sessionId);
      assertTrue(loaded.lastSeq() >= 4L);
      assertTrue(loaded.lastRunEnded().isPresent());
    }
  }

  @Test
  void enforcesOptimisticConcurrencyAndRejectsUnsafeIdsAndSymlinks() throws Exception {
    var store = ColdTraceSessionStore.underTracesDir(tempDir.resolve("traces"));
    var empty = store.load("fresh-session");
    assertEquals(0L, empty.lastSeq());
    assertTrue(empty.history().isEmpty());

    var entry = new SessionEntry.MessageAdded("run-1", NOW, Message.user("hello"));
    store.append("fresh-session", 0L, List.of(entry));
    assertEquals(1L, store.load("fresh-session").lastSeq());

    assertThrows(
        SessionConflictException.class,
        () -> store.append("fresh-session", 0L, List.of(entry)),
        "Stale expectedLastSeq must raise SessionConflictException");

    store.append("fresh-session", 1L, List.of());
    assertEquals(1L, store.load("fresh-session").lastSeq());

    assertThrows(IllegalArgumentException.class, () -> store.load("../escape"));
    assertThrows(
        IllegalArgumentException.class, () -> store.append("fresh-session", -1L, List.of()));

    var target = tempDir.resolve("outside.jsonl.gz");
    Files.writeString(target, "x");
    Files.createSymbolicLink(store.sessionsDir().resolve("linked.jsonl.gz"), target);
    assertThrows(SessionStoreException.class, () -> store.load("linked"));
  }

  private static Model recordingModel(List<List<String>> seenHistories, String reply) {
    return new Model() {
      @Override
      public CloseableIterator<ModelChunk> chatStream(List<Message> messages, List<Tool> tools) {
        seenHistories.add(messages.stream().map(Message::content).toList());
        var chunks =
            List.<ModelChunk>of(
                new ModelChunk.TextDelta(reply),
                ModelChunk.MessageStop.of(
                    Response.newBuilder()
                        .withContent(reply)
                        .withFinishReason(FinishReason.STOP)
                        .withUsage(Response.Usage.of(15, 7))
                        .build()));
        var it = chunks.iterator();
        return new CloseableIterator<>() {
          @Override
          public boolean hasNext() {
            return it.hasNext();
          }

          @Override
          public ModelChunk next() {
            return it.next();
          }

          @Override
          public void close() {}
        };
      }

      @Override
      public String id() {
        return "test-model";
      }

      @Override
      public String provider() {
        return "test";
      }
    };
  }
}
