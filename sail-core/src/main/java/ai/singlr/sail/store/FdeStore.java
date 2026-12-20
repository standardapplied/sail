/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.ssh.SshPublicKey;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Collection;
import java.util.Comparator;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.function.Supplier;

/**
 * Forward Deployed Engineers — the human principals that own API tokens and are attributed on the
 * specs, reviews, and events they act on. The handle is the stable, human-facing identity (used as
 * a spec assignee); the surrogate id is the foreign key tokens and other records point at.
 */
public final class FdeStore {

  private final Sqlite db;

  public FdeStore(Sqlite db) {
    this.db = db;
  }

  /** Backing SQLite handle for this roster store. */
  public Sqlite db() {
    return db;
  }

  public static final String DEFAULT_ROLE = "member";
  static final String ADMIN = "admin";
  private static final Set<String> ROLES = Set.of("admin", "member", "viewer");
  private static final String DISABLED = "disabled";
  private static final Set<String> STATUSES = Set.of("active", DISABLED);

  public record Fde(
      String id,
      String handle,
      String displayName,
      String email,
      String role,
      String status,
      Instant createdAt) {

    /** This FDE as the roster shows it to one who may not read its email. */
    public Fde withoutEmail() {
      return new Fde(id, handle, displayName, "", role, status, createdAt);
    }

    /** Whether this FDE may act at all: a {@code disabled} one is refused through every door. */
    public boolean active() {
      return "active".equals(status);
    }
  }

  /** Active person summary for {@code GET /v1/people}, with registered passkey count. */
  public record CompanyPerson(String id, String name, String handle, String role, long passkeys) {}

  static final String ACTIVE_PEOPLE_SQL =
      "SELECT id, handle, COALESCE(NULLIF(TRIM(display_name), ''), handle), role"
          + " FROM fdes WHERE status = 'active'";

  static final String PASSKEY_COUNTS_SQL =
      "SELECT fde_id, COUNT(*) FROM webauthn_credentials GROUP BY fde_id";

  /** Creates an FDE with the default {@code member} role. */
  public Fde add(String handle, String displayName, String email) {
    return add(handle, displayName, email, DEFAULT_ROLE);
  }

  /**
   * Creates an FDE with a generated id and {@code active} status. Throws if the handle is taken or
   * the role is not one of {@code admin}, {@code member}, {@code viewer}.
   */
  public Fde add(String handle, String displayName, String email, String role) {
    NameValidator.requireValidFdeHandle(handle);
    if (!ROLES.contains(role)) {
      throw new IllegalArgumentException(
          "Invalid role: " + role + ". Must be one of " + ROLES + ".");
    }
    var fde =
        new Fde(generateId(), handle, displayName, email, role, "active", DateTimeUtils.now());
    db.transaction(
        () -> {
          db.execute(
              "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
                  + " VALUES (?, ?, ?, ?, ?, ?, ?)",
              fde.id(),
              fde.handle(),
              fde.displayName(),
              fde.email(),
              fde.role(),
              fde.status(),
              fde.createdAt());
          announcePersonChanged(fde, true);
        });
    return fde;
  }

