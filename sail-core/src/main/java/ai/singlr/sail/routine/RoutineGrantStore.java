/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Objects;

/**
 * Durable per-channel outbound-post grants ({@code routine_channel_grants}, K3d) created when an
 * owner answers a routine's {@code post_message} approval with {@code decision: "allow_always"},
 * and listed or revoked via {@code GET / DELETE /v1/routines/{id}/grants}.
 */
public final class RoutineGrantStore {

  /** Supported grant action wire value for outbound posts. */
  public static final String ACTION_POST_MESSAGE = "post_message";

  /** Supported grant action wire value for cross-channel read-only knowledge access. */
  public static final String ACTION_KNOWLEDGE_READ = "knowledge_read";

  private static boolean isSupportedAction(String action) {
    return ACTION_POST_MESSAGE.equals(action) || ACTION_KNOWLEDGE_READ.equals(action);
  }

  /** One granted channel-scoped standing permission for a routine. */
  public record Grant(
      String id,
      String routineId,
      String channelId,
      String channelName,
      String action,
      String grantedBy,
      Instant createdAt) {}

  /**
   * Outcome of creating a routine channel grant ({@code created == false} on idempotent replay).
   */
  public record CreatedGrant(Grant grant, boolean created) {}

  private static final String SELECT_COLS =
      "g.id, g.routine_id, g.channel_id, c.name, g.action, g.granted_by, g.created_at";

  private static final String LIST_BY_ROUTINE_SQL =
      "SELECT "
          + SELECT_COLS
          + " FROM routine_channel_grants g"
          + " JOIN channels c ON c.id = g.channel_id"
          + " WHERE g.routine_id = ?1 AND c.archived_at IS NULL"
          + " ORDER BY g.created_at DESC, g.id DESC";

  private static final String HAS_GRANT_SQL =
      "SELECT 1 FROM routine_channel_grants g"
          + " JOIN channels c ON c.id = g.channel_id"
          + " WHERE g.routine_id = ?1 AND g.channel_id = ?2 AND g.action = ?3"
          + "   AND c.archived_at IS NULL";

  private final Sqlite db;
  private final InstantSource clock;

