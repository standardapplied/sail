/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.time.Instant;
import java.util.Arrays;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * One thing in a person's inbox, made by the server from what happened in a thread they see: an
 * agent's ask of them, a review or a wait of a task on them, a mention of them. {@code message} is
 * the message it is about (the ask, the newest mention), null for a task's. {@code snoozed} is null
 * while it is open.
 */
public record InboxItem(
    String id,
    Kind kind,
    String threadId,
    String channelId,
    MessageId message,
    String text,
    List<String> options,
    Instant at,
    Snooze snoozed) {

  public InboxItem {
    Objects.requireNonNull(id, "id");
    Objects.requireNonNull(kind, "kind");
    Objects.requireNonNull(threadId, "threadId");
    Objects.requireNonNull(channelId, "channelId");
    Objects.requireNonNull(text, "text");
    options = List.copyOf(options);
    Objects.requireNonNull(at, "at");
  }

  public enum Kind {
    ASK("ask"),
    APPROVAL("approval"),
    REVIEW("review"),
    WAITS("waits"),
    MENTION("mention");

    private final String wire;

    Kind(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    /**
     * Whether an item of it is an agent's ask of its person, which ends only when the ask is
     * answered or withdrawn in its thread: it is snoozed, never marked done.
     */
    public boolean asks() {
      return this == ASK || this == APPROVAL;
    }

    public static Optional<Kind> of(String wire) {
      return Arrays.stream(values()).filter(value -> value.wire.equals(wire)).findFirst();
    }
  }

  /**
   * Until when an item is out of the way: an instant, or the next reply in its thread, a message of
   * a person's or an agent's other than its person (a note is none).
   */
  public sealed interface Snooze {}

  public record Until(Instant at) implements Snooze {
    public Until {
      Objects.requireNonNull(at, "at");
    }
  }

  public record NextReply() implements Snooze {}

  public boolean open() {
    return snoozed == null;
  }

  InboxItem snoozedAs(Snooze snooze) {
    return new InboxItem(id, kind, threadId, channelId, message, text, options, at, snooze);
  }
}