  /**
   * Mirrors an identity from the main devbox into this box's roster by {@code handle}, recording
   * main's own id for it, {@code mainId}: a new handle is inserted, an existing one has its display
   * name, email, role and status updated while its local surrogate id — and the tokens, keys, and
   * sessions that reference it — are preserved, and a row made here before main described it takes
   * main's id. A row main described under another id is gone by now ({@link #removeUndescribed}).
   * This is the one-way, main-authoritative pull; nodes never push identities back. Role and status
   * are validated, so a malformed roster entry is rejected rather than written with a bad
   * authorization.
   */
  public void replicate(
      String handle,
      String mainId,
      String displayName,
      String email,
      String role,
      String status,
      Instant createdAt) {
    NameValidator.requireValidFdeHandle(handle);
    if (!ROLES.contains(role)) {
      throw new IllegalArgumentException(
          "Invalid role: " + role + ". Must be one of " + ROLES + ".");
    }
    if (!STATUSES.contains(status)) {
      throw new IllegalArgumentException(
          "Invalid status: " + status + ". Must be one of " + STATUSES + ".");
    }
    db.transaction(
        () -> {
          var before = byHandle(handle).orElse(null);
          var effectiveCreatedAt = createdAt == null ? DateTimeUtils.now() : createdAt;
          var id =
              db.queryOne(
                      "INSERT INTO fdes"
                          + " (id, handle, display_name, email, role, status, created_at, main_id)"
                          + " VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
                          + " ON CONFLICT(handle) DO UPDATE SET display_name = excluded.display_name,"
                          + " email = excluded.email, role = excluded.role, status = excluded.status,"
                          + " main_id = COALESCE(excluded.main_id, fdes.main_id)"
                          + " RETURNING id",
                      row -> row.text(0),
                      generateId(),
                      handle,
                      displayName,
                      email,
                      role,
                      status,
                      effectiveCreatedAt,
                      mainId)
                  .orElseThrow();
          if (DISABLED.equals(status)) {
            StreamLog.personEnded(db, id);
          }
          if (before == null
              || !Objects.equals(before.displayName(), displayName)
              || !Objects.equals(before.role(), role)
              || !Objects.equals(before.status(), status)) {
            announcePersonChanged(
                new Fde(id, handle, displayName, email, role, status, effectiveCreatedAt),
                "active".equals(status));
          }
        });
  }

  public Optional<Fde> byHandle(String handle) {
    return db.queryOne(SELECT + " WHERE handle = ?", FdeStore::map, handle);
  }

  /**
   * The harness logins the people of this roster stored on this runner, kept beside its database
   * ({@link LoginStore#beside}).
   */
  public LoginStore logins() {
    return LoginStore.beside(db);
  }

  /** The SSH keys the people of this roster registered ({@code fde_ssh_keys}). */
  public FdeSshKeyStore sshKeys() {
    return new FdeSshKeyStore(db);
  }

  /**
   * What the people of this roster prefer on this box ({@code preferences}, {@code commit_emails}).
   */
  public PreferenceStore preferences() {
    return new PreferenceStore(db);
  }

  public Optional<Fde> byId(String id) {
    return db.queryOne(SELECT + " WHERE id = ?", FdeStore::map, id);
  }

  /**
   * Amends an existing FDE in place — only the non-null arguments change; the rest are left as they
   * are, and the surrogate id (and the keys, tokens, and sessions that reference it) is preserved.
   * Returns the updated FDE, or empty if the handle is unknown. The roster is main-authoritative
   * and replicates one-way, so a change made on main reaches every node on its next pull; a change
   * made on a node stays local and is overwritten by the next sync (the CLI guards against that).
   */
  public Optional<Fde> update(String handle, String displayName, String email, String role) {
    if (role != null && !ROLES.contains(role)) {
      throw new IllegalArgumentException(
          "Invalid role: " + role + ". Must be one of " + ROLES + ".");
    }
    return db.transaction(
        () -> {
          var existing = byHandle(handle).orElse(null);
          if (existing == null) {
            return Optional.empty();
          }
          if (ADMIN.equals(role) && !scopeOf(handle).unrestricted()) {
            throw scopedAdmin(handle);
          }
          var updated =
              new Fde(
                  existing.id(),
                  existing.handle(),
                  displayName != null ? displayName : existing.displayName(),
                  email != null ? email : existing.email(),
                  role != null ? role : existing.role(),
                  existing.status(),
                  existing.createdAt());
          db.execute(
              "UPDATE fdes SET display_name = ?, email = ?, role = ? WHERE handle = ?",
              updated.displayName(),
              updated.email(),
              updated.role(),
              handle);
          if (db.changes() == 0) {
            return Optional.empty();
          }
          if (!Objects.equals(updated.displayName(), existing.displayName())
              || !Objects.equals(updated.role(), existing.role())) {
            announcePersonChanged(updated, updated.active());
          }
          return Optional.of(updated);
        });
  }

  /**
   * Scopes {@code handle} to the projects it is granted, none until one is: an FDE main scoped sees
   * nothing it was not granted. Returns whether the roster holds the handle. Like every change of
   * what an FDE reads, it raises the change feed's floor of its readers ({@link #rescoped}).
   *
   * @throws IllegalArgumentException for an admin, who could undo its own scope
   */
  public boolean restrict(String handle) {
    if (byHandle(handle).filter(fde -> ADMIN.equals(fde.role())).isPresent()) {
      throw scopedAdmin(handle);
    }
    return db.transaction(
        () -> {
          db.execute(
              "UPDATE fdes SET scope = 'granted' WHERE handle = ? AND scope <> 'granted'", handle);
          return byHandle(handle).isPresent();
        });
  }

