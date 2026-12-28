/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.time.InstantSource;
import java.util.List;
import java.util.Optional;

/**
 * Durable, versioned, visibility-enforced store for Sail Knowledge & Shared Memory across {@code
 * company}, {@code channel}, and {@code person} scopes.
 */
public final class KnowledgeStore {

  public static final int MAX_REVISIONS_PER_FILE = 50;
  public static final int MAX_SUMMARY_CHARS = 240;

  private final KnowledgeQueries queries;
  private final KnowledgeMutations mutations;

  public KnowledgeStore(Sqlite db, BlobStore blobs, StreamLog streamLog, InstantSource clock) {
    this.queries = new KnowledgeQueries(db, blobs);
    this.mutations = new KnowledgeMutations(db, blobs, streamLog, clock, queries);
  }

  public KnowledgeTypes.ListPage list(
      KnowledgeTypes.AccessContext access, KnowledgeTypes.ListFilter filter) {
    return queries.list(access, filter);
  }

  public KnowledgeTypes.GrepResult grep(
      KnowledgeTypes.AccessContext access, KnowledgeTypes.GrepRequest req) {
    return queries.grep(access, req);
  }

  public Optional<KnowledgeTypes.KnowledgeFile> findById(
      KnowledgeTypes.AccessContext access, String id, boolean includeDeleted) {
    return queries.findByIdVisible(access, id, includeDeleted);
  }

  public Optional<KnowledgeTypes.KnowledgeFile> findByPath(
      KnowledgeTypes.AccessContext access,
      KnowledgePath.Scope scope,
      String channelId,
      String path) {
    return queries.findActiveByPathVisible(access, scope, channelId, path);
  }

  public Optional<KnowledgeTypes.ReadResult> readById(
      KnowledgeTypes.AccessContext access,
      String id,
      int startLine,
      int lineCount,
      int maxChars,
      boolean includeDeleted) {
    return queries.readById(access, id, startLine, lineCount, maxChars, includeDeleted);
  }

  public Optional<KnowledgeTypes.ReadResult> readByIdRaw(
      KnowledgeTypes.AccessContext access, String id, boolean includeDeleted) {
    return queries.readByIdRaw(access, id, includeDeleted);
  }

  public Optional<KnowledgeTypes.ReadResult> readByPath(
      KnowledgeTypes.AccessContext access,
      KnowledgePath.Scope scope,
      String channelId,
      String path,
      int startLine,
      int lineCount,
      int maxChars) {
    return queries.readByPath(access, scope, channelId, path, startLine, lineCount, maxChars);
  }

  public Optional<KnowledgeTypes.ReadResult> readByPathRaw(
      KnowledgeTypes.AccessContext access,
      KnowledgePath.Scope scope,
      String channelId,
      String path) {
    return queries.readByPathRaw(access, scope, channelId, path);
  }

  public List<KnowledgeTypes.Revision> revisions(String fileId) {
    return queries.revisions(fileId);
  }

  public Optional<String> readRevisionContent(String fileId, int revision) {
    return queries.readRevisionContent(fileId, revision);
  }

  public KnowledgeTypes.WriteResult write(KnowledgeTypes.WriteRequest req) {
    return mutations.write(req);
  }

  public KnowledgeTypes.AppendOutcome append(KnowledgeTypes.AppendRequest req) {
    return mutations.append(req);
  }

  public KnowledgeTypes.WriteResult updateMeta(
      String id,
      String newPath,
      Boolean protectedFlag,
      Integer expectedRevision,
      String actorId,
      boolean mayModifyProtected) {
    return mutations.updateMeta(
        id, newPath, protectedFlag, expectedRevision, actorId, mayModifyProtected);
  }

  public KnowledgeTypes.WriteResult softDelete(
      String id, Integer expectedRevision, String actorId, boolean mayModifyProtected) {
    return mutations.softDelete(id, expectedRevision, actorId, mayModifyProtected);
  }

  public KnowledgeTypes.WriteResult restore(
      String id, Integer targetRevision, String actorId, boolean mayModifyProtected) {
    return restore(id, targetRevision, null, actorId, mayModifyProtected);
  }

  public KnowledgeTypes.WriteResult restore(
      String id,
      Integer targetRevision,
      Integer expectedRevision,
      String actorId,
      boolean mayModifyProtected) {
    return mutations.restore(id, targetRevision, expectedRevision, actorId, mayModifyProtected);
  }

  public int purgeTrashedOlderThanDays(int retentionDays) {
    return mutations.purgeTrashedOlderThanDays(retentionDays);
  }
}
