/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static ai.singlr.sail.api.ChatBench.as;
import static ai.singlr.sail.api.ChatBench.line;
import static ai.singlr.sail.api.ChatBench.over;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTimeoutPreemptively;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.AgentProcess;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.LiveStream;
import ai.singlr.sail.engine.Recorded;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * A harness that stops reading its stdin holds up nothing of its chat: a send, an answer, a stop
 * and the chat's end each return while a line waits on its pipe, no lock of the chat's or its
 * process's held, and the lines go in the order they were handed; a line its harness has not taken
 * a {@link ChatTiming#stopBound} after it was handed ends the process, its turn cut in the words of
 * that line. Each process stands in, fed what Claude Code 2.1.332 wrote.
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
class ChatStdinTest {

  private static final String INIT = line("04b-set-permission-mode-and-background-task", 148);
  private static final String ASKS = line("02b-relay-stdio", 16);
  private static final String REQUEST = "a871f652-0656-42bf-8cc8-860ad0a34b79";
  private static final String ALWAYS = line("02b-relay-stdio", 99);
  private static final String ENDS = line("02b-relay-stdio", 138);
  private static final String ALWAYS_REQUEST = "d3b09c29-b79d-4151-b490-d70fdf7adb18";
  private static final String TOO_LARGE =
      "{\"type\":\"control_request\",\"request_id\":\"big-1\",\"request\":{\"subtype\":"
          + "\"can_use_tool\",\"tool_name\":\"Bash\",\"display_name\":\"Bash\",\"input\":"
          + "{\"command\":\""
          + "a".repeat(ChatItem.CONTENT_CODE_POINTS + 1)
          + "\"},\"tool_use_id\":\"toolu_big\"}}";
  private static final Map<String, Object> ALLOW = Map.of("decision", "allow");
  private static final Duration RETURNS = Duration.ofSeconds(30);
  private static final Duration BRIEF = Duration.ofMillis(20);
  private static final String WAITS =
      "Claude Code's process ended before it took your message; it waits for your next one.";

  @TempDir Path dir;
  private ChatBench bench;
  private ChatHost host;
  private Thread.UncaughtExceptionHandler uncaught;

  @BeforeEach
  void setUp() {
    uncaught = Thread.getDefaultUncaughtExceptionHandler();
    bench = new ChatBench(dir);
    host = bench.restarted(new ProcessEnd.Grace(BRIEF, BRIEF, BRIEF, BRIEF));
  }

  @AfterEach
  void tearDown() {
    Thread.setDefaultUncaughtExceptionHandler(uncaught);
    assertTimeoutPreemptively(
        RETURNS, host::close, "a harness that stopped reading holds up no end");
    bench.close();
  }

  /** Sam's chat on this host, its process having said {@code lines} to the first message. */
  private FakeAgentProcess.Fake asked(String session, String... lines) {
    as("sam", () -> host.send(session, "hi", null, null));
    var fake = bench.processes.latest();
    fake.says(lines);
    fake.settle();
    return fake;
  }

  private String chat() {
    return as("sam", () -> host.open("acme", "try", "claude-code", "default", null, false, true))
        .session();
  }

  private Map<String, Object> answer(String session, String request, Map<String, Object> body) {
    return assertTimeoutPreemptively(
        RETURNS, () -> as("sam", () -> host.answers().answer(session, request, body)).toMap());
  }

  @Test
  void aHarnessThatStopsReadingHoldsUpNoRouteAndIsEndedOnceItsLineWaitedItsBound() {
    var session = chat();
    var fake = asked(session, INIT, ASKS);
    fake.stopsReading();
    fake.onSignal(signal -> fake.exits(143));

    var answered = answer(session, REQUEST, ALLOW);
    var stopping =
        assertTimeoutPreemptively(
            RETURNS, () -> as("sam", () -> host.answers().interrupt(session)).toMap());
    var next =
        assertTimeoutPreemptively(
            RETURNS, () -> as("sam", () -> host.send(session, "next", null, null)));
    fake.awaitBlockedWrite();
    bench.clock.advance(Duration.ofMinutes(5));
    assertTimeoutPreemptively(RETURNS, host::sweep);
    over(fake);

    assertEquals(Map.of("seq", 4L), answered);
    assertEquals(Map.of("stopping", true), stopping);
    assertEquals(new ChatHost.Sent(5, true), next);
    assertEquals(List.of(LiveStream.userMessage("hi")), fake.written);
    assertEquals(
        List.of("message", "session", "permission", "answered", "message", "told", "interrupted"),
        bench.kinds(session).subList(0, 7));
    assertEquals(
        "Claude Code did not get your answer: its process stopped taking what Sail wrote to it,"
            + " so Sail ended it; your next message starts it again.",
        bench.items(session).get(5).get("words"));
    assertEquals(2, bench.processes.starts.size(), "the waiting message starts the next");
    assertEquals(List.of(LiveStream.userMessage("next")), bench.processes.latest().written);
  }

  @Test
  void aHarnessThatStopsReadingIsEndedWhenItsPersonEndsTheChat() {
    var session = chat();
    var fake = asked(session, INIT, ASKS);
    fake.stopsReading();
    fake.onSignal(signal -> fake.exits(143));
    answer(session, REQUEST, ALLOW);
    fake.awaitBlockedWrite();

    assertTimeoutPreemptively(
        RETURNS,
        () ->
            as(
                "sam",
                () -> {
                  host.end(session);
                  return null;
                }));
    over(fake);

    assertTrue(as("sam", () -> host.read(session, 0)).ended());
    assertEquals(List.of(LiveStream.userMessage("hi")), fake.written);
    assertEquals(1, bench.processes.starts.size());
  }

  @Test
  void linesAreWrittenInTheOrderTheyWereHanded() throws Exception {
    var session = chat();
    var fake = asked(session, INIT, ASKS, ALWAYS);
    var release = new CountDownLatch(1);
    var written = new CountDownLatch(3);
    var first = new AtomicBoolean(true);
    fake.onWrite(
        line -> {
          if (first.getAndSet(false)) {
            awaitQuietly(release);
          }
          written.countDown();
        });

    answer(session, REQUEST, ALLOW);
    answer(session, ALWAYS_REQUEST, Map.of("decision", "allow_always"));
    assertTimeoutPreemptively(
        RETURNS, () -> as("sam", () -> host.answers().interrupt(session)).toMap());
    release.countDown();

    assertTrue(written.await(20, TimeUnit.SECONDS), "every line handed was written");
    assertEquals(
        List.of(
            LiveStream.userMessage("hi"),
            taken("02b-relay-stdio", 17),
            taken("02b-relay-stdio", 100),
            "interrupt"),
        fake.written.stream()
            .map(said -> said.contains("\"subtype\": \"interrupt\"") ? "interrupt" : said)
            .toList());
  }

  /**
   * A turn the harness ends before its message is marked handed (its answer read while the line
   * that handed it is still being written) hands that message no second time, and is not said open
   * again once its message is marked handed.
   */
  @Test
  void aTurnThatEndsBeforeItsMessageIsMarkedHandedIsNotHandedItAgain() throws Exception {
    var answered = new CountDownLatch(1);
    var first = new AtomicBoolean(true);
    bench.processes.onStart(
        fake -> {
          fake.onClose(fake::exitsIfRunning);
          fake.onWrite(
              line -> {
                if (first.getAndSet(false)) {
                  fake.says(INIT, ENDS);
                  fake.settle();
                  answered.countDown();
                }
              });
        });
    var session = chat();

    as("sam", () -> host.send(session, "hi", null, null));
    assertTrue(answered.await(20, TimeUnit.SECONDS), "the turn was never answered");
    var fake = bench.processes.latest();
    assertTimeoutPreemptively(
        RETURNS,
        () ->
            as(
                "sam",
                () -> {
                  host.end(session);
                  return null;
                }));
    over(fake);

    assertEquals(List.of(LiveStream.userMessage("hi")), fake.written);
    assertFalse(bench.store.find(session).orElseThrow().turnOpen(), "its turn is over");
    assertEquals(List.of("message", "session", "turn_ended"), bench.kinds(session));
  }

  /**
   * A message whose taking Sail cannot record ends its process at once: an answer handed after it
   * is never written, its turn is cut in words that say what happened, and the message, never
   * marked handed, goes to the next process, its turn opened there by its {@code delivered}.
   */
  @Test
  void aMessageWhoseTakingCannotBeRecordedEndsItsProcessAndItsTurnIsCutSayingSo() throws Exception {
    bench.db.execute(
        "CREATE TRIGGER no_handed BEFORE UPDATE OF handed ON chat_sessions"
            + " BEGIN SELECT RAISE(ABORT, 'database is locked'); END");
    var asked = new CountDownLatch(1);
    var answered = new CountDownLatch(1);
    var handedAgain = new CountDownLatch(1);
    bench.processes.onStart(
        fake -> {
          fake.onClose(fake::exitsIfRunning);
          if (bench.processes.processes.size() > 1) {
            bench.db.execute("DROP TRIGGER no_handed");
            fake.onWrite(line -> handedAgain.countDown());
            return;
          }
          var first = new AtomicBoolean(true);
          fake.onWrite(
              line -> {
                if (first.getAndSet(false)) {
                  fake.says(INIT, ASKS);
                  fake.settle();
                  asked.countDown();
                  awaitQuietly(answered);
                }
              });
        });
    var session = chat();

    as("sam", () -> host.send(session, "hi", null, null));
    assertTrue(asked.await(20, TimeUnit.SECONDS), "the harness never asked");
    var allowed = answer(session, REQUEST, ALLOW);
    answered.countDown();
    var fake = bench.processes.processes.getFirst();
    over(fake);
    assertTrue(handedAgain.await(20, TimeUnit.SECONDS), "the message never went to the next");

    assertEquals(Map.of("seq", 4L), allowed);
    assertEquals(List.of(LiveStream.userMessage("hi")), fake.written, "the answer never written");
    assertEquals(
        List.of("message", "session", "permission", "answered", "told", "interrupted", "delivered"),
        bench.kinds(session));
    assertEquals(1L, ((Number) bench.items(session).get(6).get("message")).longValue());
    assertEquals(
        "Claude Code was restarted; your message was sent again.",
        bench.items(session).get(4).get("words"));
    assertEquals(List.of(LiveStream.userMessage("hi")), bench.processes.latest().written);
  }

  /**
   * A waiting message whose hand-over cannot be recorded is marked handed nowhere, and never
   * written: the process that could not record it is ended, and Sail hands it to the next, its turn
   * opened there.
   */
  @Test
  void aWaitingMessageWhoseHandOverCannotBeRecordedWholeIsHandedAgain() throws Exception {
    var session = chat();
    var fake = asked(session, INIT);
    as("sam", () -> host.send(session, "next", null, null));
    bench.db.execute(
        "CREATE TRIGGER no_delivered BEFORE INSERT ON chat_items WHEN NEW.kind = 'delivered'"
            + " BEGIN SELECT RAISE(ABORT, 'database is locked'); END");
    var handedAgain = new CountDownLatch(1);
    bench.processes.onStart(
        next -> {
          next.onClose(next::exitsIfRunning);
          bench.db.execute("DROP TRIGGER no_delivered");
          next.onWrite(line -> handedAgain.countDown());
        });

    fake.says(ENDS);
    assertTrue(handedAgain.await(20, TimeUnit.SECONDS), "the message never went to the next");

    assertEquals(List.of(LiveStream.userMessage("hi")), fake.written);
    assertEquals(List.of(LiveStream.userMessage("next")), bench.processes.latest().written);
    assertEquals(2, bench.processes.starts.size());
    assertEquals(
        List.of("message", "session", "message", "turn_ended", "delivered"), bench.kinds(session));
  }

  /**
   * A waiting message whose hand-over a process started for it cannot record either ends that
   * process too, its reader alive: Sail says the message waits, and the next send's process hands
   * it, once.
   */
  @Test
  void aWaitingMessageANewProcessCannotRecordHandingOverWaitsSaidSoAndGoesOnceWithTheNextSend() {
    var session = chat();
    var died = readersDying(session);
    var fake = asked(session, INIT);
    as("sam", () -> host.send(session, "next", null, null));
    handOversFailUntilStart(3);

    fake.says(ENDS);
    over(fake);
    over(bench.processes.latest());
    as("sam", () -> host.send(session, "third", null, null));
    var third = bench.processes.latest();
    third.says(ENDS);
    third.settle();

    assertEquals(List.of(), bench.processes.processes.get(1).written);
    assertEquals(
        List.of(LiveStream.userMessage("next"), LiveStream.userMessage("third")), third.written);
    assertEquals(3, bench.processes.starts.size());
    assertEquals(
        List.of(
            "message",
            "session",
            "message",
            "turn_ended",
            "told",
            "message",
            "delivered",
            "turn_ended",
            "delivered"),
        bench.kinds(session));
    assertEquals(WAITS, bench.items(session).get(4).get("words"));
    assertEquals(List.of(), died);
  }

  /**
   * A send to a process started for it that cannot record handing over the message waiting before
   * it is answered as queued, never refused: that process is ended, its reader alive, Sail says the
   * message waits, a retry under the same client id is answered as the first and starts nothing,
   * and the next send's process hands each message once.
   */
  @Test
  void aSendWhoseProcessCannotRecordHandingOverTheWaitingMessageIsAnsweredAndARetryAsTheFirst() {
    var session = chat();
    var died = readersDying(session);
    var fake = asked(session, INIT);
    as("sam", () -> host.send(session, "next", null, null));
    handOversFailUntilStart(4);
    fake.says(ENDS);
    over(fake);
    over(bench.processes.latest());
    var clientId = "0f8fad5b-d9cb-469f-a165-70867728950e";

    var sent = as("sam", () -> host.send(session, "third", clientId, null));
    over(bench.processes.latest());
    var again = as("sam", () -> host.send(session, "third", clientId, null));
    var startsBeforeTheNext = bench.processes.starts.size();
    as("sam", () -> host.send(session, "fourth", null, null));
    var fourth = bench.processes.latest();
    fourth.says(ENDS);
    fourth.settle();
    fourth.says(ENDS);
    fourth.settle();

    assertEquals(new ChatHost.Sent(6, true), sent);
    assertEquals(sent, again);
    assertEquals(3, startsBeforeTheNext, "a retry starts nothing");
    assertEquals(List.of(), bench.processes.processes.get(2).written);
    assertEquals(
        List.of(
            LiveStream.userMessage("next"),
            LiveStream.userMessage("third"),
            LiveStream.userMessage("fourth")),
        fourth.written);
    assertEquals(
        List.of(
            "message",
            "session",
            "message",
            "turn_ended",
            "told",
            "message",
            "told",
            "message",
            "delivered",
            "turn_ended",
            "delivered",
            "turn_ended",
            "delivered"),
        bench.kinds(session));
    assertEquals(WAITS, bench.items(session).get(6).get("words"));
    assertEquals(List.of(), died);
  }

  /**
   * From now on Sail cannot record a {@code delivered}, until the {@code start}th process starts;
   * each process exits once its stdin is closed.
   */
  private void handOversFailUntilStart(int start) {
    bench.db.execute(
        "CREATE TRIGGER no_delivered BEFORE INSERT ON chat_items WHEN NEW.kind = 'delivered'"
            + " BEGIN SELECT RAISE(ABORT, 'database is locked'); END");
    bench.processes.onStart(
        next -> {
          next.onClose(next::exitsIfRunning);
          if (bench.processes.processes.size() == start) {
            bench.db.execute("DROP TRIGGER no_delivered");
          }
        });
  }

  /**
   * The names of chat {@code session}'s threads that die of what they did not catch, from now on
   * until the test's end.
   */
  private static List<String> readersDying(String session) {
    var died = new CopyOnWriteArrayList<String>();
    Thread.setDefaultUncaughtExceptionHandler(
        (thread, failure) -> {
          if (thread.getName().endsWith(session)) {
            died.add(thread.getName() + ": " + failure);
          }
        });
    return died;
  }

  /** However many of its lines are refused, a process is ended once. */
  @Test
  void linesRefusedOneAfterAnotherEndTheProcessOnce() {
    host.close();
    host = bench.restarted();
    var session = chat();
    var fake = asked(session, INIT);
    fake.onClose(() -> {});
    fake.onSignal(
        signal -> {
          if (signal == AgentProcess.Signal.TERM) {
            fake.exits(143);
          }
        });
    fake.onWrite(
        line -> {
          throw new IllegalStateException("Broken pipe");
        });

    fake.says(TOO_LARGE, TOO_LARGE, TOO_LARGE);
    over(fake);

    assertEquals(List.of(AgentProcess.Signal.INT, AgentProcess.Signal.TERM), fake.signals);
  }

  /**
   * The reader takes no line while a line its own line handed is being written, so a harness that
   * stops reading cannot make it queue a reply a line faster than the writer's patience.
   */
  @Test
  void theReaderTakesTheNextLineOnlyOnceTheLineItsLineHandedIsWritten() {
    host.close();
    host = bench.restarted(new ProcessEnd.Grace(BRIEF, BRIEF, RETURNS, BRIEF));
    var session = chat();
    as("sam", () -> host.send(session, "hi", null, null));
    var fake = bench.processes.latest();
    var events = new CopyOnWriteArrayList<String>();
    var next = new CountDownLatch(1);
    fake.onRead(
        line -> {
          events.add(line.equals(ASKS) ? "read asks" : "read too large");
          if (line.equals(ASKS)) {
            next.countDown();
          }
        });
    fake.onWrite(
        line -> {
          awaitAtMostASecond(next);
          events.add("write");
        });

    fake.says(TOO_LARGE, ASKS);
    fake.settle();

    assertEquals(List.of("read too large", "write", "read asks"), events);
  }

  /** Line {@code number} of {@code recording}, which Claude Code took, as Sail writes it. */
  private static String taken(String recording, int number) {
    return YamlUtil.dumpJson(Recorded.parsed(recording, number));
  }

  /** Waits for {@code latch} at most a second: what the test holds a write for, at most. */
  private static void awaitAtMostASecond(CountDownLatch latch) {
    try {
      latch.await(1, TimeUnit.SECONDS);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw new AssertionError("interrupted while a write was held", interrupted);
    }
  }

  private static void awaitQuietly(CountDownLatch latch) {
    try {
      if (!latch.await(20, TimeUnit.SECONDS)) {
        throw new AssertionError("the test never let the first line go");
      }
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw new AssertionError("interrupted while the first line was held", interrupted);
    }
  }
}