  /**
   * Widens {@code handle} to every project and forgets its grants, so a later narrowing grants only
   * what it names. Returns whether the roster holds the handle.
   */
  public boolean unrestrict(String handle) {
    return db.transaction(
        () -> {
          db.execute(
              "DELETE FROM project_grants WHERE fde_id = (SELECT id FROM fdes WHERE handle = ?)",
              handle);
          db.execute("UPDATE fdes SET scope = 'all' WHERE handle = ? AND scope <> 'all'", handle);
          return byHandle(handle).isPresent();
        });
  }

  /**
   * An admin edits the roster, so one scoped to its grants could grant itself any project: a scope
   * that held no one would be worse than none.
   */
  private static IllegalArgumentException scopedAdmin(String handle) {
    return new IllegalArgumentException(
        "FDE '"
            + handle
            + "' cannot be both scoped and an admin: an admin edits the roster, and so could"
            + " grant itself any project. Scope a member or a viewer.");
  }

  /**
   * The scope this roster gives the FDE {@code handle}: its grants when the roster scopes it, every
   * project otherwise. A credential naming no FDE, or one the roster does not hold, is not an FDE
   * main scoped; whether it may act at all is the role rule's to refuse.
   */
  public ProjectScope scopeOf(String handle) {
    if (Strings.isBlank(handle)) {
      return ProjectScope.all();
    }
    return db.queryOne(
            "SELECT id FROM fdes WHERE handle = ? AND scope = 'granted'",
            row -> row.text(0),
            handle)
        .map(
            id ->
                ProjectScope.of(
                    db.query(
                        "SELECT project FROM project_grants WHERE fde_id = ?",
                        row -> row.text(0),
                        id)))
        .orElse(ProjectScope.all());
  }

  /** Takes {@code project} back from every FDE granted it. */
  public void revokeFromEveryone(String project) {
    db.transaction(() -> db.execute("DELETE FROM project_grants WHERE project = ?", project));
  }

  /**
   * The projects the scoped FDE {@code handle} is granted.
   *
   * @throws IllegalArgumentException when the roster holds no such FDE, or it is not scoped: an FDE
   *     that sees every project has nothing to be granted
   */
  public ProjectScope grantsOf(String handle) {
    if (byHandle(handle).isEmpty()) {
      throw new IllegalArgumentException("Unknown FDE '" + handle + "'.");
    }
    var scope = scopeOf(handle);
    if (scope.unrestricted()) {
      throw Remedied.argument(
          "FDE '" + handle + "' sees every project, so there is nothing to grant or revoke.",
          Remedy.of("Scope it first with '", Remedy.sail("fde update", handle, "--scoped"), "'."));
    }
    return scope;
  }

  /**
   * Grants the scoped FDE {@code handle} the project {@code project}; granting what it already
   * holds changes nothing. Refused as {@link #grantsOf} refuses.
   */
  public void grant(String handle, String project) {
    NameValidator.requireValidProjectName(project);
    db.transaction(
        () -> {
          grantsOf(handle);
          db.execute(
              """
              INSERT INTO project_grants (fde_id, project, granted_at)
              SELECT id, ?, ? FROM fdes WHERE handle = ?
              ON CONFLICT(fde_id, project) DO NOTHING""",
              project,
              DateTimeUtils.now(),
              handle);
          return null;
        });
  }

  /**
   * Takes the project {@code project} back from the scoped FDE {@code handle}; revoking what it
   * does not hold changes nothing. Refused as {@link #grantsOf} refuses.
   */
  public void revoke(String handle, String project) {
    db.transaction(
        () -> {
          grantsOf(handle);
          db.execute(
              """
              DELETE FROM project_grants WHERE project = ?
              AND fde_id = (SELECT id FROM fdes WHERE handle = ?)""",
              project,
              handle);
          return null;
        });
  }

  public List<Fde> list() {
    return db.query(SELECT + " ORDER BY handle", FdeStore::map);
  }

