/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.store.Sqlite;
import java.util.HashSet;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Lightweight thread-nesting and per-thread Cloak override store over Sail's real {@code threads}
 * table. Keeps {@link ai.singlr.sail.store.SchemaManager} untouched during the spike by lazily
 * adding nullable columns on demand.
 */
public final class ThreadHierarchy {

  /** Hard invariant: agents cannot spawn deeper than depth 2 (root=0, child=1, grandchild=2). */
  public static final int MAX_SPAWN_DEPTH = 2;

  public record Link(
      String threadId, String parentThreadId, int spawnDepth, Boolean cloakOverride) {}

  private final Sqlite db;

  public ThreadHierarchy(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
  }

  /**
   * Idempotently ensures {@code parent_thread_id}, {@code spawn_depth}, and {@code cloak_override}.
   */
  public void ensureColumns() {
    db.transaction(
        () -> {
          var existing = new HashSet<>(db.query("PRAGMA table_info(threads)", row -> row.text(1)));
          if (!existing.contains("parent_thread_id")) {
            db.execute(
                "ALTER TABLE threads ADD COLUMN parent_thread_id TEXT REFERENCES threads(id)");
            db.execute(
                "CREATE INDEX IF NOT EXISTS idx_threads_parent ON threads(parent_thread_id)");
          }
          if (!existing.contains("spawn_depth")) {
            db.execute("ALTER TABLE threads ADD COLUMN spawn_depth INTEGER NOT NULL DEFAULT 0");
          }
          if (!existing.contains("cloak_override")) {
            db.execute("ALTER TABLE threads ADD COLUMN cloak_override INTEGER");
          }
        });
  }

  /** Links a newly created child thread to its parent, enforcing {@link #MAX_SPAWN_DEPTH}. */
  public Link linkChild(String childThreadId, String parentThreadId) {
    Objects.requireNonNull(childThreadId, "childThreadId");
    Objects.requireNonNull(parentThreadId, "parentThreadId");
    return db.transaction(
        () -> {
          var parent =
              linkOfInternal(parentThreadId)
                  .orElseThrow(
                      () ->
                          new IllegalArgumentException("Unknown parent thread: " + parentThreadId));
          var nextDepth = parent.spawnDepth() + 1;
          if (nextDepth > MAX_SPAWN_DEPTH) {
            throw new IllegalStateException(
                "Maximum spawn depth ("
                    + MAX_SPAWN_DEPTH
                    + ") exceeded for parent "
                    + parentThreadId);
          }
          db.execute(
              "UPDATE threads SET parent_thread_id = ?1, spawn_depth = ?2 WHERE id = ?3",
              parentThreadId,
              nextDepth,
              childThreadId);
          return new Link(childThreadId, parentThreadId, nextDepth, null);
        });
  }

  public Optional<Link> linkOf(String threadId) {
    Objects.requireNonNull(threadId, "threadId");
    return db.read(() -> linkOfInternal(threadId));
  }

  public List<String> childrenOf(String parentThreadId) {
    Objects.requireNonNull(parentThreadId, "parentThreadId");
    return db.read(
        () ->
            db.query(
                "SELECT id FROM threads WHERE parent_thread_id = ?1 ORDER BY created_at ASC",
                row -> row.text(0),
                parentThreadId));
  }

  /** Sets a per-thread Cloak override ({@code null} inherits agent/company default). */
  public void setCloakOverride(String threadId, Boolean cloakOverride) {
    Objects.requireNonNull(threadId, "threadId");
    db.transaction(
        () ->
            db.execute(
                "UPDATE threads SET cloak_override = ?1 WHERE id = ?2",
                cloakOverride == null ? null : (cloakOverride ? 1 : 0),
                threadId));
  }

  /**
   * Ensures {@code thread_agents} and {@code threads.agent} are wired so {@code TurnStore.claim}
   * succeeds.
   */
  public long ensureThreadAgent(String threadId, String agent, long joinedAtMillis) {
    Objects.requireNonNull(threadId, "threadId");
    Objects.requireNonNull(agent, "agent");
    return db.transaction(
        () -> {
          db.execute(
              "INSERT OR IGNORE INTO thread_agents (thread_id, agent, handed, joined_at)"
                  + " VALUES (?1, ?2, 0, ?3)",
              threadId,
              agent,
              joinedAtMillis);
          db.execute(
              "UPDATE threads SET agent = COALESCE(agent, ?1) WHERE id = ?2", agent, threadId);
          return db.queryOne(
                  "SELECT handed FROM thread_agents WHERE thread_id = ?1 AND agent = ?2",
                  row -> row.integer(0),
                  threadId,
                  agent)
              .orElse(0L);
        });
  }

  /** Resolves effective Cloak setting: Thread override > Agent mode > Company default. */
  public static boolean effectiveCloak(
      boolean companyDefault, RuntimeKind.CloakMode agentMode, Boolean threadOverride) {
    if (threadOverride != null) {
      return threadOverride;
    }
    return switch (agentMode) {
      case ON -> true;
      case OFF -> false;
      case INHERIT -> companyDefault;
    };
  }

  private Optional<Link> linkOfInternal(String threadId) {
    return db.queryOne(
        "SELECT id, parent_thread_id, spawn_depth, cloak_override FROM threads WHERE id = ?1",
        row ->
            new Link(
                row.text(0),
                row.text(1),
                (int) row.integer(2),
                row.isNull(3) ? null : row.integer(3) != 0),
        threadId);
  }
}
