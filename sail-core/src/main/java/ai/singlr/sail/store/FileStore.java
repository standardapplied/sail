/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.AccessRefused;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.Refusal;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.identity.Actor;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Optional;
import java.util.Set;

/**
 * Shared project files on SQLite: workspace files (configs, scripts, docs, skills) stored per
 * {@code (project, path)} with content referenced by verified SHA-256 hash in {@link BlobStore}.
 *
 * <p>{@link MaterializedFiles} records the versions of each file this box wrote to disk or
 * published, so whether a copy on disk is this box's output or a person's edit is decided from that
 * record alone ({@link #copyOf}).
 */
public final class FileStore {

  private final Sqlite db;
  private final BlobStore blobs;
  private final MaterializedFiles materialized;

  public FileStore(Sqlite db) {
    this.db = db;
    this.blobs = new BlobStore(db);
    this.materialized = new MaterializedFiles(db);
  }

  public record FileRow(
      String project, String path, String contentHash, long size, int mode, String kind) {

    /** Whether a copy holding {@code contentHash} at {@code mode} is exactly this version. */
    public boolean holds(String contentHash, int mode) {
      return this.contentHash.equals(contentHash) && this.mode == mode;
    }

    public FileRow {
      if (contentHash == null) {
        throw new IllegalStateException("File " + project + "/" + path + " has no content hash.");
      }
      BlobStore.requireHash(contentHash);
      if (size < 0
          || mode < 0
          || mode > 0777
          || (mode & 0400) == 0
          || !("text".equals(kind) || "binary".equals(kind))) {
        throw new IllegalArgumentException(
            "Invalid file metadata for " + project + "/" + path + " (mode must be owner-readable)");
      }
    }
  }

  public BlobStore blobs() {
    return blobs;
  }

  public InputStream open(FileRow row) {
    return blobs.open(row.contentHash());
  }

  /**
   * Stores {@code input} as the file's content. {@link Access} decides first whether the bound
   * actor may share in {@code project} ({@link AccessRefused} when not), so refused bytes are never
   * ingested.
   */
  public void put(String project, String path, InputStream input, int mode) {
    admit(project);
    try (var scope = blobs.retain()) {
      ingest(project, path, input, mode);
    }
  }

  private void ingest(String project, String path, InputStream input, int mode) {
    var hash = blobs.put(input);
    put(new FileRow(project, path, hash, blobs.manifest(hash).size(), mode, kind(blobs, hash)));
  }

  static String kind(BlobStore blobs, String hash) {
    try (var stream = blobs.open(hash)) {
      for (var i = 0; i < 8192; i++) {
        var value = stream.read();
        if (value == -1) break;
        if (value == 0) return "binary";
      }
      return "text";
    } catch (java.io.IOException e) {
      throw new UncheckedIOException(e);
    }
  }

  /** The entity id for a file: its project and relative path. */
  public static String idOf(String project, String path) {
    return project + "/" + path;
  }

  /**
   * Stores or replaces a file's content and records the version as one this box published and is
   * about to materialize.
   */
  public void put(FileRow row) {
    db.transaction(
        () -> {
          admit(row.project());
          writeRow(row);
          materialized.writing(idOf(row.project(), row.path()), row.contentHash(), row.mode());
        });
  }

  /** Deletes a file; a no-op if it is already absent. */
  public boolean delete(String project, String path) {
    return db.transaction(
        () -> {
          var id = idOf(project, path);
          var row = findRow(id).orElse(null);
          if (row == null) {
            return false;
          }
          admit(project);
          db.execute("DELETE FROM project_files WHERE id = ?", id);
          return true;
        });
  }

  /** Moves every shared file from project {@code old} to {@code renamed}. Idempotent. */
  public void reproject(String old, String renamed) {
    if (old.equals(renamed)) {
      return;
    }
    db.transaction(
        () -> {
          materialized.rename(old, renamed);
          for (var file : list(old)) {
            delete(old, file.path());
            put(
                new FileRow(
                    renamed,
                    file.path(),
                    file.contentHash(),
                    file.size(),
                    file.mode(),
                    file.kind()));
          }
        });
  }

