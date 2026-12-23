/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.harness.Harnesses;
import java.util.ArrayList;
import java.util.Collection;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Expands {@code <@id>} tokens inside handed human messages into current {@code @handle (Name)}
 * labels strictly for ids listed in that message's {@code mentions}; any {@code <@id>} whose id is
 * not in {@code mentions} is left verbatim as typed.
 */
final class MentionExpander {

  private static final Pattern MENTION_TOKEN =
      Pattern.compile("<@([A-Za-z0-9][A-Za-z0-9_-]{0,63})>");
  private static final Pattern LINE_END = Pattern.compile("\\R");

  private MentionExpander() {}

  static List<TurnStore.WaitingMessage> expand(
      Sqlite db, List<TurnStore.WaitingMessage> messages, Map<Long, List<String>> mentionsBySeq) {
    if (mentionsBySeq.isEmpty()) {
      return messages;
    }
    var toResolve = collectIds(messages, mentionsBySeq);
    if (toResolve.isEmpty()) {
      return messages;
    }
    var labels = resolveLabels(db, toResolve);
    var expanded = new ArrayList<TurnStore.WaitingMessage>(messages.size());
    for (var msg : messages) {
      var allowed = mentionsBySeq.get(msg.seq());
      if (!hasCandidate(msg, allowed)) {
        expanded.add(msg);
        continue;
      }
      var replaced = replaceTokens(msg.text(), allowed, labels);
      expanded.add(
          replaced.equals(msg.text())
              ? msg
              : new TurnStore.WaitingMessage(
                  msg.seq(), msg.authorId(), msg.handle(), msg.authorName(), replaced, msg.refs()));
    }
    return List.copyOf(expanded);
  }

  private static LinkedHashSet<String> collectIds(
      List<TurnStore.WaitingMessage> messages, Map<Long, List<String>> mentionsBySeq) {
    var ids = new LinkedHashSet<String>();
    for (var msg : messages) {
      var allowed = mentionsBySeq.get(msg.seq());
      if (!hasCandidate(msg, allowed)) {
        continue;
      }
      var matcher = MENTION_TOKEN.matcher(msg.text());
      while (matcher.find()) {
        var id = matcher.group(1);
        if (allowed.contains(id)) {
          ids.add(id);
        }
      }
    }
    return ids;
  }

  private static boolean hasCandidate(TurnStore.WaitingMessage msg, List<String> allowed) {
    return allowed != null && !allowed.isEmpty() && msg.text() != null && msg.text().contains("<@");
  }

  private static Map<String, String> resolveLabels(Sqlite db, Collection<String> ids) {
    var labels = new LinkedHashMap<String, String>();
    var personIds = new ArrayList<String>();
    for (var id : ids) {
      if (Harnesses.names().contains(id)) {
        labels.put(id, "@" + id + " (" + Harnesses.displayName(id) + ")");
      } else {
        personIds.add(id);
      }
    }
    if (!personIds.isEmpty()) {
      var placeholders = new StringBuilder();
      for (var i = 0; i < personIds.size(); i++) {
        if (i > 0) {
          placeholders.append(", ");
        }
        placeholders.append('?').append(i + 1);
      }
      db.query(
          "SELECT id, COALESCE(handle, id), COALESCE(NULLIF(display_name, ''), handle, id)"
              + " FROM fdes WHERE id IN ("
              + placeholders
              + ")",
          row -> {
            var id = row.text(0);
            var handle = LINE_END.matcher(row.text(1)).replaceAll(" ");
            var display = LINE_END.matcher(row.text(2)).replaceAll(" ");
            labels.put(id, "@" + handle + " (" + display + ")");
            return Boolean.TRUE;
          },
          personIds.toArray(new Object[0]));
      var unresolved = personIds.stream().filter(id -> !labels.containsKey(id)).toList();
      if (!unresolved.isEmpty()) {
        var rPlaceholders = new StringBuilder();
        for (var i = 0; i < unresolved.size(); i++) {
          if (i > 0) {
            rPlaceholders.append(", ");
          }
          rPlaceholders.append('?').append(i + 1);
        }
        var args = unresolved.toArray(new Object[0]);
        db.query(
            "SELECT id, slug, name FROM routines WHERE id IN ("
                + rPlaceholders
                + ") OR slug IN ("
                + rPlaceholders
                + ")",
            row -> {
              var id = row.text(0);
              var slug = LINE_END.matcher(row.text(1)).replaceAll(" ");
              var name = LINE_END.matcher(row.text(2)).replaceAll(" ");
              var label = "@" + slug + " (" + name + ")";
              if (unresolved.contains(id)) {
                labels.put(id, label);
              }
              if (unresolved.contains(slug)) {
                labels.put(slug, label);
              }
              return Boolean.TRUE;
            },
            args);
      }
    }
    return labels;
  }

  private static String replaceTokens(
      String text, List<String> allowed, Map<String, String> labels) {
    var matcher = MENTION_TOKEN.matcher(text);
    var out = new StringBuilder(text.length());
    while (matcher.find()) {
      var id = matcher.group(1);
      var replacement = allowed.contains(id) ? labels.getOrDefault(id, "@" + id) : matcher.group(0);
      matcher.appendReplacement(out, Matcher.quoteReplacement(replacement));
    }
    matcher.appendTail(out);
    var result = out.toString();
    return result.length() <= MessagingLimits.TURN_TEXT_MAX
        ? result
        : MessagingLimits.truncateChars(result, MessagingLimits.TURN_TEXT_MAX);
  }
}