  /**
   * Lists every active person on the box with their registered passkey count (computed in one
   * batched {@code GROUP BY fde_id} query), ordered by {@code LOWER(name) ASC, name ASC, id ASC},
   * at the snapshot's stream position.
   */
  public Positioned<List<CompanyPerson>> listActivePeople(StreamLog streamLog) {
    Objects.requireNonNull(streamLog, "streamLog");
    return db.read(
        () -> {
          var position = streamLog.position();
          var passkeyCounts = new HashMap<String, Long>();
          for (var entry :
              db.query(PASSKEY_COUNTS_SQL, row -> Map.entry(row.text(0), row.integer(1)))) {
            passkeyCounts.put(entry.getKey(), entry.getValue());
          }
          var people =
              new ArrayList<>(
                  db.query(
                      ACTIVE_PEOPLE_SQL,
                      row -> {
                        var id = row.text(0);
                        return new CompanyPerson(
                            id,
                            row.text(2),
                            row.text(1),
                            row.text(3),
                            passkeyCounts.getOrDefault(id, 0L));
                      }));
          people.sort(
              Comparator.comparing((CompanyPerson p) -> p.name().toLowerCase(Locale.ROOT))
                  .thenComparing(CompanyPerson::name)
                  .thenComparing(CompanyPerson::id));
          return new Positioned<>(List.copyOf(people), position);
        });
  }

  /**
   * The roster as the FDE {@code reader}, seeing {@code scope}, may read it. An unrestricted reader
   * reads all of it. A scoped one reads the FDEs who can touch a project it holds — everyone whose
   * own scope admits one of its projects — without their emails, and its own row whole: enough to
   * name every assignee and author it will meet, and no one else.
   */
  public List<Fde> visibleTo(String reader, ProjectScope scope) {
    if (scope.unrestricted()) {
      return list();
    }
    return list().stream()
        .filter(
            fde ->
                fde.handle().equals(reader)
                    || scope.projects().stream().anyMatch(scopeOf(fde.handle())::admits))
        .map(fde -> fde.handle().equals(reader) ? fde : fde.withoutEmail())
        .toList();
  }

  /**
   * Removes, as {@link #remove} does, every person this box holds under a main id that main no
   * longer holds at all, naming {@code liveIds}, but this box's own {@code own}: main removed them,
   * or gave their handle to someone new under a new id. Main's statement by id is what erases a
   * person's credentials on a node. Returns their handles.
   */
  public List<String> removeUndescribed(Collection<String> liveIds, String own) {
    return db.transaction(
        () -> {
          var gone = new ArrayList<String>();
          for (var id : describedBut(liveIds, own)) {
            byId(id)
                .ifPresent(
                    fde -> {
                      gone.add(fde.handle());
                      delete(fde);
                    });
          }
          return List.copyOf(gone);
        });
  }

  /**
   * Disables, and forgets the name and email of, every person main still holds but no longer lists
   * to this box, naming {@code listedIds}, but its own {@code own}: they left its projects, which
   * is undone when they are listed again, so what they stored here stays. Returns the handles it
   * withdrew this time.
   */
  public List<String> withdraw(Collection<String> listedIds, String own) {
    return db.transaction(
        () -> {
          var withdrawn = new ArrayList<String>();
          for (var id : describedBut(listedIds, own)) {
            byId(id)
                .filter(Fde::active)
                .ifPresent(
                    fde -> {
                      withdrawn.add(fde.handle());
                      db.execute(
                          "UPDATE fdes SET status = 'disabled', display_name = NULL, email = NULL"
                              + " WHERE id = ?",
                          id);
                      StreamLog.personEnded(db, id);
                      announcePersonChanged(
                          new Fde(
                              id, fde.handle(), null, null, fde.role(), DISABLED, fde.createdAt()),
                          false);
                    });
          }
          return List.copyOf(withdrawn);
        });
  }

  /** Whether {@code handle} is a person main described who has left this box's projects. */
  public boolean withdrawn(String handle) {
    return db.queryOne(
                "SELECT COUNT(*) FROM fdes WHERE handle = ? AND status = 'disabled'"
                    + " AND main_id IS NOT NULL",
                row -> row.integer(0),
                handle)
            .orElse(0L)
        > 0;
  }

