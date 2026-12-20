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
 * the message it is about (the ask, the newest mention), null for a task's. {@code snoozed} is
 * non-null exactly while {@code state == State.SNOOZED}; {@code doneAt} is non-null exactly while
 * {@code state == State.DONE}.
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
    State state,
    Snooze snoozed,
    Instant doneAt,
    String threadTitle,
    boolean unread,
    String detail) {

  public InboxItem(
      String id,
      Kind kind,
      String threadId,
      String channelId,
      MessageId message,
      String text,
      List<String> options,
      Instant at,
      State state,
      Snooze snoozed,
      Instant doneAt,
      String threadTitle,
      boolean unread) {
    this(
        id,
        kind,
        threadId,
        channelId,
        message,
        text,
        options,
        at,
        state,
        snoozed,
        doneAt,
        threadTitle,
        unread,
        null);
  }

  public InboxItem {
    Objects.requireNonNull(id, "id");
    Objects.requireNonNull(kind, "kind");
    Objects.requireNonNull(threadId, "threadId");
    Objects.requireNonNull(channelId, "channelId");
    Objects.requireNonNull(text, "text");
    options = List.copyOf(options);
    Objects.requireNonNull(at, "at");
    Objects.requireNonNull(state, "state");
    Objects.requireNonNull(threadTitle, "threadTitle");
    switch (state) {
      case OPEN -> {
        if (snoozed != null || doneAt != null) {
          throw new IllegalArgumentException("Open inbox item must not carry snoozed or doneAt.");
        }
      }
      case SNOOZED -> {
        if (snoozed == null || doneAt != null) {
          throw new IllegalArgumentException(
              "Snoozed inbox item must carry snoozed and no doneAt.");
        }
      }
      case DONE -> {
        if (snoozed != null || doneAt == null) {
          throw new IllegalArgumentException("Done inbox item must carry doneAt and no snoozed.");
        }
      }
    }
  }

  public enum State {
    OPEN("open"),
    SNOOZED("snoozed"),
    DONE("done");

    private final String wire;

    State(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<State> of(String wire) {
      return Arrays.stream(values()).filter(value -> value.wire.equals(wire)).findFirst();
    }
  }

  public enum Kind {
    ASK("ask"),
    APPROVAL("approval"),
    REVIEW("review"),
    WAITS("waits"),
    MENTION("mention"),
    AGENT_PAUSED("agent_paused");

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

    /**
     * Whether an open item of this kind needs the person directly (everything except a task review,
     * which sits under "For review").
     */
    public boolean needsYou() {
      return this != REVIEW;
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
    return state == State.OPEN;
  }

  public boolean done() {
    return state == State.DONE;
  }

  InboxItem snoozedAs(Snooze snooze) {
    return new InboxItem(
        id,
        kind,
        threadId,
        channelId,
        message,
        text,
        options,
        at,
        State.SNOOZED,
        snooze,
        null,
        threadTitle,
        unread);
  }

  InboxItem markedDoneAt(Instant when) {
    return new InboxItem(
        id,
        kind,
        threadId,
        channelId,
        message,
        text,
        options,
        at,
        State.DONE,
        null,
        when,
        threadTitle,
        unread);
  }

  InboxItem reopened() {
    return new InboxItem(
        id,
        kind,
        threadId,
        channelId,
        message,
        text,
        options,
        at,
        State.OPEN,
        null,
        null,
        threadTitle,
        unread);
  }
}
