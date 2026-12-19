/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TurnText;
import java.time.Instant;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Supplier;

/**
 * Gathers an agent turn's streamed text fragments across {@link Gathering#DELTA_WINDOW} and offers
 * each frame to the connections currently reading the thread through {@link StreamLog#whoReads} and
 * {@link StreamHub#words}.
 */
public final class TurnWords {

  /** Words emitted so far (capped at {@link MessagingLimits#AGENT_TEXT_MAX}) and the next index. */
  public record SoFar(String words, long nextIndex) {}

  private final StreamLog log;
  private final StreamHub hub;
  private final String threadId;
  private final String agent;
  private final String turnId;
  private final Gathering<String> gathered;
  private final StringBuilder emitted = new StringBuilder();
  private final TurnText turn = new TurnText();
  private long index;

  public static TurnWords of(
      MessagingRouter.Stores stores, String threadId, String agent, String turnId) {
    Objects.requireNonNull(stores, "stores");
    return new TurnWords(
        stores.streamLog(),
        stores.hub(),
        DateTimeUtils::now,
        Thread::sleep,
        threadId,
        agent,
        turnId);
  }

  TurnWords(
      StreamLog log,
      StreamHub hub,
      Supplier<Instant> clock,
      Gathering.Delay delay,
      String threadId,
      String agent,
      String turnId) {
    this.log = Objects.requireNonNull(log, "log");
    this.hub = Objects.requireNonNull(hub, "hub");
    this.threadId = MessagingLimits.requireThreadId(threadId);
    this.agent = MessagingLimits.requirePersonId(agent, "Agent");
    this.turnId = MessagingLimits.requireTurnId(turnId);
    this.gathered =
        new Gathering<>(
            this, "sail-turn-words-" + this.turnId, clock, delay, TurnWords::join, this::emit);
  }

  String turnId() {
    return turnId;
  }

  /** Takes one fragment of the turn's words, joined to those before it as {@link TurnText} says. */
  public synchronized void say(String text, boolean newParagraph) {
    say(turn.piece(text, newParagraph));
  }

  /**
   * Takes one fragment of what the agent says, in pieces of at most {@link
   * MessagingLimits#WORDS_TEXT_MAX} characters so that no frame is longer; null and empty say
   * nothing.
   */
  public synchronized void say(String text) {
    if (text == null || text.isEmpty()) {
      return;
    }
    for (var from = 0; from < text.length(); ) {
      var to = pieceEnd(text, from);
      gathered.take(text.substring(from, to));
      from = to;
    }
  }

  /** Everything emitted so far and the index the next frame will carry, read atomically. */
  public synchronized SoFar soFar() {
    return new SoFar(emitted.toString(), index);
  }

  /** Where the piece of {@code text} that begins at {@code from} ends, never inside a pair. */
  private static int pieceEnd(String text, int from) {
    var to = Math.min(text.length(), from + MessagingLimits.WORDS_TEXT_MAX);
    return to < text.length() && Character.isHighSurrogate(text.charAt(to - 1)) ? to - 1 : to;
  }

  /** Sends any gathered words now, before the turn's final message is stored. */
  public void flush() {
    gathered.flush();
  }

  private static Optional<String> join(String pending, String next) {
    if (pending.length() + next.length() > MessagingLimits.WORDS_TEXT_MAX) {
      return Optional.empty();
    }
    return Optional.of(pending + next);
  }

  private void emit(String text) {
    var room = MessagingLimits.AGENT_TEXT_MAX - emitted.length();
    if (room > 0) {
      emitted.append(text.length() <= room ? text : MessagingLimits.truncateChars(text, room));
    }
    var frameIndex = index++;
    if (!hub.isWordsWanted(threadId)) {
      return;
    }
    var frame = StreamConnection.Delivery.words(threadId, agent, turnId, frameIndex, text);
    log.whoReads(threadId, audience -> hub.words(audience, frame));
  }
}