  private List<String> describedBut(Collection<String> mainIds, String own) {
    return db
        .query(
            "SELECT id, main_id FROM fdes WHERE main_id IS NOT NULL AND handle != ?",
            row -> Map.entry(row.text(0), row.text(1)),
            Objects.toString(own, ""))
        .stream()
        .filter(row -> !mainIds.contains(row.getValue()))
        .map(Map.Entry::getKey)
        .toList();
  }

  /** Whether {@code handle} is a person made here that main never described. */
  public boolean undescribed(String handle) {
    return db.queryOne(
                "SELECT COUNT(*) FROM fdes WHERE handle = ? AND main_id IS NULL",
                row -> row.integer(0),
                handle)
            .orElse(0L)
        > 0;
  }

  /**
   * Whether this box holds anyone the main whose ids are {@code mainIds} described: none at the
   * first round with that main, though another main may have described some.
   */
  public boolean describedBy(Collection<String> mainIds) {
    return db
        .query("SELECT main_id FROM fdes WHERE main_id IS NOT NULL", row -> row.text(0))
        .stream()
        .anyMatch(mainIds::contains);
  }

  /**
   * Moves {@code handle}, a person made here that main never described, out of the way of main's
   * person of that handle: renamed {@code <handle>.local-<4 hex>} and disabled, under the same id,
   * so everything it stored stays. Returns the new handle.
   */
  public String moveAside(String handle) {
    return moveAside(handle, () -> Secrets.mint("", 2).substring(1));
  }

  /** How many suffixes {@link #moveAside} tries before it says every one it drew is taken. */
  static final int ASIDE_TRIES = 16;

  /** As {@link #moveAside(String)}, drawing each 4-hex suffix from {@code suffixes}. */
  String moveAside(String handle, Supplier<String> suffixes) {
    return db.transaction(
        () -> {
          var stem = handle.length() > 52 ? handle.substring(0, 52) : handle;
          for (var tries = 0; tries < ASIDE_TRIES; tries++) {
            var moved = stem + ".local-" + suffixes.get();
            if (byHandle(moved).isEmpty()) {
              var existing = byHandle(handle).orElse(null);
              db.query(
                      "UPDATE fdes SET handle = ?, status = 'disabled'"
                          + " WHERE handle = ? AND main_id IS NULL RETURNING id",
                      row -> row.text(0),
                      moved,
                      handle)
                  .forEach(
                      id -> {
                        StreamLog.personEnded(db, id);
                        if (existing != null) {
                          announcePersonChanged(
                              new Fde(
                                  id,
                                  moved,
                                  existing.displayName(),
                                  existing.email(),
                                  existing.role(),
                                  DISABLED,
                                  existing.createdAt()),
                              false);
                        }
                      });
              return moved;
            }
          }
          throw new IllegalStateException(
              handle
                  + " cannot be moved aside for main's "
                  + handle
                  + ": the "
                  + ASIDE_TRIES
                  + " handles "
                  + stem
                  + ".local-<4 hex> drawn for it are all taken.");
        });
  }

  /**
   * Disables every active person main never described to this box (made here before it joined) and
   * its roster, naming {@code listed}, does not hold, but this box's own {@code own}: nothing main
   * said names them, so they are refused here, never removed. Returns the handles it disabled.
   */
  public List<String> disableUnlisted(Collection<String> listed, String own) {
    return db.transaction(
        () -> {
          var unlisted =
              db
                  .query(SELECT + " WHERE status = 'active' AND main_id IS NULL", FdeStore::map)
                  .stream()
                  .filter(fde -> !listed.contains(fde.handle()) && !fde.handle().equals(own))
                  .toList();
          unlisted.forEach(
              fde -> {
                db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?", fde.id());
                StreamLog.personEnded(db, fde.id());
                announcePersonChanged(
                    new Fde(
                        fde.id(),
                        fde.handle(),
                        fde.displayName(),
                        fde.email(),
                        fde.role(),
                        DISABLED,
                        fde.createdAt()),
                    false);
              });
          return unlisted.stream().map(Fde::handle).toList();
        });
  }

  /** Returns the number of FDEs that are active admins — the principals who can administer. */
  public long activeAdminCount() {
    return db.queryOne(
            "SELECT COUNT(*) FROM fdes WHERE role = 'admin' AND status = 'active'",
            row -> row.integer(0))
        .orElse(0L);
  }

