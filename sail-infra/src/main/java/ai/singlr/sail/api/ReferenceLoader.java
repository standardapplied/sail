/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.store.ArtifactKinds;
import ai.singlr.sail.store.BlobStore;
import ai.singlr.sail.store.Sqlite;
import java.io.IOException;
import java.util.List;
import java.util.Objects;

/**
 * Visibility-enforced SQLite and {@link BlobStore} lookups backing {@link ReferenceExpander}. Every
 * query runs inside short read transactions and enforces active channel membership ({@code left_at
 * IS NULL}), acting-principal intersection, and R3 channel confinement.
 */
final class ReferenceLoader {

  private static final int MAX_THREAD_MESSAGES = 40;
  private static final int MAX_BLOB_READ_BYTES = ReferenceText.MAX_BYTES_PER_REF * 2;

  record ThreadContext(
      String channelId,
      String ownerId,
      boolean ownerOnlyDirect,
      boolean crossChannelScope,
      boolean privateOwnerOnly) {}

  record ArtifactRow(
      String id,
      String title,
      ArtifactKinds.Kind kind,
      String mimeType,
      String filename,
      String contentHash,
      long sizeBytes,
      ArtifactKinds.Scope scope,
      String channelId,
      String workspacePath) {}

  record TargetThread(String id, String channelId, String title, List<String> lines) {}

  record SkillRow(String id, String slug, String name, String description, String bodyMd) {}

  private static final String THREAD_CONTEXT_SQL =
      """
      SELECT t.channel_id, t.owner_id, t.visibility, t.direct, t.cross_channel_scope,
             (SELECT COUNT(*) FROM thread_participants p WHERE p.thread_id = t.id),
             EXISTS (
                 SELECT 1 FROM thread_participants p
                 WHERE p.thread_id = t.id AND p.member_id = t.owner_id),
             EXISTS (
                 SELECT 1 FROM fdes f
                 JOIN channel_members cm
                   ON cm.channel_id = t.channel_id AND cm.member_id = f.id AND cm.left_at IS NULL
                 WHERE f.id = t.owner_id AND f.status = 'active')
      FROM threads t
      WHERE t.id = ?1""";

  private static final String VISIBLE_THREAD_SQL =
      """
      SELECT t.id, t.channel_id, t.title
      FROM threads t
      JOIN fdes f ON f.id = ?2 AND f.status = 'active'
      JOIN channel_members cm
        ON cm.channel_id = t.channel_id AND cm.member_id = ?2 AND cm.left_at IS NULL
      WHERE t.id = ?1
        AND (t.visibility = 'channel' OR EXISTS (
            SELECT 1 FROM thread_participants tp
            WHERE tp.thread_id = t.id AND tp.member_id = ?2))""";

  private static final String THREAD_RECENT_TEXT_SQL =
      """
      SELECT COALESCE(f.handle, r.slug, m.author_id),
             COALESCE(NULLIF(f.display_name, ''), f.handle, NULLIF(r.name, ''), r.slug, m.author_id),
             m.text
      FROM messages m
      LEFT JOIN fdes f ON f.id = m.author_id
      LEFT JOIN routines r ON r.id = m.author_id
      WHERE m.thread_id = ?1 AND m.kind = 'text' AND m.text IS NOT NULL
      ORDER BY m.seq DESC
      LIMIT ?2""";

  private static final String VISIBLE_ARTIFACT_SQL =
      """
      SELECT a.id, a.title, a.kind, a.mime_type, a.filename, a.content_hash, a.size_bytes,
             a.scope, a.channel_id, a.workspace_path
      FROM artifacts a
      JOIN fdes viewer ON viewer.id = ?2 AND viewer.status = 'active'
      WHERE a.id = ?1
        AND (a.scope = 'company'
             OR (a.scope = 'person' AND a.owner_id = ?2)
             OR (a.scope = 'channel' AND EXISTS (
                 SELECT 1 FROM channel_members cm
                 WHERE cm.channel_id = a.channel_id
                   AND cm.member_id = ?2
                   AND cm.left_at IS NULL))
             OR (a.scope = 'thread' AND EXISTS (
                 SELECT 1 FROM threads t
                 JOIN channel_members cm
                   ON cm.channel_id = t.channel_id
                  AND cm.member_id = ?2
                  AND cm.left_at IS NULL
                 WHERE t.id = a.thread_id
                   AND (a.channel_id IS NULL OR a.channel_id = t.channel_id)
                   AND (t.visibility = 'channel' OR EXISTS (
                       SELECT 1 FROM thread_participants tp
                       WHERE tp.thread_id = t.id AND tp.member_id = ?2)))))""";

