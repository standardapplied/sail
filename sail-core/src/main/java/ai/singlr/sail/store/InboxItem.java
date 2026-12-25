/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import java.time.Instant;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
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
    String detail,
    String by,
    String summary) {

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
      boolean unread,
      String detail) {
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
        detail,
        null,
        null);
  }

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
        null,
        null,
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
    by = by == null || by.isBlank() ? null : by;
    summary = summary == null || summary.isBlank() ? null : summary;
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
        unread,
        detail,
        by,
        summary);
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
        unread,
        detail,
        by,
        summary);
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
        unread,
        detail,
        by,
        summary);
  }

  static InboxItem fromRow(Sqlite.Row row) {
    var threadId = row.text(2);
    var options = row.text(6);
    var state = State.of(row.text(8)).orElseThrow();
    var until = row.instant(9);
    Snooze snoozed =
        until != null ? new Until(until) : row.integer(10) != 0 ? new NextReply() : null;
    var doneAt = row.isNull(11) ? null : row.instant(11);
    var kind = Kind.of(row.text(1)).orElseThrow();
    var by = kind.asks() ? row.text(16) : null;
    var summary = kind.asks() ? AskDetail.summarizeAsk(row.text(17)) : null;
    return new InboxItem(
        row.text(0),
        kind,
        threadId,
        row.text(3),
        row.isNull(4) ? null : new MessageId(threadId, row.integer(4)),
        row.text(5),
        options == null ? List.of() : List.of(options.split(",")),
        row.instant(7),
        state,
        snoozed,
        doneAt,
        row.text(13),
        row.integer(14) != 0,
        row.text(15),
        by,
        summary);
  }

  Map<String, Object> toWireMap() {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", id);
    map.put("kind", kind.wire());
    map.put("thread_id", threadId);
    map.put("channel_id", channelId);
    map.put("thread_title", threadTitle);
    map.put("unread", unread);
    if (message != null) {
      map.put("message", message.format());
    }
    if (by != null) {
      map.put("by", by);
    }
    if (summary != null) {
      map.put("summary", summary);
    }
    map.put("text", text);
    if (!options.isEmpty()) {
      map.put("options", options);
    }
    map.put("at", DateTimeUtils.format(at));
    map.put("state", state.wire());
    switch (snoozed) {
      case Until until -> map.put("snoozed_until", DateTimeUtils.format(until.at()));
      case NextReply _ -> map.put("snoozed_until", "next_reply");
      case null -> {}
    }
    if (doneAt != null) {
      map.put("done_at", DateTimeUtils.format(doneAt));
    }
    if (detail != null && !detail.isBlank()) {
      map.putAll(YamlUtil.parseJsonLine(detail, MessagingLimits.DETAIL_MAX));
    }
    return map;
  }
}