  /**
   * Creates an FDE and registers its SSH key in one transaction, so a rejected key (already
   * registered to someone else) rolls the FDE back instead of leaving a half-onboarded principal.
   */
  public Fde addWithKey(
      String handle, String displayName, String email, String role, SshPublicKey key) {
    return db.transaction(
        () -> {
          var fde = add(handle, displayName, email, role);
          new FdeSshKeyStore(db).add(fde.id(), key);
          return fde;
        });
  }

  /**
   * Removes an FDE and every credential that authenticates as it. SSH keys, sessions, passkeys, and
   * enrollment tickets cascade via their foreign keys; owned API tokens are deleted explicitly
   * because {@code api_tokens.fde_id} predates the cascade constraints. Spec attribution ({@code
   * created_by}/{@code updated_by}) stores the handle as historical text and is untouched.
   *
   * <p>The box the FDE synced from ({@link FdeBoxes}) is released, so an FDE later added under the
   * same handle syncs from whichever box it next connects from.
   *
   * <p>Once the removal commits, the harness logins the FDE stored on this runner are deleted
   * ({@link LoginStore#forget}); a crash in between leaves them for the sweep of logins whose FDE
   * is gone.
   *
   * <p>Refuses to remove the last active admin. The guard runs inside the delete transaction so two
   * concurrent removals cannot both pass it and leave the host with no administrator.
   */
  public void remove(String fdeId) {
    db.transaction(
        () -> {
          var fde =
              byId(fdeId)
                  .orElseThrow(() -> new IllegalArgumentException("No FDE with id " + fdeId + "."));
          requireRemovable(fde);
          delete(fde);
        });
  }

  /**
   * Deletes {@code fde} and raises its change-feed floor: one added later under the same handle may
   * read otherwise, so a position its clients hold from before is answered afresh. The stream is
   * told the person ended before it is told what the removal appended, so their own streams are
   * closed before the other members' {@code member.changed} is offered to anyone.
   */
  private void delete(Fde fde) {
    StreamLog.personEnded(db, fde.id());
    ChannelStore.announceLeavingEveryChannel(db, fde.id());
    db.execute("DELETE FROM api_tokens WHERE fde_id = ?", fde.id());
    db.execute("DELETE FROM fdes WHERE id = ?", fde.id());
    announcePersonChanged(fde, false);
    db.afterCommit(() -> forgetLogins(fde.id()));
  }

  private void announcePersonChanged(Fde fde, boolean active) {
    var name = Strings.isBlank(fde.displayName()) ? fde.handle() : fde.displayName();
    new StreamLog(db, db.streamListener())
        .append(
            StreamLog.Audience.company(),
            StreamLog.EventType.PERSON_CHANGED,
            MessagingObjects.personChangedObject(fde.id(), name, fde.handle(), fde.role(), active),
            DateTimeUtils.now());
  }

  /**
   * Deletes the logins of a removed FDE, after the removal committed. A failure is said and left to
   * the sweep: the person is removed either way.
   */
  private void forgetLogins(String fdeId) {
    try {
      logins().forget(fdeId);
    } catch (RuntimeException e) {
      System.err.println(
          "  [fde] the logins of a removed FDE are left for the sweep: " + e.getMessage());
    }
  }

  /**
   * Refuses when removing {@code fde} would leave the host with no active admin. {@link #remove}
   * asks it again inside its delete, so a caller that asks first only learns of the refusal before
   * it does anything else.
   */
  public void requireRemovable(Fde fde) {
    if ("admin".equals(fde.role()) && fde.active() && activeAdminCount() <= 1) {
      throw Remedied.state(
          "'" + fde.handle() + "' is the last active admin FDE.",
          Remedy.of(
              "Add another admin first: ", Remedy.sail("fde add", "<handle>", "--role", "admin")));
    }
  }

  private static final String SELECT =
      "SELECT id, handle, display_name, email, role, status, created_at FROM fdes";

  private static Fde map(Sqlite.Row row) {
    return new Fde(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        row.text(4),
        row.text(5),
        row.instant(6));
  }

  private static String generateId() {
    return Secrets.mint("fde", 16);
  }
}
