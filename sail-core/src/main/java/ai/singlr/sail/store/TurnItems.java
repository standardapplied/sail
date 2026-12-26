/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.harness.SignIn;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Folds a finished or cut turn's chat items into the thread messages {@link TurnStore#closed}
 * writes: the agent's own words joined by the paragraph rule and bounded by {@link
 * MessagingLimits#AGENT_TEXT_MAX}, the tool step count, and any {@code told}, {@code failed} or
 * {@code signed_out} notices in logged order.
 */
public final class TurnItems {

  static final String TEXT_KIND = ChatWire.kind(ChatItem.Text.class);
  static final String TOOL_KIND = ChatWire.kind(ChatItem.Tool.class);
  static final String TOLD_KIND = ChatWire.kind(ChatWire.Told.class);
  static final String FAILED_KIND = ChatWire.kind(ChatItem.Failed.class);
  static final String SIGNED_OUT_KIND = ChatWire.kind(ChatItem.SignedOut.class);
  static final String CLIPPED_DETAIL = YamlUtil.dumpJson(Map.of("clipped", true));

  record Note(String text, String detail) {}

  record Folded(String text, boolean clipped, long steps, List<Note> notes, boolean signedOut) {}

  private record Joined(String text, boolean clipped) {}

  private TurnItems() {}

  /**
   * Updates the short single-line {@code doing} status of the open turn bound to {@code session}
   * (N1), emitting {@code thread.changed} only when the clipped label actually changes (never per
   * streamed word and never marking the thread unread).
   */
  public static void updateDoing(
      Sqlite db, StreamLog streamLog, String session, String rawDoing, Instant at) {
    if (Strings.isBlank(session)) {
      return;
    }
    var doing = MessagingLimits.clipOneLine(rawDoing, MessagingLimits.DOING_MAX);
    if (doing == null) {
      return;
    }
    java.util.Objects.requireNonNull(at, "at");
    db.transaction(
        () -> {
          var threadId =
              db.queryOne(
                      "SELECT thread_id FROM thread_turns"
                          + " WHERE session = ?1 AND ended_at IS NULL LIMIT 1",
                      row -> row.text(0),
                      session)
                  .orElse(null);
          if (threadId == null) {
            return;
          }
          db.execute(
              "UPDATE thread_turns SET doing = ?2"
                  + " WHERE thread_id = ?1 AND ended_at IS NULL AND COALESCE(doing, '') <> ?2",
              threadId,
              doing);
          if (db.changes() > 0) {
            TurnStore.announceThreadChanged(db, streamLog, threadId, at);
          }
        });
  }

  /**
   * Updates the short single-line {@code doing} status of an explicit open turn ({@code threadId},
   * {@code turn}) such as an in-process Helios turn (N1), emitting {@code thread.changed} only when
   * the label changes.
   */
  public static void updateDoingForThread(
      Sqlite db, StreamLog streamLog, String threadId, long turn, String rawDoing, Instant at) {
    MessagingLimits.requireThreadId(threadId);
    MessagingLimits.requirePositiveSeq(turn, "Turn");
    var doing = MessagingLimits.clipOneLine(rawDoing, MessagingLimits.DOING_MAX);
    if (doing == null) {
      return;
    }
    java.util.Objects.requireNonNull(at, "at");
    db.transaction(
        () -> {
          db.execute(
              "UPDATE thread_turns SET doing = ?3"
                  + " WHERE thread_id = ?1 AND turn = ?2 AND ended_at IS NULL"
                  + "   AND COALESCE(doing, '') <> ?3",
              threadId,
              turn,
              doing);
          if (db.changes() > 0) {
            TurnStore.announceThreadChanged(db, streamLog, threadId, at);
          }
        });
  }

  static Folded fold(
      ChatStore.Items items,
      String session,
      long from,
      long to,
      String agent,
      String ownerName,
      String ownerId) {
    var textItems = items.between(session, TEXT_KIND, from, to, MessagingLimits.TURN_ITEMS_MAX + 1);
    var more = textItems.size() > MessagingLimits.TURN_ITEMS_MAX;
    var joined = joinText(more ? textItems.subList(0, MessagingLimits.TURN_ITEMS_MAX) : textItems);
    var steps = items.countBetween(session, TOOL_KIND, from, to);
    var noticeItems = new ArrayList<ChatStore.Item>();
    noticeItems.addAll(items.between(session, TOLD_KIND, from, to, MessagingLimits.TURN_ITEMS_MAX));
    noticeItems.addAll(
        items.between(session, FAILED_KIND, from, to, MessagingLimits.TURN_ITEMS_MAX));
    noticeItems.addAll(
        items.between(session, SIGNED_OUT_KIND, from, to, MessagingLimits.TURN_ITEMS_MAX));
    noticeItems.sort(Comparator.comparingLong(ChatStore.Item::seq));
    var notes = new ArrayList<Note>(noticeItems.size());
    var signedOut = false;
    for (var notice : noticeItems) {
      var note = noteOf(notice, agent, ownerName, ownerId);
      if (note != null) {
        notes.add(note);
      }
      if (SIGNED_OUT_KIND.equals(notice.kind())) {
        signedOut = true;
      }
    }
    var clipped = joined.clipped() || more;
    return new Folded(joined.text(), clipped, steps, List.copyOf(notes), signedOut);
  }