  public RoutineGrantStore(Sqlite db, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /**
   * Returns whether {@code routineId} has a standing grant for {@code action} in {@code channelId}.
   */
  public boolean hasGrant(String routineId, String channelId, String action) {
    if (Strings.isBlank(routineId) || Strings.isBlank(channelId) || Strings.isBlank(action)) {
      return false;
    }
    return db.read(
        () ->
            db.queryOne(HAS_GRANT_SQL, row -> row.integer(0), routineId, channelId, action)
                .isPresent());
  }

  /**
   * Idempotently grants {@code (routineId, channelId, action)} recorded by {@code grantedBy} and
   * emits {@code foundations.changed} for the routine.
   */
  public Grant grant(String routineId, String channelId, String action, String grantedBy) {
    Strings.requireNonBlank(routineId, "Routine id");
    MessagingLimits.requireChannelId(channelId);
    if (!isSupportedAction(action)) {
      throw new IllegalArgumentException("Unsupported routine grant action: " + action);
    }
    MessagingLimits.requirePersonId(grantedBy, "Granted by");
    var now = clock.instant();
    return db.transaction(
        () -> {
          var existing =
              db.queryOne(
                  "SELECT "
                      + SELECT_COLS
                      + " FROM routine_channel_grants g"
                      + " JOIN channels c ON c.id = g.channel_id"
                      + " WHERE g.routine_id = ?1 AND g.channel_id = ?2 AND g.action = ?3",
                  RoutineGrantStore::mapGrant,
                  routineId,
                  channelId,
                  action);
          if (existing.isPresent()) {
            return existing.get();
          }
          var routineChannel =
              db.queryOne(
                      "SELECT channel_id FROM routines WHERE id = ?1",
                      row -> row.text(0),
                      routineId)
                  .orElse(null);
          var id =
              insertGrantAndAnnounceInTx(
                  db, routineId, routineChannel, channelId, action, grantedBy, now);
          return findByIdInTx(db, id);
        });
  }

  /**
   * Authorizes and idempotently records a standing channel grant inside the caller's active SQLite
   * write transaction: requires {@code actorId} to be the routine's owner (or an admin) and an
   * active member of non-archived {@code channelId} (K3d).
   */
  public static void grantAuthorizedInTx(
      Sqlite db,
      String routineId,
      String channelId,
      String action,
      String actorId,
      boolean isAdmin,
      Instant now) {
    Objects.requireNonNull(db, "db");
    Strings.requireNonBlank(routineId, "Routine id");
    MessagingLimits.requireChannelId(channelId);
    if (!isSupportedAction(action)) {
      throw new IllegalArgumentException("Unsupported routine grant action: " + action);
    }
    MessagingLimits.requirePersonId(actorId, "Granted by");
    Objects.requireNonNull(now, "now");
    record RoutineOwner(String ownerId, String channelId) {}
    var routine =
        db.queryOne(
                "SELECT owner_id, channel_id FROM routines WHERE id = ?1",
                row -> new RoutineOwner(row.text(0), row.text(1)),
                routineId)
            .orElseThrow(MessagingNotFoundException::routine);
    RoutineSupport.requireOwnerOrAdmin(actorId, routine.ownerId(), isAdmin);
    requireActiveChannelMemberInTx(db, channelId, actorId);
    var exists =
        db.queryOne(
                "SELECT 1 FROM routine_channel_grants"
                    + " WHERE routine_id = ?1 AND channel_id = ?2 AND action = ?3",
                row -> row.integer(0),
                routineId,
                channelId,
                action)
            .isPresent();
    if (exists) {
      return;
    }
    insertGrantAndAnnounceInTx(db, routineId, routine.channelId(), channelId, action, actorId, now);
  }

  /**
   * Authorizes and idempotently creates a standing channel grant for a routine (owner or admin,
   * active member of non-archived {@code channelId}), emitting {@code foundations.changed} only on
   * first creation.
   */
  public Positioned<CreatedGrant> createForPerson(
      String personId, String routineIdOrSlug, String channelId, String action, boolean isAdmin) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(routineIdOrSlug, "Routine id");
    MessagingLimits.requireChannelId(channelId);
    if (!isSupportedAction(action)) {
      throw new IllegalArgumentException(
          "action must be '" + ACTION_KNOWLEDGE_READ + "' or '" + ACTION_POST_MESSAGE + "'.");
    }
    var now = clock.instant();
    return db.transaction(
        () -> {
          var routine =
              RoutineSupport.findVisibleInTx(db, personId, routineIdOrSlug)
                  .orElseThrow(MessagingNotFoundException::routine);
          RoutineSupport.requireOwnerOrAdmin(personId, routine.ownerId(), isAdmin);
          requireActiveChannelMemberInTx(db, channelId, personId);
          var existing =
              db.queryOne(
                  "SELECT "
                      + SELECT_COLS
                      + " FROM routine_channel_grants g"
                      + " JOIN channels c ON c.id = g.channel_id"
                      + " WHERE g.routine_id = ?1 AND g.channel_id = ?2 AND g.action = ?3",
                  RoutineGrantStore::mapGrant,
                  routine.id(),
                  channelId,
                  action);
          if (existing.isPresent()) {
            return new Positioned<>(
                new CreatedGrant(existing.get(), false), StreamLog.position(db));
          }
          var id =
              insertGrantAndAnnounceInTx(
                  db, routine.id(), routine.channelId(), channelId, action, personId, now);
          return new Positioned<>(
              new CreatedGrant(findByIdInTx(db, id), true), StreamLog.position(db));
        });
  }

  private static String insertGrantAndAnnounceInTx(
      Sqlite db,
      String routineId,
      String routineChannelId,
      String channelId,
      String action,
      String actorId,
      Instant now) {
    var id = Ids.newId().toString();
    db.execute(
        """
        INSERT INTO routine_channel_grants
            (id, routine_id, channel_id, action, granted_by, created_at)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6)""",
        id,
        routineId,
        channelId,
        action,
        actorId,
        now);
    if (routineChannelId != null) {
      StreamLog.foundationChanged(
          db, StreamLog.Audience.channel(routineChannelId), "routine", routineId, now);
    }
    return id;
  }