  private static final String PERSONAL_SKILL_BY_ID_SQL =
      "SELECT id, slug, name, description, content_md"
          + " FROM skills WHERE scope = 'person' AND person_id = ?1 AND id = ?2";

  private static final String PERSONAL_SKILL_BY_SLUG_SQL =
      "SELECT id, slug, name, description, content_md"
          + " FROM skills WHERE scope = 'person' AND person_id = ?1 AND slug = ?2";

  private static final String COMPANY_SKILL_BY_ID_SQL =
      "SELECT id, slug, name, description, content_md"
          + " FROM skills WHERE scope = 'company' AND id = ?1";

  private static final String COMPANY_SKILL_BY_SLUG_SQL =
      "SELECT id, slug, name, description, content_md"
          + " FROM skills WHERE scope = 'company' AND slug = ?1";

  private final Sqlite db;
  private final BlobStore blobs;

  ReferenceLoader(Sqlite db, BlobStore blobs) {
    this.db = Objects.requireNonNull(db, "db");
    this.blobs = blobs != null ? blobs : new BlobStore(db);
  }

  ThreadContext loadContext(String threadId) {
    return db.read(
            () ->
                db.queryOne(
                    THREAD_CONTEXT_SQL,
                    row -> {
                      var restricted = "restricted".equals(row.text(2));
                      var ownerOnlyDirect = "owner".equals(row.text(3));
                      var crossChannel = row.integer(4) != 0;
                      var privateOwnerOnly =
                          restricted
                              && ownerOnlyDirect
                              && row.integer(5) == 1L
                              && row.integer(6) != 0
                              && row.integer(7) != 0;
                      return new ThreadContext(
                          row.text(0),
                          row.text(1),
                          ownerOnlyDirect,
                          crossChannel,
                          privateOwnerOnly);
                    },
                    threadId))
        .orElse(null);
  }

  ArtifactRow loadVisibleArtifact(
      String artifactId,
      ThreadContext ctx,
      String authorId,
      boolean crossChannelAllowed,
      boolean personalAllowed) {
    var row =
        db.read(
            () -> {
              var forAuthor = findVisibleArtifactInTx(artifactId, authorId);
              if (forAuthor == null) {
                return null;
              }
              if (!authorId.equals(ctx.ownerId())
                  && findVisibleArtifactInTx(artifactId, ctx.ownerId()) == null) {
                return null;
              }
              return forAuthor;
            });
    if (row == null) {
      return null;
    }
    if (row.scope() == ArtifactKinds.Scope.PERSON && !personalAllowed) {
      return null;
    }
    if ((row.scope() == ArtifactKinds.Scope.CHANNEL || row.scope() == ArtifactKinds.Scope.THREAD)
        && !crossChannelAllowed
        && !ctx.channelId().equals(row.channelId())) {
      return null;
    }
    return row;
  }

  ReferenceText.Clipped readBoundedBlobText(ArtifactRow row, int budget) {
    try (var ignored = blobs.retain()) {
      var total = row.sizeBytes();
      if (total <= MAX_BLOB_READ_BYTES) {
        try (var in = blobs.open(row.contentHash())) {
          var text = ReferenceBytes.decodeUtf8Text(in.readNBytes(MAX_BLOB_READ_BYTES));
          return text == null
              ? new ReferenceText.Clipped(officeSummary(row), false)
              : ReferenceText.clip(text, budget, ReferenceText.MAX_LINES_PER_REF);
        }
      }
      var notice =
          "\n... [truncated: "
              + total
              + " bytes total; inspect artifact directly for full content] ...\n";
      var effectiveCap = Math.min(budget, ReferenceText.MAX_BYTES_PER_REF);
      var payloadBudget =
          Math.max(
              0, effectiveCap - notice.getBytes(java.nio.charset.StandardCharsets.UTF_8).length);
      if (payloadBudget < 32) {
        return new ReferenceText.Clipped("", true);
      }
      var headCap = (payloadBudget * 60) / 100;
      var tailCap = payloadBudget - headCap;
      byte[] headBytes;
      byte[] tailBytes;
      try (var head = blobs.openRange(row.contentHash(), 0L, headCap)) {
        headBytes = head.readNBytes(headCap);
      }
      try (var tail = blobs.openRange(row.contentHash(), Math.max(0L, total - tailCap), tailCap)) {
        tailBytes = tail.readNBytes(tailCap);
      }
      var headText = ReferenceBytes.decodeUtf8HeadSlice(headBytes);
      var tailText = ReferenceBytes.decodeUtf8TailSlice(tailBytes);
      if (headText == null || tailText == null) {
        return new ReferenceText.Clipped(officeSummary(row), false);
      }
      return new ReferenceText.Clipped(
          ReferenceText.joinHeadTailCappedLines(
              headText, notice, tailText, ReferenceText.MAX_LINES_PER_REF),
          true);
    } catch (IllegalStateException | IllegalArgumentException | IOException missing) {
      return null;
    }
  }

