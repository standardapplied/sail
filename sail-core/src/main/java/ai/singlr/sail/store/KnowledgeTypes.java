/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Strings;
import java.time.Instant;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;

/** Immutable wire and domain types for {@link KnowledgeStore}. */
public final class KnowledgeTypes {

  private KnowledgeTypes() {}

  /** Metadata for one Sail Knowledge file (active or soft-deleted in trash). */
  public record KnowledgeFile(
      String id,
      KnowledgePath.Scope scope,
      String channelId,
      String ownerId,
      String path,
      String contentHash,
      long sizeBytes,
      int lineCount,
      int revision,
      boolean isProtected,
      String createdBy,
      String createdByName,
      Instant createdAt,
      String updatedBy,
      String updatedByName,
      Instant updatedAt,
      Instant deletedAt) {

    public boolean effectiveProtected() {
      return isProtected || KnowledgePath.isReservedProtected(path);
    }

    public Map<String, Object> toWire() {
      var map = new LinkedHashMap<String, Object>();
      map.put("id", id);
      map.put("scope", scope.wire());
      if (scope == KnowledgePath.Scope.CHANNEL && !Strings.isBlank(channelId)) {
        map.put("channel_id", channelId);
      }
      if (scope == KnowledgePath.Scope.PERSON && !Strings.isBlank(ownerId)) {
        map.put("owner_id", ownerId);
      }
      map.put("path", path);
      map.put("size_bytes", sizeBytes);
      map.put("line_count", lineCount);
      map.put("revision", revision);
      map.put("protected", effectiveProtected());
      map.put("created_by", createdBy);
      if (!Strings.isBlank(createdByName)) {
        map.put("created_by_name", createdByName);
      }
      map.put("created_at", DateTimeUtils.format(createdAt));
      map.put("updated_by", updatedBy);
      if (!Strings.isBlank(updatedByName)) {
        map.put("updated_by_name", updatedByName);
      }
      map.put("updated_at", DateTimeUtils.format(updatedAt));
      if (deletedAt != null) {
        map.put("deleted_at", DateTimeUtils.format(deletedAt));
      }
      return map;
    }
  }

  /** One historical revision of a knowledge file. */
  public record Revision(
      String fileId,
      int revision,
      String contentHash,
      long sizeBytes,
      int lineCount,
      String authorId,
      String authorName,
      String authorKind,
      String summary,
      Instant createdAt) {

    public Revision(
        String fileId,
        int revision,
        String contentHash,
        long sizeBytes,
        int lineCount,
        String authorId,
        String authorName,
        String summary,
        Instant createdAt) {
      this(
          fileId,
          revision,
          contentHash,
          sizeBytes,
          lineCount,
          authorId,
          authorName,
          "person",
          summary,
          createdAt);
    }

    public Map<String, Object> toWire() {
      var map = new LinkedHashMap<String, Object>();
      map.put("revision", revision);
      map.put("size_bytes", sizeBytes);
      map.put("line_count", lineCount);
      map.put("author_id", authorId);
      if (!Strings.isBlank(authorName)) {
        map.put("author_name", authorName);
      }
      map.put("author_kind", Strings.isBlank(authorKind) ? "person" : authorKind);
      map.put("summary", summary == null ? "" : summary);
      map.put("created_at", DateTimeUtils.format(createdAt));
      return map;
    }
  }

  /**
   * File metadata paired with its bounded UTF-8 text slice (or exact raw content when {@code raw}).
   */
  public record ReadResult(
      KnowledgeFile file,
      String content,
      int startLine,
      int endLine,
      int totalLines,
      boolean truncated,
      boolean raw) {

    public ReadResult(
        KnowledgeFile file,
        String content,
        int startLine,
        int endLine,
        int totalLines,
        boolean truncated) {
      this(file, content, startLine, endLine, totalLines, truncated, false);
    }

    public Map<String, Object> toWire() {
      var map = new LinkedHashMap<String, Object>();
      map.put("file", file.toWire());
      map.put("content", content);
      if (raw) {
        map.put("raw", true);
      }
      map.put("start_line", startLine);
      map.put("end_line", endLine);
      map.put("total_lines", totalLines);
      map.put("truncated", truncated);
      return map;
    }
  }

  /** One immediate subfolder entry returned by {@code GET /v1/knowledge?depth=1} (AA3). */
  public record FolderSummary(String path, int fileCount, boolean isProtected) {

    public Map<String, Object> toWire() {
      var map = new LinkedHashMap<String, Object>();
      map.put("path", path);
      map.put("file_count", fileCount);
      if (isProtected) {
        map.put("protected", true);
      }
      return map;
    }
  }

  /**
   * One-level folder view returning immediate subfolders and keyset-paged immediate files (AA3).
   */
  public record FolderListing(
      List<FolderSummary> folders,
      boolean foldersTruncated,
      List<KnowledgeFile> files,
      Optional<String> nextCursor) {
    public FolderListing {
      folders = List.copyOf(folders);
      files = List.copyOf(files);
    }

    public Map<String, Object> toWire() {
      var map = new LinkedHashMap<String, Object>();
      map.put("folders", folders.stream().map(FolderSummary::toWire).toList());
      if (foldersTruncated) {
        map.put("folders_truncated", true);
      }
      map.put("files", files.stream().map(KnowledgeFile::toWire).toList());
      nextCursor.ifPresent(c -> map.put("next_cursor", c));
      return map;
    }
  }