  static void writeClosedDirect(
      Sqlite db,
      StreamLog streamLog,
      StreamLog.Audience audience,
      String threadId,
      long turn,
      String agent,
      long lastSeq,
      Instant since,
      String replyText,
      long steps,
      TurnStore.Usage usage,
      String billingSource,
      Instant at) {
    var clipped = replyText != null && replyText.length() > MessagingLimits.AGENT_TEXT_MAX;
    var text =
        Strings.isBlank(replyText)
            ? ""
            : MessagingLimits.truncateChars(replyText, MessagingLimits.AGENT_TEXT_MAX);
    writeClosed(
        db,
        streamLog,
        audience,
        threadId,
        turn,
        agent,
        lastSeq,
        since,
        new Folded(text, clipped, Math.max(0L, steps), List.of(), false),
        usage,
        billingSource,
        at);
  }

  static void writeClosed(
      Sqlite db,
      StreamLog streamLog,
      StreamLog.Audience audience,
      String threadId,
      long turn,
      String agent,
      long lastSeq,
      Instant since,
      Folded folded,
      TurnStore.Usage usage,
      String billingSource,
      Instant at) {
    var nextSeq = lastSeq;
    if (!Strings.isBlank(folded.text())) {
      nextSeq++;
      MessageWrite.into(
          db,
          streamLog,
          audience,
          new ThreadMessages.Message(
              new MessageId(threadId, nextSeq),
              Ids.newId().toString(),
              threadId,
              nextSeq,
              agent,
              at,
              ThreadMessages.MessageKind.TEXT,
              folded.text(),
              List.of(),
              null,
              turn,
              null,
              null,
              folded.clipped() ? CLIPPED_DETAIL : null,
              0L),
          List.of(),
          false,
          "");
    }
    if (folded.steps() > 0L) {
      nextSeq++;
      var seconds =
          usage != null
              ? Math.max(0L, usage.durationMs() / 1_000L)
              : Math.max(0L, Duration.between(since, at).toSeconds());
      MessageWrite.into(
          db,
          streamLog,
          audience,
          new ThreadMessages.Message(
              new MessageId(threadId, nextSeq),
              Ids.newId().toString(),
              threadId,
              nextSeq,
              agent,
              at,
              ThreadMessages.MessageKind.STEPS,
              null,
              List.of(),
              null,
              turn,
              folded.steps(),
              seconds,
              stepsDetail(billingSource, usage),
              0L),
          List.of(),
          false,
          "");
    }
    for (var note : folded.notes()) {
      nextSeq++;
      MessageWrite.into(
          db,
          streamLog,
          audience,
          new ThreadMessages.Message(
              new MessageId(threadId, nextSeq),
              Ids.newId().toString(),
              threadId,
              nextSeq,
              agent,
              at,
              ThreadMessages.MessageKind.NOTE,
              note.text(),
              List.of(),
              null,
              turn,
              null,
              null,
              note.detail(),
              0L),
          List.of(),
          false,
          "");
    }
  }

  static String stepsDetail(String billingSource, TurnStore.Usage usage) {
    if (Strings.isBlank(billingSource)) {
      return null;
    }
    var detail = new LinkedHashMap<String, Object>();
    detail.put("billing_source", billingSource);
    if (AgentAuthStore.AuthSource.API_KEY.wire().equals(billingSource)
        && usage != null
        && usage.costUsd() != null
        && usage.costUsd() >= 0.0) {
      detail.put("cost_cents", Math.round(usage.costUsd() * 100.0));
    }
    return YamlUtil.dumpJson(detail);
  }

  static String signedOutDetail(String agent, String ownerId) {
    var detail = new LinkedHashMap<String, Object>();
    detail.put("reason", "agent_signed_out");
    detail.put("agent", agent);
    if (!Strings.isBlank(ownerId)) {
      detail.put("for_person", ownerId);
    }
    return YamlUtil.dumpJson(detail);
  }

  private static Joined joinText(List<ChatStore.Item> textItems) {
    var words = new StringBuilder();
    var turn = new TurnText();
    var clipped = false;
    for (var item : textItems) {
      var fields = YamlUtil.parseJsonLine(item.payload(), ChatStore.MAX_PAYLOAD_CHARS);
      if (fields.get("under") != null) {
        continue;
      }
      var raw = fields.get("text") instanceof String s ? s : null;
      var newParagraph = Boolean.TRUE.equals(fields.get("new_paragraph"));
      var piece = turn.piece(raw, newParagraph);
      if (piece.isEmpty()) {
        continue;
      }
      var room = MessagingLimits.AGENT_TEXT_MAX - words.length();
      if (piece.length() <= room) {
        words.append(piece);
      } else {
        words.append(MessagingLimits.truncateChars(piece, room));
        clipped = true;
        break;
      }
    }
    return new Joined(words.toString(), clipped);
  }

  private static Note noteOf(ChatStore.Item item, String agent, String ownerName, String ownerId) {
    if (SIGNED_OUT_KIND.equals(item.kind())) {
      return new Note(signedOutSentence(agent, ownerName), signedOutDetail(agent, ownerId));
    }
    var fields = YamlUtil.parseJsonLine(item.payload(), ChatStore.MAX_PAYLOAD_CHARS);
    var words = fields.get("words") instanceof String s ? s : null;
    if (Strings.isBlank(words)) {
      return null;
    }
    return new Note(MessagingLimits.truncateChars(words, MessagingLimits.AGENT_TEXT_MAX), null);
  }

  static String signedOutSentence(String agent, String ownerName) {
    var flow = Harnesses.find(agent).map(h -> h.signIn().flow()).orElse(SignIn.Flow.TERMINAL);
    if (flow.guided()) {
      return Harnesses.displayName(agent)
          + " is not signed in. Sign in, then send your next message.";
    }
    return Harnesses.displayName(agent)
        + " is not signed in in "
        + ownerName
        + "'s workspace. "
        + ownerName
        + " signs in there in a terminal, and the next message here starts it.";
  }
}