  private static Grant findByIdInTx(Sqlite db, String id) {
    return db.queryOne(
            "SELECT "
                + SELECT_COLS
                + " FROM routine_channel_grants g"
                + " JOIN channels c ON c.id = g.channel_id"
                + " WHERE g.id = ?1",
            RoutineGrantStore::mapGrant,
            id)
        .orElseThrow();
  }

  private static void requireActiveChannelMemberInTx(Sqlite db, String channelId, String personId) {
    var activeChannelMember =
        db.queryOne(
                "SELECT 1 FROM channel_members m"
                    + " JOIN channels c ON c.id = m.channel_id"
                    + " WHERE m.channel_id = ?1 AND m.member_id = ?2"
                    + "   AND m.left_at IS NULL AND c.archived_at IS NULL",
                row -> row.integer(0),
                channelId,
                personId)
            .isPresent();
    if (!activeChannelMember) {
      throw new MessagingRefusedException(
          "You must be an active member of the target channel to grant access.");
    }
  }

  /** Lists all channel grants for a routine visible to {@code personId}. */
  public Positioned<List<Grant>> listForPerson(String personId, String routineIdOrSlug) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(routineIdOrSlug, "Routine id");
    return db.read(
        () -> {
          var routine =
              RoutineSupport.findVisibleInTx(db, personId, routineIdOrSlug)
                  .orElseThrow(MessagingNotFoundException::routine);
          var grants = db.query(LIST_BY_ROUTINE_SQL, RoutineGrantStore::mapGrant, routine.id());
          return new Positioned<>(grants, StreamLog.position(db));
        });
  }

  /** Revokes a single grant by {@code grantId} for a routine (owner or admin only). */
  public Positioned<Boolean> delete(
      String personId, String routineIdOrSlug, String grantId, boolean isAdmin) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(routineIdOrSlug, "Routine id");
    Strings.requireNonBlank(grantId, "Grant id");
    var now = clock.instant();
    return db.transaction(
        () -> {
          var routine =
              RoutineSupport.findVisibleInTx(db, personId, routineIdOrSlug)
                  .orElseThrow(MessagingNotFoundException::routine);
          RoutineSupport.requireOwnerOrAdmin(personId, routine.ownerId(), isAdmin);
          db.execute(
              "DELETE FROM routine_channel_grants WHERE id = ?1 AND routine_id = ?2",
              grantId,
              routine.id());
          if (db.changes() == 0) {
            throw MessagingNotFoundException.grant();
          }
          StreamLog.foundationChanged(
              db, StreamLog.Audience.channel(routine.channelId()), "routine", routine.id(), now);
          return new Positioned<>(Boolean.TRUE, StreamLog.position(db));
        });
  }

  /**
   * Revokes grants for a routine matching optional {@code channelId} (or all grants for the routine
   * when {@code channelId == null}), owner or admin only; returns the count of deleted grants.
   */
  public Positioned<Integer> deleteMatching(
      String personId, String routineIdOrSlug, String channelId, boolean isAdmin) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(routineIdOrSlug, "Routine id");
    if (channelId != null) {
      MessagingLimits.requireChannelId(channelId);
    }
    var now = clock.instant();
    return db.transaction(
        () -> {
          var routine =
              RoutineSupport.findVisibleInTx(db, personId, routineIdOrSlug)
                  .orElseThrow(MessagingNotFoundException::routine);
          RoutineSupport.requireOwnerOrAdmin(personId, routine.ownerId(), isAdmin);
          if (channelId != null) {
            db.execute(
                "DELETE FROM routine_channel_grants WHERE routine_id = ?1 AND channel_id = ?2",
                routine.id(),
                channelId);
          } else {
            db.execute("DELETE FROM routine_channel_grants WHERE routine_id = ?1", routine.id());
          }
          var deleted = db.changes();
          if (deleted > 0) {
            StreamLog.foundationChanged(
                db, StreamLog.Audience.channel(routine.channelId()), "routine", routine.id(), now);
          }
          return new Positioned<>(deleted, StreamLog.position(db));
        });
  }

  private static Grant mapGrant(Sqlite.Row row) {
    return new Grant(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        row.text(4),
        row.text(5),
        row.instant(6));
  }
}
