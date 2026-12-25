/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

/**
 * Single source of truth for artifact visibility predicates and scope-safe {@code channel_id} /
 * {@code thread_id} SQL projections across {@link ArtifactStore}, {@link SearchArtifacts}, {@link
 * ThreadQueue}, and {@code ReferenceLoader}.
 *
 * <p>Every check enforces active channel membership ({@code left_at IS NULL}), unarchived channels
 * ({@code archived_at IS NULL}), and {@link MessagingAccess#visible(String)} with zero owner or
 * admin bypasses on restricted threads. The {@code personParam} argument to every method must be a
 * literal SQL bind placeholder (such as {@code "?1"} or {@code "?2"}), never untrusted input.
 */
public final class ArtifactVisibility {

  private ArtifactVisibility() {}

  /**
   * {@code EXISTS} predicate checking that {@code personParam} is an active member of artifact
   * {@code a}'s unarchived channel ({@code a.channel_id}).
   */
  public static String channelMemberExists(String personParam) {
    return "EXISTS ("
        + " SELECT 1 FROM channel_members cm"
        + " JOIN channels cc ON cc.id = cm.channel_id AND cc.archived_at IS NULL"
        + " WHERE cm.channel_id = a.channel_id"
        + "   AND cm.member_id = "
        + personParam
        + "   AND cm.left_at IS NULL)";
  }

  /**
   * {@code EXISTS} predicate checking that {@code personParam} can currently read artifact {@code
   * a}'s thread ({@code a.thread_id}): active member of its unarchived channel, matching channel
   * when {@code a.channel_id} is set, and satisfying {@link MessagingAccess#visible(String)}.
   */
  public static String threadVisibleExists(String personParam) {
    return "EXISTS ("
        + " SELECT 1 FROM threads t"
        + " JOIN channels tc ON tc.id = t.channel_id AND tc.archived_at IS NULL"
        + " JOIN channel_members tm"
        + "   ON tm.channel_id = t.channel_id"
        + "  AND tm.member_id = "
        + personParam
        + "  AND tm.left_at IS NULL"
        + " WHERE t.id = a.thread_id"
        + "   AND (a.channel_id IS NULL OR a.channel_id = t.channel_id)"
        + "   AND "
        + MessagingAccess.visible(personParam)
        + ")";
  }

  /**
   * Canonical SQL {@code WHERE} predicate deciding whether {@code personParam} may see artifact
   * {@code a}.
   */
  public static String clause(String personParam) {
    return "(a.scope = 'company'"
        + " OR (a.scope = 'person' AND a.owner_id = "
        + personParam
        + ")"
        + " OR (a.scope = 'channel' AND "
        + channelMemberExists(personParam)
        + ")"
        + " OR (a.scope = 'thread' AND "
        + threadVisibleExists(personParam)
        + "))";
  }

  /**
   * Scope-safe SQL projection for {@code a.channel_id}:
   *
   * <ul>
   *   <li>{@code company}: always {@code NULL} (never leaks private origin channels).
   *   <li>{@code person}: {@code a.channel_id} only while {@code personParam} is still an active
   *       member of that unarchived channel.
   *   <li>{@code channel} / {@code thread}: {@code a.channel_id} (already verified by {@link
   *       #clause(String)}).
   * </ul>
   */
  static String visibleChannelIdExpr(String personParam) {
    return "CASE"
        + " WHEN a.scope = 'company' THEN NULL"
        + " WHEN a.scope = 'person' THEN"
        + "   CASE WHEN a.channel_id IS NOT NULL AND "
        + channelMemberExists(personParam)
        + "     THEN a.channel_id ELSE NULL END"
        + " ELSE a.channel_id"
        + " END";
  }

  /**
   * Scope-safe SQL projection for {@code a.thread_id}:
   *
   * <ul>
   *   <li>{@code thread}: {@code a.thread_id} (already verified by {@link #clause(String)}).
   *   <li>{@code person}: {@code a.thread_id} only while {@code personParam} still satisfies {@link
   *       #threadVisibleExists(String)}.
   *   <li>{@code channel} / {@code company}: always {@code NULL} (never leaks restricted origin
   *       threads).
   * </ul>
   */
  static String visibleThreadIdExpr(String personParam) {
    return "CASE"
        + " WHEN a.scope = 'thread' THEN a.thread_id"
        + " WHEN a.scope = 'person' AND a.thread_id IS NOT NULL AND "
        + threadVisibleExists(personParam)
        + "   THEN a.thread_id"
        + " ELSE NULL"
        + " END";
  }

  /**
   * Batched correlated lookup for each child thread's newest caller-visible deliverable filename
   * (excluding {@code company}-scoped artifacts so origin threads are never correlated).
   */
  static String latestByThreadSql(String valuesClause) {
    return "WITH targets(thread_id) AS (VALUES "
        + valuesClause
        + ") SELECT tg.thread_id,"
        + " (SELECT COALESCE(NULLIF(a.filename, ''), a.title)"
        + "  FROM artifacts a"
        + "  WHERE a.thread_id = tg.thread_id"
        + "    AND a.scope != 'company'"
        + "    AND "
        + clause("?1")
        + "    AND "
        + threadVisibleExists("?1")
        + "  ORDER BY a.updated_at DESC, a.id DESC"
        + "  LIMIT 1)"
        + " FROM targets tg";
  }
}
