/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.store.MessagingMentionException.Why;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/** Validation, resolution and storage encoding for message mentions. */
final class Mentions {

  static final String UNKNOWN_MENTION_MESSAGE = "That person or agent is not available here.";

  static final String ACTIVE_MENTIONED_MEMBERS_SQL =
      "SELECT member_id FROM channel_members"
          + " WHERE channel_id = ?1 AND left_at IS NULL"
          + " AND member_id IN (SELECT value FROM json_each(?2))";

  private Mentions() {}

  /** Pure edge check before any database transaction begins. */
  static List<String> clean(List<String> mentions) {
    if (mentions == null || mentions.isEmpty()) {
      return List.of();
    }
    if (mentions.size() > MessagingLimits.MENTIONS_MAX) {
      throw new MessagingMentionException(
          Why.TOO_MANY, "A message mentions at most " + MessagingLimits.MENTIONS_MAX + " ids.");
    }
    var seen = new HashSet<String>(mentions.size());
    for (var id : mentions) {
      if (id == null || !MessagingLimits.PERSON_ID.matcher(id).matches()) {
        throw new MessagingMentionException(Why.UNKNOWN, UNKNOWN_MENTION_MESSAGE);
      }
      if (!seen.add(id)) {
        throw new MessagingMentionException(
            Why.DUPLICATE, "Mention '" + id + "' appears more than once.");
      }
    }
    return List.copyOf(mentions);
  }

  /**
   * Resolves {@code mentions} against {@code channelId} inside the write transaction, returning the
   * offered agents mentioned in mention order, or an empty list when every mention is an active
   * channel member.
   */
  static List<String> resolveAgents(Sqlite db, String channelId, List<String> mentions) {
    return resolveAgents(db, null, channelId, mentions);
  }

  /**
   * Resolves {@code mentions} against {@code channelId} inside the write transaction, returning the
   * offered harnesses and visible enabled Company Agents (normalized to canonical routine id) in
   * mention order, or an empty list when every mention is an active channel member (K4e).
   */
  static List<String> resolveAgents(
      Sqlite db, String personId, String channelId, List<String> mentions) {
    if (mentions.isEmpty()) {
      return List.of();
    }
    var members =
        Set.copyOf(
            db.query(
                ACTIVE_MENTIONED_MEMBERS_SQL,
                row -> row.text(0),
                channelId,
                YamlUtil.dumpJson(mentions)));
    if (members.size() == mentions.size()) {
      return List.of();
    }
    var offered = ChannelAgents.offered(db, channelId);
    var agents = new ArrayList<String>();
    for (var id : mentions) {
      if (members.contains(id)) {
        continue;
      }
      if (offered.contains(id)) {
        if (!agents.contains(id)) {
          agents.add(id);
        }
        continue;
      }
      if (personId != null) {
        var visible = VisibleCompanyAgents.findVisible(db, personId, id).orElse(null);
        if (visible != null) {
          if (!visible.enabled()) {
            throw new MessagingMentionException(
                Why.UNKNOWN, "Company agent '" + visible.name() + "' is paused.");
          }
          if (!agents.contains(visible.id())) {
            agents.add(visible.id());
          }
          continue;
        }
      }
      if (isKnownPersonOrHarness(db, id)) {
        throw new MessagingMentionException(
            Why.NOT_IN_CHANNEL, "Mention '" + id + "' is not in this channel.");
      }
      throw new MessagingMentionException(Why.UNKNOWN, UNKNOWN_MENTION_MESSAGE);
    }
    return List.copyOf(agents);
  }

  private static boolean isKnownPersonOrHarness(Sqlite db, String id) {
    return Harnesses.names().contains(id)
        || db.queryOne(ChannelStore.ACTIVE_PERSON_SQL, row -> row.text(0), id).isPresent();
  }

  static String encode(List<String> mentions) {
    return mentions.isEmpty() ? null : String.join(",", mentions);
  }

  static List<String> decode(String raw) {
    return raw == null || raw.isEmpty() ? List.of() : List.of(raw.split(","));
  }
}
