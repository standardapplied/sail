/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Optional;

/**
 * Resolves artifact visibility scopes to {@link StreamLog.Audience} targets and emits atomic
 * publication notes, {@code artifact.published}, and {@code artifact.deleted} stream events.
 */
final class ArtifactEvents {

  record ResolvedScope(String channelId, String threadId, StreamLog.Audience audience) {}

  private ArtifactEvents() {}

  static ResolvedScope resolveScopeAndAudience(
      Sqlite db,
      ArtifactKinds.Scope scope,
      String rawChannelId,
      String rawThreadId,
      String ownerId) {
    if (scope == ArtifactKinds.Scope.THREAD) {
      if (Strings.isBlank(rawThreadId)) {
        throw new IllegalArgumentException("thread_id is required for thread-scoped artifacts.");
      }
      var tid = rawThreadId.strip();
      var audience =
          threadAudienceForPublish(db, tid, ownerId)
              .orElseThrow(MessagingNotFoundException::thread);
      return new ResolvedScope(audience.channelId(), tid, audience);
    }
    var optionalThreadId = Strings.isBlank(rawThreadId) ? null : rawThreadId.strip();
    var optionalChannelId = Strings.isBlank(rawChannelId) ? null : rawChannelId.strip();
    if (scope == ArtifactKinds.Scope.CHANNEL) {
      if (optionalChannelId == null) {
        throw new IllegalArgumentException("channel_id is required for channel-scoped artifacts.");
      }
      var isMember =
          db.queryOne(
                  "SELECT 1 FROM channels c"
                      + " JOIN channel_members cm"
                      + "   ON cm.channel_id = c.id AND cm.member_id = ?2 AND cm.left_at IS NULL"
                      + " WHERE c.id = ?1 AND c.archived_at IS NULL",
                  r -> r.integer(0),
                  optionalChannelId,
                  ownerId)
              .isPresent();
      if (!isMember) {
        throw MessagingNotFoundException.channel();
      }
      return new ResolvedScope(
          optionalChannelId, optionalThreadId, StreamLog.Audience.channel(optionalChannelId));
    }
    if (scope == ArtifactKinds.Scope.PERSON) {
      return new ResolvedScope(
          optionalChannelId, optionalThreadId, StreamLog.Audience.personOnly(ownerId));
    }
    return new ResolvedScope(optionalChannelId, optionalThreadId, StreamLog.Audience.company());
  }

  static long emitPublished(
      Sqlite db,
      StreamLog streamLog,
      ArtifactStore.Artifact artifact,
      ResolvedScope resolved,
      Instant now) {
    var flippedViewers = List.<String>of();
    if (resolved.threadId() != null
        && artifact.scope() != ArtifactKinds.Scope.PERSON
        && canPostPublishNote(db, resolved.threadId(), resolved.channelId(), artifact.ownerId())) {
      flippedViewers = CountsChanged.readViewersOfRootThread(db, resolved.threadId(), "");
      var detail = new LinkedHashMap<String, Object>();
      detail.put("reason", "artifact_published");
      detail.put("artifact_id", artifact.id());
      detail.put("artifact_title", artifact.title());
      detail.put("artifact_kind", artifact.kind().wire());
      detail.put("artifact_size_bytes", artifact.sizeBytes());
      MessageWrite.noteInTx(
          db,
          streamLog,
          resolved.threadId(),
          artifact.createdBy(),
          "Published artifact: " + artifact.title(),
          YamlUtil.dumpJson(detail),
          now,
          resolved.channelId(),
          false);
    }
    if (resolved.audience() != null) {
      streamLog.append(
          resolved.audience(), StreamLog.EventType.ARTIFACT_PUBLISHED, artifact.toWire(), now);
    }
    if (!flippedViewers.isEmpty()) {
      CountsChanged.announceForPeople(db, streamLog, flippedViewers, now);
    }
    return streamLog.position();
  }

