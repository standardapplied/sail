/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.helios;

import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.TurnStore;
import com.standardapplied.helios.session.EventStream;
import com.standardapplied.helios.session.QueryEvent;
import java.time.Duration;
import java.util.Locale;
import java.util.concurrent.atomic.AtomicLong;

/**
 * Drains one Helios {@link EventStream} on a virtual thread, streaming {@link
 * QueryEvent.AssistantText} deltas to an optional {@link HeliosWakeExecutor.WordsSink} (with a
 * whitespace-safe prefix guard for {@code silent_on_noop} routines) and counting {@link
 * QueryEvent.ToolUse} calls as turn steps.
 */
final class HeliosEventPump {

  private static final Duration EVENT_JOIN_TIMEOUT = Duration.ofSeconds(2);
  private static final Duration EVENT_ABORT_JOIN_TIMEOUT = Duration.ofMillis(250);

  private final EventStream events;
  private final HeliosWakeExecutor.WordsSink wordsSink;
  private final AtomicLong toolSteps = new AtomicLong();
  private final Thread pump;

  private HeliosEventPump(
      String turnId,
      EventStream events,
      HeliosWakeExecutor.WordsSink wordsSink,
      boolean silentOnNoop) {
    this.events = events;
    this.wordsSink = wordsSink;
    this.pump =
        Thread.ofVirtual()
            .name("sail-helios-events-" + turnId)
            .start(() -> drainEvents(events, wordsSink, silentOnNoop, toolSteps));
  }

  static HeliosEventPump start(
      TurnStore.Claimed turn,
      EventStream events,
      HeliosWakeExecutor.WordsStreamFactory factory,
      boolean silentOnNoop) {
    var sink = factory == null ? null : factory.open(turn.threadId(), turn.agent(), turn.turnId());
    return new HeliosEventPump(turn.turnId(), events, sink, silentOnNoop);
  }

  long steps() {
    return toolSteps.get();
  }

  /**
   * Stops the event pump and flushes streamed words before returning. When {@code
   * completedNormally} is true, joins the pump before closing {@code events} so buffered trailing
   * {@code ToolUse}, {@code AssistantText}, and {@code RunEnded} events are never cleared before
   * being drained.
   */
  void finish(boolean completedNormally) {
    if (completedNormally) {
      joinQuietly(pump, EVENT_JOIN_TIMEOUT);
    }
    try {
      events.close();
    } catch (RuntimeException failed) {
      System.err.println("  [helios-events] failed to close event stream: " + failed.getMessage());
    }
    if (pump.isAlive()) {
      joinQuietly(pump, completedNormally ? EVENT_ABORT_JOIN_TIMEOUT : EVENT_JOIN_TIMEOUT);
    }
    if (wordsSink != null) {
      try {
        wordsSink.flush();
      } catch (RuntimeException failed) {
        System.err.println("  [helios-events] failed to flush words: " + failed.getMessage());
      }
    }
  }

  private static void drainEvents(
      EventStream events,
      HeliosWakeExecutor.WordsSink wordsSink,
      boolean silentOnNoop,
      AtomicLong toolSteps) {
    var guard = silentOnNoop ? new StringBuilder() : null;
    var released = !silentOnNoop;
    try {
      for (var event : events) {
        if (event instanceof QueryEvent.ToolUse toolUse) {
          toolSteps.incrementAndGet();
          var callName = toolUse.call() == null ? null : toolUse.call().name();
          if (wordsSink != null && callName != null && !callName.isBlank()) {
            wordsSink.doing(callName);
          }
        } else if (event instanceof QueryEvent.AssistantText text && wordsSink != null) {
          var delta = text.text();
          if (delta == null || delta.isEmpty()) {
            continue;
          }
          if (released) {
            wordsSink.say(delta);
          } else {
            guard.append(delta);
            if (!couldBeSilentToken(guard)) {
              released = true;
              wordsSink.say(guard.toString());
              guard.setLength(0);
            }
          }
        } else if (event instanceof QueryEvent.RunEnded) {
          if (wordsSink != null && !released && guard != null && !guard.isEmpty()) {
            var trimmed = guard.toString().trim();
            if (!"NOOP".equalsIgnoreCase(trimmed) && !"SILENT".equalsIgnoreCase(trimmed)) {
              wordsSink.say(guard.toString());
            }
          }
          break;
        }
      }
    } catch (RuntimeException failed) {
      System.err.println("  [helios-events] event pump failed: " + failed.getMessage());
    }
  }

  private static boolean couldBeSilentToken(CharSequence buffer) {
    var trimmed = buffer.toString().trim().toUpperCase(Locale.ROOT);
    if (trimmed.isEmpty()) {
      return buffer.length() < MessagingLimits.AGENT_TEXT_MAX;
    }
    return "NOOP".startsWith(trimmed) || "SILENT".startsWith(trimmed);
  }

  private static void joinQuietly(Thread thread, Duration timeout) {
    try {
      thread.join(timeout);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    }
  }
}