  /** Active knowledge file counts per scope visible to the caller (AA5). */
  public record ScopeCounts(int company, int person, Map<String, Integer> channels) {
    public ScopeCounts {
      channels = Collections.unmodifiableMap(new LinkedHashMap<>(channels));
    }

    public Map<String, Object> toWire() {
      var map = new LinkedHashMap<String, Object>();
      map.put("company", company);
      map.put("person", person);
      map.put("channels", channels);
      return map;
    }
  }

  /** Caller identity and optional agent scope restrictions for read/search/grep operations. */
  public record AccessContext(
      String personId, boolean allowPersonScope, Set<String> restrictedChannels) {

    public static AccessContext forPerson(String personId) {
      return new AccessContext(personId, true, null);
    }

    public static AccessContext forCompanyAgent(
        String actingPersonId, Set<String> allowedChannels) {
      return new AccessContext(
          actingPersonId, false, allowedChannels == null ? Set.of() : Set.copyOf(allowedChannels));
    }
  }

  /** Filter parameters for {@link KnowledgeStore#list}. */
  public record ListFilter(
      KnowledgePath.Scope scope,
      String channelId,
      String prefix,
      String glob,
      String query,
      boolean includeDeleted,
      int limit,
      String cursor) {}

  /** Paged listing of knowledge files. */
  public record ListPage(List<KnowledgeFile> files, Optional<String> nextCursor) {
    public ListPage {
      files = List.copyOf(files);
    }
  }

  /** Input for creating or updating a knowledge file with optimistic revision CAS. */
  public record WriteRequest(
      KnowledgePath.Scope scope,
      String channelId,
      String ownerId,
      String path,
      int expectedRevision,
      String content,
      String oldText,
      String newText,
      String summary,
      Boolean protectedFlag,
      String actorId,
      boolean mayModifyProtected,
      boolean merge) {}

  /** Outcome of a create or update operation. */
  public record WriteResult(KnowledgeFile file, boolean created, boolean merged, long seq) {}

  /** Input for atomic concurrent-safe append (by path or by immutable {@code fileId}). */
  public record AppendRequest(
      KnowledgePath.Scope scope,
      String channelId,
      String ownerId,
      String path,
      String text,
      List<List<String>> rows,
      String idColumn,
      boolean createIfMissing,
      String summary,
      String actorId,
      boolean mayModifyProtected,
      String fileId) {

    public AppendRequest(
        KnowledgePath.Scope scope,
        String channelId,
        String ownerId,
        String path,
        String text,
        List<List<String>> rows,
        String idColumn,
        boolean createIfMissing,
        String summary,
        String actorId,
        boolean mayModifyProtected) {
      this(
          scope,
          channelId,
          ownerId,
          path,
          text,
          rows,
          idColumn,
          createIfMissing,
          summary,
          actorId,
          mayModifyProtected,
          null);
    }

    public static AppendRequest byId(
        String fileId,
        String text,
        List<List<String>> rows,
        String idColumn,
        String summary,
        String actorId,
        boolean mayModifyProtected) {
      return new AppendRequest(
          null,
          "",
          "",
          null,
          text,
          rows,
          idColumn,
          false,
          summary,
          actorId,
          mayModifyProtected,
          fileId);
    }
  }

  /** Outcome of an atomic append operation. */
  public record AppendOutcome(
      KnowledgeFile file, boolean created, int appendedLines, int skippedDuplicates, long seq) {}

  /** Parameters for bounded grep across visible knowledge files. */
  public record GrepRequest(
      String pattern,
      KnowledgePath.Scope scope,
      String channelId,
      String glob,
      boolean regex,
      int contextLines,
      int limit) {}

  /** One line hit returned by knowledge grep. */
  public record GrepMatch(
      String fileId,
      KnowledgePath.Scope scope,
      String channelId,
      String path,
      int revision,
      int line,
      String text,
      List<String> before,
      List<String> after) {

    public Map<String, Object> toWire() {
      var map = new LinkedHashMap<String, Object>();
      map.put("file_id", fileId);
      map.put("scope", scope.wire());
      if (scope == KnowledgePath.Scope.CHANNEL && !Strings.isBlank(channelId)) {
        map.put("channel_id", channelId);
      }
      map.put("path", path);
      map.put("revision", revision);
      map.put("line", line);
      map.put("text", text);
      map.put("before", before);
      map.put("after", after);
      return map;
    }
  }

  /** Bounded grep result across visible knowledge files. */
  public record GrepResult(List<GrepMatch> matches, boolean truncated) {
    public GrepResult {
      matches = List.copyOf(matches);
    }
  }

  /** Thrown when an optimistic {@code expected_revision} check fails (HTTP {@code 409}). */
  public static final class RevisionConflictException extends MessagingConflictException {
    private static final long serialVersionUID = 1L;
    private final int currentRevision;
    private final String updatedBy;
    private final String updatedByName;
    private final Instant updatedAt;

    public RevisionConflictException(
        String message,
        int currentRevision,
        String updatedBy,
        String updatedByName,
        Instant updatedAt) {
      super(message);
      this.currentRevision = currentRevision;
      this.updatedBy = updatedBy;
      this.updatedByName = updatedByName;
      this.updatedAt = updatedAt;
    }

    public int currentRevision() {
      return currentRevision;
    }

    public String updatedBy() {
      return updatedBy;
    }

    public String updatedByName() {
      return updatedByName;
    }

    public Instant updatedAt() {
      return updatedAt;
    }
  }
}