  private static boolean canPostPublishNote(
      Sqlite db, String threadId, String requiredChannelId, String ownerId) {
    return db.queryOne(
            "SELECT 1 FROM threads t"
                + " JOIN channels c ON c.id = t.channel_id AND c.archived_at IS NULL"
                + " JOIN channel_members cm"
                + "   ON cm.channel_id = t.channel_id AND cm.member_id = ?2 AND cm.left_at IS NULL"
                + " WHERE t.id = ?1"
                + "   AND (?3 IS NULL OR t.channel_id = ?3)"
                + "   AND "
                + MessagingAccess.visible("?2"),
            r -> r.integer(0),
            threadId,
            ownerId,
            requiredChannelId)
        .isPresent();
  }

  static long emitDeleted(
      Sqlite db, StreamLog streamLog, ArtifactStore.Artifact existing, Instant now) {
    var audience = audienceForArtifact(db, existing);
    var scope = existing.scope();
    var payload = new LinkedHashMap<String, Object>();
    payload.put("id", existing.id());
    payload.put("scope", scope.wire());
    if (existing.channelId() != null && scope != ArtifactKinds.Scope.COMPANY) {
      payload.put("channel_id", existing.channelId());
    }
    if (existing.threadId() != null
        && (scope == ArtifactKinds.Scope.THREAD || scope == ArtifactKinds.Scope.PERSON)) {
      payload.put("thread_id", existing.threadId());
    }
    return streamLog.append(audience, StreamLog.EventType.ARTIFACT_DELETED, payload, now);
  }

  static long emitUpdated(
      Sqlite db, StreamLog streamLog, ArtifactStore.Artifact updated, Instant now) {
    var audience = audienceForArtifact(db, updated);
    return streamLog.append(
        audience, StreamLog.EventType.ARTIFACT_PUBLISHED, updated.toWire(), now);
  }

  static StreamLog.Audience audienceForArtifact(Sqlite db, ArtifactStore.Artifact existing) {
    if (existing.scope() == ArtifactKinds.Scope.PERSON) {
      return StreamLog.Audience.personOnly(existing.ownerId());
    }
    if (existing.scope() == ArtifactKinds.Scope.COMPANY) {
      return StreamLog.Audience.company();
    }
    if (existing.scope() == ArtifactKinds.Scope.CHANNEL && existing.channelId() != null) {
      return StreamLog.Audience.channel(existing.channelId());
    }
    if (existing.scope() == ArtifactKinds.Scope.THREAD && existing.threadId() != null) {
      return threadAudienceForDelete(db, existing.threadId())
          .orElseGet(() -> StreamLog.Audience.personOnly(existing.ownerId()));
    }
    return StreamLog.Audience.personOnly(existing.ownerId());
  }

  private static Optional<StreamLog.Audience> threadAudienceForPublish(
      Sqlite db, String threadId, String ownerId) {
    return db.queryOne(
        "SELECT t.channel_id, t.visibility FROM threads t"
            + " JOIN channels c ON c.id = t.channel_id AND c.archived_at IS NULL"
            + " JOIN channel_members cm"
            + "   ON cm.channel_id = t.channel_id AND cm.member_id = ?2 AND cm.left_at IS NULL"
            + " WHERE t.id = ?1 AND "
            + MessagingAccess.visible("?2"),
        row -> buildThreadAudience(db, threadId, row.text(0), row.text(1)),
        threadId,
        ownerId);
  }

  private static Optional<StreamLog.Audience> threadAudienceForDelete(Sqlite db, String threadId) {
    return db.queryOne(
        MessagingAccess.THREAD_AUDIENCE_SQL,
        row -> buildThreadAudience(db, threadId, row.text(0), row.text(1)),
        threadId);
  }

  private static StreamLog.Audience buildThreadAudience(
      Sqlite db, String threadId, String chId, String rawVisibility) {
    var vis = ThreadStore.Visibility.of(rawVisibility).orElse(ThreadStore.Visibility.CHANNEL);
    List<String> restricted = null;
    if (vis == ThreadStore.Visibility.RESTRICTED) {
      restricted =
          db.query(
              "SELECT member_id FROM thread_participants WHERE thread_id = ?1",
              r -> r.text(0),
              threadId);
    }
    return StreamLog.Audience.thread(chId, threadId, restricted);
  }
}
