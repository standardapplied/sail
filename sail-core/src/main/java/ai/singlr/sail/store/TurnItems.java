/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.harness.Harnesses;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;

/**
 * Folds a finished or cut turn's chat items into the thread messages {@link TurnStore#closed}
 * writes: the agent's own words joined by the paragraph rule and bounded by {@link
 * MessagingLimits#AGENT_TEXT_MAX}, the tool step count, and any {@code told}, {@code failed} or
 * {@code signed_out} notices in logged order.
 */
final class TurnItems {

  static final String TEXT_KIND = ChatWire.kind(ChatItem.Text.class);
  static final String TOOL_KIND = ChatWire.kind(ChatItem.Tool.class);
  static final String TOLD_KIND = ChatWire.kind(ChatWire.Told.class);
  static final String FAILED_KIND = ChatWire.kind(ChatItem.Failed.class);
  static final String SIGNED_OUT_KIND = ChatWire.kind(ChatItem.SignedOut.class);

  record Folded(String text, long steps, List<String> notes) {}

  private TurnItems() {}

  static Folded fold(
      ChatStore.Items items, String session, long from, long to, String agent, String ownerName) {
    var textItems = items.between(session, TEXT_KIND, from, to, MessagingLimits.TURN_ITEMS_MAX);
    var text = joinText(textItems);
    var steps = items.countBetween(session, TOOL_KIND, from, to);
    var noticeItems = new ArrayList<ChatStore.Item>();
    noticeItems.addAll(items.between(session, TOLD_KIND, from, to, MessagingLimits.TURN_ITEMS_MAX));
    noticeItems.addAll(
        items.between(session, FAILED_KIND, from, to, MessagingLimits.TURN_ITEMS_MAX));
    noticeItems.addAll(
        items.between(session, SIGNED_OUT_KIND, from, to, MessagingLimits.TURN_ITEMS_MAX));
    noticeItems.sort(Comparator.comparingLong(ChatStore.Item::seq));
    var notes = new ArrayList<String>(noticeItems.size());
    for (var notice : noticeItems) {
      var noteText = noteTextOf(notice, agent, ownerName);
      if (noteText != null) {
        notes.add(noteText);
      }
    }
    return new Folded(text, steps, List.copyOf(notes));
  }

  private static String joinText(List<ChatStore.Item> textItems) {
    var words = new StringBuilder();
    var turn = new TurnText();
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
        break;
      }
    }
    return words.toString();
  }

  private static String noteTextOf(ChatStore.Item item, String agent, String ownerName) {
    if (SIGNED_OUT_KIND.equals(item.kind())) {
      return signedOutSentence(agent, ownerName);
    }
    var fields = YamlUtil.parseJsonLine(item.payload(), ChatStore.MAX_PAYLOAD_CHARS);
    var words = fields.get("words") instanceof String s ? s : null;
    if (Strings.isBlank(words)) {
      return null;
    }
    return MessagingLimits.truncateChars(words, MessagingLimits.AGENT_TEXT_MAX);
  }

  static String signedOutSentence(String agent, String ownerName) {
    return Harnesses.displayName(agent)
        + " is not signed in in "
        + ownerName
        + "'s workspace. "
        + ownerName
        + " signs in there in a terminal, and the next message here starts it.";
  }
}
