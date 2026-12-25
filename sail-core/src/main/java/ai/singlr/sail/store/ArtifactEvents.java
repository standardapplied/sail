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
      var audience = threadAudience(db, tid).orElseThrow(MessagingNotFoundException::thread);
      return new ResolvedScope(audience.channelId(), tid, audience);
    }
    var optionalThreadId = Strings.isBlank(rawThreadId) ? null : rawThreadId.strip();
    var optionalChannelId = Strings.isBlank(rawChannelId) ? null : rawChannelId.strip();
    if (scope == ArtifactKinds.Scope.CHANNEL) {
      if (optionalChannelId == null) {
        throw new IllegalArgumentException("channel_id is required for channel-scoped artifacts.");
      }
      var exists =
          db.queryOne("SELECT 1 FROM channels WHERE id = ?1", r -> r.integer(0), optionalChannelId)
              .isPresent();
      if (!exists) {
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
    if (resolved.threadId() != null && artifact.scope() != ArtifactKinds.Scope.PERSON) {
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
          resolved.channelId());
    }
    if (resolved.audience() != null) {
      return streamLog.append(
          resolved.audience(), StreamLog.EventType.ARTIFACT_PUBLISHED, artifact.toWire(), now);
    }
    return streamLog.position();
  }

  static long emitDeleted(
      Sqlite db, StreamLog streamLog, ArtifactStore.Artifact existing, Instant now) {
    var audience = audienceForDelete(db, existing);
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

  private static StreamLog.Audience audienceForDelete(Sqlite db, ArtifactStore.Artifact existing) {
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
      return threadAudience(db, existing.threadId())
          .orElseGet(() -> StreamLog.Audience.personOnly(existing.ownerId()));
    }
    return StreamLog.Audience.personOnly(existing.ownerId());
  }

  private static Optional<StreamLog.Audience> threadAudience(Sqlite db, String threadId) {
    return db.queryOne(
        MessagingAccess.THREAD_AUDIENCE_SQL,
        row -> {
          var chId = row.text(0);
          var vis = ThreadStore.Visibility.of(row.text(1)).orElse(ThreadStore.Visibility.CHANNEL);
          List<String> restricted = null;
          if (vis == ThreadStore.Visibility.RESTRICTED) {
            restricted =
                db.query(
                    "SELECT member_id FROM thread_participants WHERE thread_id = ?1",
                    r -> r.text(0),
                    threadId);
          }
          return StreamLog.Audience.thread(chId, threadId, restricted);
        },
        threadId);
  }
}