  TargetThread loadVisibleThread(
      String targetId,
      ThreadContext ctx,
      String authorId,
      boolean crossChannelAllowed,
      boolean loadMessages) {
    return db.read(
        () -> {
          var forAuthor =
              db.queryOne(
                      VISIBLE_THREAD_SQL,
                      r -> new String[] {r.text(0), r.text(1), r.text(2)},
                      targetId,
                      authorId)
                  .orElse(null);
          if (forAuthor == null) {
            return null;
          }
          if (!authorId.equals(ctx.ownerId())
              && db.queryOne(VISIBLE_THREAD_SQL, r -> r.text(0), targetId, ctx.ownerId())
                  .isEmpty()) {
            return null;
          }
          if (!crossChannelAllowed && !ctx.channelId().equals(forAuthor[1])) {
            return null;
          }
          var recent =
              loadMessages
                  ? db.query(
                          THREAD_RECENT_TEXT_SQL,
                          r -> "@" + r.text(0) + " (" + r.text(1) + "): " + r.text(2),
                          targetId,
                          MAX_THREAD_MESSAGES)
                      .reversed()
                  : List.<String>of();
          return new TargetThread(forAuthor[0], forAuthor[1], forAuthor[2], recent);
        });
  }

  SkillRow loadVisibleSkill(String skillId, String ownerId, boolean personalAllowed) {
    return db.read(
        () -> {
          if (personalAllowed) {
            var personal =
                db.queryOne(PERSONAL_SKILL_BY_ID_SQL, ReferenceLoader::mapSkill, ownerId, skillId)
                    .or(
                        () ->
                            db.queryOne(
                                PERSONAL_SKILL_BY_SLUG_SQL,
                                ReferenceLoader::mapSkill,
                                ownerId,
                                skillId));
            if (personal.isPresent()) {
              return personal.get();
            }
          }
          return db.queryOne(COMPANY_SKILL_BY_ID_SQL, ReferenceLoader::mapSkill, skillId)
              .or(() -> db.queryOne(COMPANY_SKILL_BY_SLUG_SQL, ReferenceLoader::mapSkill, skillId))
              .orElse(null);
        });
  }

  static String officeSummary(ArtifactRow row) {
    var sb = new StringBuilder(128);
    sb.append("Artifact '")
        .append(row.title())
        .append("' (filename: ")
        .append(row.filename())
        .append(", kind: ")
        .append(row.kind().wire())
        .append(", mime: ")
        .append(row.mimeType())
        .append(", size: ")
        .append(row.sizeBytes())
        .append(" bytes");
    if (!Strings.isBlank(row.workspacePath())) {
      sb.append(", workspace_path: ").append(row.workspacePath());
    }
    sb.append(").");
    if (row.kind() == ArtifactKinds.Kind.SHEET
        || row.kind() == ArtifactKinds.Kind.SLIDES
        || row.kind() == ArtifactKinds.Kind.PDF
        || row.kind() == ArtifactKinds.Kind.DOC) {
      sb.append(" Run sail-office inspect if full content is needed.");
    }
    return sb.toString();
  }

  private ArtifactRow findVisibleArtifactInTx(String artifactId, String personId) {
    return db.queryOne(
            VISIBLE_ARTIFACT_SQL,
            r ->
                new ArtifactRow(
                    r.text(0),
                    r.text(1),
                    ArtifactKinds.Kind.parse(r.text(2)),
                    r.text(3),
                    r.text(4),
                    r.text(5),
                    r.integer(6),
                    ArtifactKinds.Scope.parse(r.text(7)),
                    r.text(8),
                    r.text(9)),
            artifactId,
            personId)
        .orElse(null);
  }

  private static SkillRow mapSkill(Sqlite.Row r) {
    return new SkillRow(r.text(0), r.text(1), r.text(2), r.text(3), r.text(4));
  }
}
