/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.Collection;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Objects;
import java.util.Set;

/**
 * Batched single-query thread visibility lookups for callers like {@code GET /v1/traces} (K4d),
 * avoiding N+1 read transactions while enforcing identical channel-membership and restricted
 * participant rules as {@link MessagingAccess}.
 */
public final class ThreadVisibility {

  private static final int BATCH_SIZE = 200;

  private ThreadVisibility() {}

  /**
   * Subset of {@code threadIds} visible to {@code personId} (active channel member, and either
   * channel-visible or a participant of a restricted thread), evaluated in one batched read
   * transaction with zero N+1 queries (K4d).
   */
  public static Set<String> visibleThreadIds(
      Sqlite db, String personId, Collection<String> threadIds) {
    Objects.requireNonNull(db, "db");
    MessagingLimits.requirePersonId(personId, "Person id");
    if (threadIds == null || threadIds.isEmpty()) {
      return Set.of();
    }
    var unique = new LinkedHashSet<String>(threadIds.size());
    for (var id : threadIds) {
      if (id != null && !id.isBlank()) {
        unique.add(id.trim());
      }
    }
    if (unique.isEmpty()) {
      return Set.of();
    }
    var list = List.copyOf(unique);
    return db.read(
        () -> {
          var visible = new LinkedHashSet<String>();
          for (var start = 0; start < list.size(); start += BATCH_SIZE) {
            var chunk = list.subList(start, Math.min(start + BATCH_SIZE, list.size()));
            var sql = visibleThreadsSql(chunk.size());
            var params = new Object[chunk.size() + 1];
            params[0] = personId;
            for (var i = 0; i < chunk.size(); i++) {
              params[i + 1] = chunk.get(i);
            }
            visible.addAll(db.query(sql, row -> row.text(0), params));
          }
          return Set.copyOf(visible);
        });
  }

  static String visibleThreadsSql(int count) {
    var placeholders = new StringBuilder();
    for (var i = 0; i < count; i++) {
      if (i > 0) {
        placeholders.append(", ");
      }
      placeholders.append('?').append(i + 2);
    }
    return "SELECT t.id FROM threads t"
        + " JOIN channel_members m"
        + "   ON m.channel_id = t.channel_id AND m.member_id = ?1 AND m.left_at IS NULL"
        + " WHERE t.id IN ("
        + placeholders
        + ") AND "
        + MessagingAccess.visible("?1");
  }
}