  public Optional<FileRow> find(String project, String path) {
    return findRow(idOf(project, path));
  }

  /** Every current file of a project, ordered by path. */
  public List<FileRow> list(String project) {
    return db.query(
        "SELECT project, path, content_hash, size, mode, kind FROM project_files WHERE project = ? ORDER BY path",
        FileStore::mapRow,
        project);
  }

  public Set<String> liveContentHashes() {
    var hashes =
        new LinkedHashSet<>(db.query("SELECT content_hash FROM project_files", row -> row.text(0)));
    hashes.remove(null);
    return hashes;
  }

  /** Every file id held or materialized for {@code project}. */
  public List<String> idsForProject(String project) {
    return db.query(
        "SELECT id FROM project_files WHERE project = ?"
            + " UNION SELECT id FROM materialized_files WHERE id LIKE ? ESCAPE '\\' ORDER BY id",
        row -> row.text(0),
        project,
        project + "/%");
  }

  /** Projects this box holds files for. */
  public LinkedHashSet<String> projectsWithFiles() {
    return new LinkedHashSet<>(
        db.query(
            "SELECT DISTINCT project FROM project_files ORDER BY project", row -> row.text(0)));
  }

  public void recordWriting(String id, String contentHash, int mode) {
    materialized.writing(id, contentHash, mode);
  }

  public void recordMaterialized(String id, String contentHash, int mode) {
    materialized.wrote(id, contentHash, mode);
  }

  public void recordUndecided(String id, String contentHash, int mode) {
    materialized.recordUndecided(id, contentHash, mode);
  }

  public MaterializedFiles.Copy copyOf(String id, String contentHash, int mode) {
    return materialized.copyOf(id, contentHash, mode);
  }

  public boolean recordedMaterialization(String id) {
    return materialized.recorded(id);
  }

  public void forgetMaterialized(String id) {
    materialized.forget(id);
  }

  public void eraseRow(String id) {
    db.execute("DELETE FROM project_files WHERE id = ?", id);
    materialized.forget(id);
  }

  private void admit(String project) {
    var creator =
        new ProjectStore(db)
            .findByName(project)
            .map(ProjectStore.ProjectRow::createdBy)
            .orElse(null);
    var decision =
        Access.decide(Actor.current(), Action.SHARE, Resources.project(project, creator));
    switch (decision) {
      case Decision.Allowed _ -> {}
      case Decision.Refused refused -> throw new AccessRefused(refused.refusal());
      case Decision.NotFound _ ->
          throw new AccessRefused(
              new Refusal(
                  Refusal.Kind.OUT_OF_SCOPE,
                  "Project '" + project + "' was not found.",
                  Remedy.of(
                      "Ask an admin on main for the project: ",
                      Remedy.sail("fde grant", "<handle>", "<project>"),
                      ".")));
    }
  }

  private void writeRow(FileRow row) {
    blobs.requireHeld(row.contentHash());
    if (blobs.manifest(row.contentHash()).size() != row.size()) {
      throw new IllegalArgumentException("File size does not match blob " + row.contentHash());
    }
    db.execute(
        "INSERT INTO project_files (id, project, path, content_hash, size, mode, kind, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
            + " ON CONFLICT(id) DO UPDATE SET content_hash = excluded.content_hash, size = excluded.size, mode = excluded.mode, kind = excluded.kind, updated_at = excluded.updated_at",
        idOf(row.project(), row.path()),
        row.project(),
        row.path(),
        row.contentHash(),
        row.size(),
        row.mode(),
        row.kind(),
        DateTimeUtils.now());
  }

  private Optional<FileRow> findRow(String id) {
    return db.queryOne(
        "SELECT project, path, content_hash, size, mode, kind FROM project_files WHERE id = ?",
        FileStore::mapRow,
        id);
  }

  private static FileRow mapRow(Sqlite.Row row) {
    return new FileRow(
        row.text(0), row.text(1), row.text(2), row.integer(3), (int) row.integer(4), row.text(5));
  }
}
