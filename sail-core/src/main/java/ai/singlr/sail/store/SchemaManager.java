/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.stream.Stream;

/**
 * Creates the one schema this release opens. A fresh database gets it in one shot, stamped {@value
 * #CURRENT_VERSION}; a database with that stamp opens as it is; one a release since {@value
 * #BASELINE_VERSION} made is walked to it, keeping what it holds ({@link #MIGRATIONS}); any other
 * is refused with what to do. A box made by a release before v1 is reinstalled, not migrated, and
 * an older binary never opens a newer schema.
 *
 * <p>The local-only tables never join a sync snapshot: {@code run_credentials} (per-run credential
 * hashes), {@code run_delivered_messages} (delivery bookkeeping), {@code room_guard} (the room
 * commit guard's launch baseline, kept host-side so the guarded agent can never reach it), {@code
 * container_leases} (a box's own exclusive-container-operation claims), {@code fde_boxes} (main's
 * record of the one box each FDE syncs from), {@code materialized_files} (the versions of each
 * shared file this box wrote to disk or published), {@code fde_pairings} (the key and token this
 * box made for each FDE's Mast), {@code project_grants} (the projects main granted each scoped
 * FDE), {@code sync_scope} (the scope main last named for this node), {@code catalog} (which
 * database this is, and which of main's a node syncs with), {@code attention} (the minutes this box
 * saw a person give a conversation), {@code chat_sessions} and {@code chat_items} (each chat a
 * person holds with an agent here, and every item of it, the person's: erased with them, their
 * workspace or its project), {@code preferences} (the form each person starts a session in here,
 * erased with them), {@code commit_emails} (the email a person commits with in one project here,
 * erased with them or the project), {@code channels}, {@code channel_members}, {@code threads},
 * {@code thread_participants}, {@code thread_reads}, {@code thread_tasks}, {@code task_waits},
 * {@code thread_turns}, {@code thread_computers}, {@code messages}, {@code inbox_items} and {@code
 * stream_events} (the channels this server keeps, which no box syncs), {@code session_usage}
 * session's highest running total here and what its runs were given of it, which retention never
 * touches) and {@code uncounted_runs} (the runs main erased before this box saw them finish). A
 * spec's kept sums of its runs ({@code runs_total} through {@code run_cost_usd}) are box-local
 * columns: each box folds the run rows it holds, so they never join a snapshot either.
 */
public final class SchemaManager {

  /**
   * The version this release stamps and opens. It lies beyond every version a release before v1
   * stamped, so no older database is ever read as this one.
   */
  public static final int CURRENT_VERSION = 1059;

  /** The version {@link #BASELINE} is: the schema a fresh database is built up from. */
  public static final int BASELINE_VERSION = 1008;

  /**
   * The oldest database this release walks forward: the one Sail {@value #FLOOR_RELEASE} made (V8,
   * rule 29). A box on an older release steps through that one first.
   */
  public static final int FLOOR_VERSION = 1020;

  /** The release that made {@link #FLOOR_VERSION}'s databases. */
  public static final String FLOOR_RELEASE = "0.82.8";

  /** The release that made each schema below the floor a release shipped with, by schema. */
  private static final Map<Integer, String> RELEASED =
      Map.of(1008, "0.79.0 to 0.82.3", 1010, "0.82.4", 1015, "0.82.5", 1016, "0.82.6 or 0.82.7");

  /** What takes a database from the version before {@code version} to it. */
  record Migration(int version, List<String> statements) {}

  static final String SCHEMA_VERSION_TABLE =
      """
      CREATE TABLE IF NOT EXISTS schema_version (
          version INTEGER PRIMARY KEY,
          applied_at INTEGER NOT NULL
      )""";

  /**
   * Which database this is: a random id minted with the database and kept by every upgrade and
   * every copy of its file, and, on a node, the catalog of the main database it syncs with,
   * recorded from the first welcome that names one ({@link DatabaseCatalog}).
   */
  static final String CATALOG =
      "CREATE TABLE catalog AS SELECT lower(hex(randomblob(16))) AS id, NULL AS main";

  /** Now, as a trigger stamps a row that names no time of its own. */
  private static final String NOW = "CAST(unixepoch('now', 'subsec') * 1000 AS INTEGER)";

  /** The statuses a run is finished in ({@code RunStatus#isTerminal}). */
  private static final String FINISHED = "('stopped', 'completed', 'failed')";

  /**
   * The kept sums of a spec's runs, each with how one run adds to it, as {@code run} names the
   * run's row: how many, how many built or fixed, how many reported no usage or no dollars, and the
   * tokens and dollars they reported.
   */
  private static final List<Map.Entry<String, String>> KEPT =
      List.of(
          Map.entry("runs_total", "1"),
          Map.entry("runs_build", "(%1$s.role = 'build')"),
          Map.entry("runs_fix", "(%1$s.role = 'fix')"),
          Map.entry(
              "runs_without_usage",
              "(%1$s.usage_source IS NULL OR %1$s.usage_source IN ('none', 'unattributable'))"),
          Map.entry("runs_without_cost", "(%1$s.cost_usd IS NULL)"),
          Map.entry("run_tokens_in", "COALESCE(%1$s.tokens_in, 0)"),
          Map.entry("run_tokens_out", "COALESCE(%1$s.tokens_out, 0)"),
          Map.entry("run_tokens_cache_read", "COALESCE(%1$s.tokens_cache_read, 0)"),
          Map.entry("run_tokens_cache_write", "COALESCE(%1$s.tokens_cache_write, 0)"),
          Map.entry("run_cost_usd", "COALESCE(%1$s.cost_usd, 0)"));

  /**
   * A spec's times, stamped as its status moves, from the revision's own {@code updated_at}: when
   * it was archived or cancelled, while it is; when it first entered {@code pending}, once; when it
   * last entered {@code awaiting_merge}, kept as it moves on to {@code done} and {@code archived};
   * when it last entered {@code done}, kept as it is archived. Each is cleared on any other move. A
   * revision applied from another box then writes the author's own ({@link SpecStore}), so every
   * box holds the same.
   */
  private static final String SPEC_TIMES =
      """
          archived_at = CASE WHEN NEW.status = 'archived' THEN COALESCE(NEW.updated_at, @NOW@) END,
          cancelled_at = CASE WHEN NEW.status = 'cancelled' THEN COALESCE(NEW.updated_at, @NOW@) END,
          ready_at = COALESCE(NEW.ready_at,
              CASE WHEN NEW.status = 'pending' THEN COALESCE(NEW.updated_at, @NOW@) END),
          awaiting_merge_at = CASE
              WHEN NEW.status = 'awaiting_merge' THEN COALESCE(NEW.updated_at, @NOW@)
              WHEN NEW.status IN ('done', 'archived') THEN NEW.awaiting_merge_at END,
          done_at = CASE
              WHEN NEW.status = 'done' THEN COALESCE(NEW.updated_at, @NOW@)
              WHEN NEW.status = 'archived' THEN NEW.done_at END"""
          .replace("@NOW@", NOW);

  /**
   * A spec arriving stamps its times and starts its kept sums from the finished runs this box
   * already holds of it, so a spec synced after its runs counts them as one synced before does.
   */
  private static final String SPEC_BORN =
      "CREATE TRIGGER specs_born AFTER INSERT ON specs BEGIN UPDATE specs SET "
          + SPEC_TIMES
          + ", "
          + String.join(
              ", ",
              KEPT.stream()
                  .map(
                      kept ->
                          kept.getKey()
                              + " = (SELECT COALESCE(SUM("
                              + kept.getValue().formatted("r")
                              + "), 0) FROM runs r WHERE (r.spec_id = NEW.id"
                              + " OR (r.spec_id IS NULL AND r.room_id = NEW.id))"
                              + " AND r.status IN "
                              + FINISHED
                              + ")")
                  .toList())
          + " WHERE id = NEW.id; END";

  private static final String SPEC_MOVED =
      "CREATE TRIGGER specs_moved AFTER UPDATE OF status ON specs"
          + " WHEN NEW.status IS NOT OLD.status BEGIN UPDATE specs SET "
          + SPEC_TIMES
          + " WHERE id = NEW.id; END";

  /**
   * A run's row finishing on this box, however it gets here, adds the run to its spec's kept sums
   * (a spec's runs are those naming it, and its room's that name no spec); a row that stops being
   * finished takes it back out. Erasing a row takes nothing out: what retention erases stays
   * counted (M14).
   */
  private static String counting(String name, String event, String when, String row, String sign) {
    return "CREATE TRIGGER "
        + name
        + " AFTER "
        + event
        + " ON runs WHEN "
        + when
        + " BEGIN UPDATE specs SET "
        + String.join(
            ", ",
            KEPT.stream()
                .map(
                    kept ->
                        kept.getKey()
                            + " = "
                            + kept.getKey()
                            + " "
                            + sign
                            + " "
                            + kept.getValue().formatted(row))
                .toList())
        + " WHERE id = COALESCE("
        + row
        + ".spec_id, "
        + row
        + ".room_id); END";
  }

  private static final String RUN_COUNTED =
      counting("runs_counted", "INSERT", "NEW.status IN " + FINISHED, "NEW", "+");

  private static final String RUN_RECOUNTED_FROM =
      counting("runs_recounted_from", "UPDATE", "OLD.status IN " + FINISHED, "OLD", "-");

  private static final String RUN_RECOUNTED_INTO =
      counting("runs_recounted_into", "UPDATE", "NEW.status IN " + FINISHED, "NEW", "+");

  /**
   * Frozen at {@value #BASELINE_VERSION}: a change to the schema is a {@link #MIGRATIONS} entry.
   */
  static final List<String> BASELINE =
      List.of(
          """
          CREATE TABLE specs (
              id TEXT PRIMARY KEY,
              title TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'draft'
                  CHECK (status IN ('draft', 'pending', 'in_progress', 'review', 'awaiting_merge', 'done', 'cancelled', 'archived')),
              assignee TEXT,
              agent TEXT,
              model TEXT,
              reasoning_effort TEXT
                  CHECK (reasoning_effort IS NULL OR reasoning_effort IN ('none', 'low', 'medium', 'high', 'xhigh')),
              branch TEXT,
              priority INTEGER NOT NULL DEFAULT 0,
              created_by TEXT,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL,
              project TEXT NOT NULL DEFAULT 'unassigned',
              updated_by TEXT,
              rev TEXT,
              base_rev TEXT,
              room_id TEXT,
              body_hash TEXT,
              plan_hash TEXT,
              archived_at INTEGER,
              cancelled_at INTEGER,
              ready_at INTEGER,
              awaiting_merge_at INTEGER,
              done_at INTEGER,
              runs_total INTEGER NOT NULL DEFAULT 0,
              runs_build INTEGER NOT NULL DEFAULT 0,
              runs_fix INTEGER NOT NULL DEFAULT 0,
              runs_without_usage INTEGER NOT NULL DEFAULT 0,
              runs_without_cost INTEGER NOT NULL DEFAULT 0,
              run_tokens_in INTEGER NOT NULL DEFAULT 0,
              run_tokens_out INTEGER NOT NULL DEFAULT 0,
              run_tokens_cache_read INTEGER NOT NULL DEFAULT 0,
              run_tokens_cache_write INTEGER NOT NULL DEFAULT 0,
              run_cost_usd REAL NOT NULL DEFAULT 0
          )""",
          "CREATE INDEX idx_specs_project ON specs(project)",
          "CREATE INDEX idx_specs_room ON specs(room_id)",
          SPEC_BORN,
          SPEC_MOVED,
          """
          CREATE TABLE spec_dependencies (
              spec_id TEXT NOT NULL REFERENCES specs(id) ON DELETE CASCADE,
              depends_on TEXT NOT NULL,
              PRIMARY KEY (spec_id, depends_on)
          )""",
          """
          CREATE TABLE spec_repos (
              spec_id TEXT NOT NULL REFERENCES specs(id) ON DELETE CASCADE,
              repo TEXT NOT NULL,
              PRIMARY KEY (spec_id, repo)
          )""",
          """
          CREATE TABLE spec_content (
              spec_id TEXT PRIMARY KEY REFERENCES specs(id) ON DELETE CASCADE,
              body TEXT NOT NULL DEFAULT '',
              plan TEXT NOT NULL DEFAULT ''
          )""",
          """
          CREATE TABLE events (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              timestamp INTEGER NOT NULL,
              type TEXT NOT NULL,
              project TEXT,
              spec_id TEXT,
              agent TEXT,
              host TEXT NOT NULL,
              data TEXT NOT NULL DEFAULT '{}',
              publisher TEXT
          )""",
          "CREATE INDEX idx_events_type ON events(type)",
          "CREATE INDEX idx_events_project ON events(project)",
          "CREATE INDEX idx_events_spec ON events(spec_id)",
          "CREATE INDEX idx_events_timestamp ON events(timestamp DESC)",
          """
          CREATE TABLE fdes (
              id TEXT PRIMARY KEY,
              handle TEXT NOT NULL UNIQUE,
              display_name TEXT,
              email TEXT,
              status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'disabled')),
              created_at INTEGER NOT NULL,
              role TEXT NOT NULL DEFAULT 'member',
              scope TEXT NOT NULL DEFAULT 'all' CHECK (scope IN ('all', 'granted')),
              main_id TEXT
          )""",
          """
          CREATE TABLE api_tokens (
              token_hash TEXT PRIMARY KEY,
              name TEXT NOT NULL UNIQUE,
              role TEXT NOT NULL DEFAULT 'member' CHECK (role IN ('admin', 'member', 'viewer')),
              fde_id TEXT REFERENCES fdes(id) ON DELETE CASCADE,
              created_at INTEGER NOT NULL,
              last_used_at INTEGER,
              expires_at INTEGER
          )""",
          """
          CREATE TABLE webauthn_credentials (
              credential_id TEXT PRIMARY KEY,
              fde_id TEXT NOT NULL REFERENCES fdes(id) ON DELETE CASCADE,
              public_key_cose TEXT NOT NULL,
              cose_algorithm INTEGER NOT NULL,
              sign_count INTEGER NOT NULL DEFAULT 0,
              aaguid TEXT,
              backup_eligible INTEGER NOT NULL DEFAULT 0,
              backup_state INTEGER NOT NULL DEFAULT 0,
              label TEXT,
              created_at INTEGER NOT NULL,
              last_used_at INTEGER
          )""",
          "CREATE INDEX idx_webauthn_credentials_fde ON webauthn_credentials(fde_id)",
          """
          CREATE TABLE sessions (
              token_hash TEXT PRIMARY KEY,
              fde_id TEXT NOT NULL REFERENCES fdes(id) ON DELETE CASCADE,
              credential_id TEXT,
              created_at INTEGER NOT NULL,
              expires_at INTEGER NOT NULL,
              last_used_at INTEGER
          )""",
          """
          CREATE TABLE webauthn_challenges (
              id TEXT PRIMARY KEY,
              challenge TEXT NOT NULL,
              ceremony TEXT NOT NULL CHECK (ceremony IN ('register', 'assert')),
              fde_id TEXT REFERENCES fdes(id) ON DELETE CASCADE,
              created_at INTEGER NOT NULL,
              expires_at INTEGER NOT NULL
          )""",
          """
          CREATE TABLE enrollment_tickets (
              token_hash TEXT PRIMARY KEY,
              fde_id TEXT NOT NULL REFERENCES fdes(id) ON DELETE CASCADE,
              created_at INTEGER NOT NULL,
              expires_at INTEGER NOT NULL,
              consumed_at INTEGER
          )""",
          """
          CREATE TABLE fde_ssh_keys (
              fingerprint TEXT PRIMARY KEY,
              fde_id TEXT NOT NULL REFERENCES fdes(id) ON DELETE CASCADE,
              public_key TEXT NOT NULL,
              comment TEXT,
              created_at INTEGER NOT NULL
          )""",
          """
          CREATE TABLE reviews (
              id TEXT PRIMARY KEY,
              spec_id TEXT NOT NULL,
              iteration INTEGER NOT NULL DEFAULT 1,
              status TEXT NOT NULL DEFAULT 'pending'
                  CHECK (status IN ('pending', 'running', 'passed', 'failed', 'escalated')),
              created_at INTEGER NOT NULL,
              completed_at INTEGER,
              decided_by TEXT,
              superseded_at INTEGER,
              error TEXT,
              rev TEXT,
              base_rev TEXT,
              findings_hash TEXT,
              waiting_on TEXT
          )""",
          "CREATE INDEX idx_reviews_spec ON reviews(spec_id)",
          """
          CREATE TABLE review_stages (
              id TEXT PRIMARY KEY,
              review_id TEXT NOT NULL REFERENCES reviews(id) ON DELETE CASCADE,
              name TEXT NOT NULL,
              stage_type TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'pending'
                  CHECK (status IN ('pending', 'running', 'passed', 'failed', 'skipped')),
              reviewer TEXT,
              started_at INTEGER,
              completed_at INTEGER,
              error TEXT
          )""",
          "CREATE INDEX idx_review_stages_review ON review_stages(review_id)",
          """
          CREATE TABLE projects (
              name TEXT PRIMARY KEY,
              definition TEXT NOT NULL,
              created_by TEXT,
              created_at INTEGER NOT NULL,
              updated_by TEXT,
              updated_at INTEGER NOT NULL,
              rev TEXT,
              base_rev TEXT
          )""",
          """
          CREATE TABLE project_files (
              id TEXT PRIMARY KEY,
              project TEXT NOT NULL,
              path TEXT NOT NULL,
              rev TEXT,
              base_rev TEXT,
              updated_at INTEGER NOT NULL,
              content_hash TEXT,
              size INTEGER,
              mode INTEGER NOT NULL DEFAULT 420,
              kind TEXT NOT NULL DEFAULT 'text',
              UNIQUE (project, path)
          )""",
          """
          CREATE TABLE change_log (
              seq INTEGER PRIMARY KEY AUTOINCREMENT,
              entity_type TEXT NOT NULL,
              entity_id TEXT NOT NULL,
              rev TEXT NOT NULL,
              actor TEXT,
              recorded_at INTEGER NOT NULL,
              origin TEXT NOT NULL,
              deleted INTEGER NOT NULL DEFAULT 0,
              snapshot TEXT NOT NULL,
              peer TEXT,
              kind TEXT NOT NULL DEFAULT 'revision'
                  CHECK (kind IN ('revision', 'tombstone', 'erasure'))
          )""",
          "CREATE INDEX idx_change_log_entity ON change_log(entity_type, entity_id, seq)",
          "CREATE INDEX idx_change_log_file_version"
              + " ON change_log ( entity_id, json_extract(snapshot, '$.content_hash'), json_extract(snapshot, '$.mode') ) WHERE entity_type = 'file'",
          "CREATE INDEX idx_change_log_tombstones"
              + " ON change_log(entity_type) WHERE kind = 'tombstone'",
          """
          CREATE TABLE sync_conflicts (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              entity_type TEXT NOT NULL,
              entity_id TEXT NOT NULL,
              base_snapshot TEXT,
              local_snapshot TEXT,
              remote_snapshot TEXT,
              fields TEXT NOT NULL,
              detected_at INTEGER NOT NULL,
              status TEXT NOT NULL DEFAULT 'pending',
              resolved_rev TEXT,
              remote_rev TEXT,
              remote_author TEXT
          )""",
          "CREATE INDEX idx_sync_conflicts_pending"
              + " ON sync_conflicts(status, entity_type, entity_id)",
          """
          CREATE TABLE slack_threads (
              project TEXT NOT NULL,
              spec_id TEXT NOT NULL,
              channel TEXT NOT NULL,
              thread_ts TEXT NOT NULL,
              created_at INTEGER NOT NULL,
              PRIMARY KEY (project, spec_id)
          )""",
          """
          CREATE TABLE run_credentials (
              run_id TEXT PRIMARY KEY,
              credential_hash TEXT NOT NULL UNIQUE,
              created_at INTEGER NOT NULL,
              expires_at INTEGER
          )""",
          """
          CREATE TABLE box_credential (
              id INTEGER PRIMARY KEY CHECK (id = 1),
              handle TEXT NOT NULL,
              credential_hash TEXT NOT NULL UNIQUE,
              created_at INTEGER NOT NULL
          )""",
          """
          CREATE TABLE runs (
              id TEXT PRIMARY KEY,
              project TEXT NOT NULL,
              spec_id TEXT,
              agent TEXT NOT NULL,
              branch TEXT,
              task TEXT,
              pid INTEGER,
              status TEXT NOT NULL DEFAULT 'running'
                  CHECK (status IN ('running', 'stopping', 'completed', 'stopped', 'failed')),
              started_at INTEGER NOT NULL,
              completed_at INTEGER,
              exit_code INTEGER,
              watcher_pid INTEGER,
              node TEXT,
              role TEXT NOT NULL DEFAULT 'build'
                  CHECK (role IN ('build', 'adhoc', 'review', 'fix', 'room', 'room-full', 'invite', 'invite-full')),
              log_path TEXT,
              rev TEXT,
              base_rev TEXT,
              unit TEXT,
              repos TEXT,
              pid_ticks INTEGER,
              principal TEXT,
              owner TEXT,
              session_id TEXT,
              session_source TEXT,
              transcript_path TEXT,
              last_activity_at INTEGER,
              room_id TEXT,
              review_id TEXT,
              stop_source TEXT,
              model TEXT,
              effort TEXT,
              tokens_in INTEGER,
              tokens_out INTEGER,
              tokens_cache_read INTEGER,
              tokens_cache_write INTEGER,
              cost_usd REAL,
              usage_source TEXT
                  CHECK (usage_source IN ('result', 'transcript', 'none', 'unattributable')),
              login TEXT,
              login_kind TEXT CHECK (login_kind IN ('api-key')),
              dispatched_by TEXT
          )""",
          RUN_COUNTED,
          RUN_RECOUNTED_FROM,
          RUN_RECOUNTED_INTO,
          "CREATE INDEX idx_runs_project ON runs(project)",
          "CREATE INDEX idx_runs_spec ON runs(spec_id)",
          "CREATE INDEX idx_runs_room ON runs(room_id)",
          "CREATE INDEX idx_runs_review ON runs(review_id)",
          "CREATE INDEX idx_runs_session ON runs(session_id)",
          """
          CREATE TABLE run_principals (
              run_id TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
              principal TEXT NOT NULL,
              PRIMARY KEY (run_id, principal)
          )""",
          """
          CREATE TABLE room_guard (
              run_id TEXT PRIMARY KEY REFERENCES runs(id) ON DELETE CASCADE,
              baseline TEXT NOT NULL
          )""",
          """
          CREATE TABLE container_leases (
              project TEXT NOT NULL,
              node TEXT NOT NULL DEFAULT '',
              action TEXT NOT NULL,
              created_at INTEGER NOT NULL,
              PRIMARY KEY (project, node)
          )""",
          """
          CREATE TABLE review_findings (
              id TEXT PRIMARY KEY,
              stage_id TEXT NOT NULL REFERENCES review_stages(id) ON DELETE CASCADE,
              severity TEXT NOT NULL,
              category TEXT NOT NULL,
              file TEXT,
              line_start INTEGER,
              line_end INTEGER,
              title TEXT NOT NULL,
              description TEXT NOT NULL,
              evidence TEXT,
              suggestion_before TEXT,
              suggestion_after TEXT,
              suggestion_rationale TEXT,
              confidence REAL NOT NULL DEFAULT 0.0,
              resolution TEXT NOT NULL DEFAULT 'OPEN'
                  CHECK (resolution IN ('OPEN', 'FIXED', 'DISMISSED', 'DISPUTED', 'SHIPPED')),
              resolution_evidence TEXT,
              carried_from TEXT,
              carry_evidence TEXT,
              followup TEXT
          )""",
          "CREATE INDEX idx_review_findings_stage ON review_findings(stage_id)",
          "CREATE INDEX idx_review_findings_severity ON review_findings(severity)",
          """
          CREATE TABLE rooms (
              id TEXT PRIMARY KEY,
              project TEXT,
              title TEXT NOT NULL,
              assignee TEXT,
              wake TEXT CHECK (wake IN ('on', 'mention', 'off')),
              roster TEXT,
              created_by TEXT,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL,
              updated_by TEXT,
              rev TEXT,
              base_rev TEXT
          )""",
          "CREATE INDEX idx_rooms_project ON rooms(project)",
          """
          CREATE TABLE room_messages (
              id TEXT PRIMARY KEY,
              room_id TEXT NOT NULL,
              author TEXT NOT NULL,
              body TEXT NOT NULL,
              reply_to TEXT REFERENCES room_messages(id),
              created_at INTEGER NOT NULL,
              rev TEXT NOT NULL,
              base_rev TEXT,
              question INTEGER NOT NULL DEFAULT 0,
              error INTEGER NOT NULL DEFAULT 0
          )""",
          "CREATE INDEX idx_room_messages_page ON room_messages(room_id, id DESC)",
          "CREATE INDEX idx_room_messages_reply ON room_messages(reply_to)",
          """
          CREATE TABLE run_delivered_messages (
              run_id TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
              message_id TEXT NOT NULL REFERENCES room_messages(id) ON DELETE CASCADE,
              state TEXT NOT NULL DEFAULT 'done',
              PRIMARY KEY (run_id, message_id)
          )""",
          "CREATE INDEX idx_run_delivered_message ON run_delivered_messages(message_id)",
          """
          CREATE TABLE sync_health (
              peer TEXT PRIMARY KEY,
              last_attempt_at INTEGER,
              last_success_at INTEGER,
              consecutive_failures INTEGER NOT NULL DEFAULT 0 CHECK (consecutive_failures >= 0),
              last_error_kind TEXT CHECK (last_error_kind IN ('unreachable', 'refused', 'removed', 'protocol', 'store')),
              last_error TEXT,
              last_report TEXT,
              state TEXT NOT NULL CHECK (state IN ('in_sync', 'syncing', 'stale')),
              stale_since INTEGER
          )""",
          """
          CREATE TABLE change_heads (
              entity_type TEXT NOT NULL,
              entity_id TEXT NOT NULL,
              seq INTEGER NOT NULL,
              project TEXT,
              PRIMARY KEY (entity_type, entity_id)
          )""",
          "CREATE INDEX idx_change_heads_seq ON change_heads(entity_type, seq)",
          """
          CREATE TABLE sync_state (
              peer TEXT NOT NULL,
              entity_type TEXT NOT NULL,
              checkpoint INTEGER NOT NULL DEFAULT 0,
              updated_at INTEGER NOT NULL,
              read_seq INTEGER,
              read_id TEXT,
              read_rev TEXT,
              PRIMARY KEY (peer, entity_type)
          )""",
          """
          CREATE TABLE chunks (
              hash TEXT PRIMARY KEY,
              size INTEGER NOT NULL,
              bytes BLOB NOT NULL
          )""",
          """
          CREATE TABLE blobs (
              hash TEXT PRIMARY KEY,
              size INTEGER NOT NULL,
              chunks TEXT NOT NULL,
              created_at INTEGER NOT NULL
          )""",
          """
          CREATE TABLE erase_requests (
              entity_type TEXT NOT NULL,
              entity_id TEXT NOT NULL,
              actor TEXT,
              requested_at INTEGER NOT NULL,
              PRIMARY KEY (entity_type, entity_id)
          )""",
          """
          CREATE TABLE fde_boxes (
              handle TEXT PRIMARY KEY,
              box_id TEXT NOT NULL,
              claimed_at INTEGER NOT NULL
          )""",
          """
          CREATE TABLE sync_offers (
              entity_type TEXT NOT NULL,
              entity_id TEXT NOT NULL,
              offered TEXT,
              offered_from TEXT,
              PRIMARY KEY (entity_type, entity_id)
          )""",
          """
          CREATE TABLE main_limits (
              file_max INTEGER NOT NULL
          )""",
          """
          CREATE TABLE materialized_files (
              id TEXT NOT NULL,
              content_hash TEXT NOT NULL,
              mode INTEGER NOT NULL,
              undecided INTEGER NOT NULL DEFAULT 0,
              PRIMARY KEY (id, content_hash, mode)
          )""",
          """
          CREATE TABLE fde_pairings (
              fde_id TEXT PRIMARY KEY REFERENCES fdes(id) ON DELETE CASCADE,
              public_key TEXT NOT NULL,
              token_name TEXT NOT NULL,
              created_at INTEGER NOT NULL
          )""",
          """
          CREATE TABLE project_grants (
              fde_id TEXT NOT NULL REFERENCES fdes(id) ON DELETE CASCADE,
              project TEXT NOT NULL,
              granted_at INTEGER NOT NULL,
              PRIMARY KEY (fde_id, project)
          )""",
          """
          CREATE TABLE sync_scope (
              kind TEXT NOT NULL CHECK (kind IN ('all', 'granted')),
              project TEXT
          )""",
          CATALOG,
          """
          CREATE TABLE compacted_entries (
              seq INTEGER PRIMARY KEY,
              entity_type TEXT NOT NULL,
              entity_id TEXT NOT NULL,
              rev TEXT NOT NULL
          )""",
          "CREATE INDEX idx_compacted_entries_entity ON compacted_entries(entity_type, entity_id)",
          """
          CREATE TABLE attention (
              person TEXT NOT NULL,
              conversation TEXT NOT NULL,
              minute INTEGER NOT NULL,
              channel TEXT NOT NULL
                  CHECK (channel IN ('terminal_input', 'post', 'review_act', 'focus')),
              PRIMARY KEY (person, conversation, minute, channel)
          ) WITHOUT ROWID""",
          "CREATE INDEX idx_attention_conversation ON attention(conversation)",
          """
          CREATE TABLE chat_sessions (
              id TEXT PRIMARY KEY,
              opener TEXT NOT NULL REFERENCES fdes(id) ON DELETE CASCADE,
              project TEXT NOT NULL,
              workspace TEXT NOT NULL,
              harness TEXT NOT NULL,
              mode TEXT NOT NULL,
              inside INTEGER NOT NULL,
              conversation TEXT,
              turn_open INTEGER NOT NULL DEFAULT 0,
              launched INTEGER NOT NULL DEFAULT 0,
              handed INTEGER NOT NULL DEFAULT 0,
              created_at INTEGER NOT NULL,
              ended_at INTEGER
          )""",
          "CREATE INDEX idx_chat_sessions_place ON chat_sessions(project, workspace)",
          "CREATE INDEX idx_chat_sessions_opener ON chat_sessions(opener)",
          """
          CREATE TABLE chat_items (
              session TEXT NOT NULL REFERENCES chat_sessions(id) ON DELETE CASCADE,
              seq INTEGER NOT NULL,
              kind TEXT NOT NULL,
              payload TEXT NOT NULL,
              at INTEGER NOT NULL,
              PRIMARY KEY (session, seq)
          ) WITHOUT ROWID""",
          "CREATE INDEX idx_chat_items_kind ON chat_items(session, kind, seq)",
          """
          CREATE TABLE preferences (
              person TEXT PRIMARY KEY REFERENCES fdes(id) ON DELETE CASCADE,
              session_form TEXT NOT NULL CHECK (session_form IN ('chat', 'terminal', 'both'))
          ) WITHOUT ROWID""",
          """
          CREATE TABLE session_usage (
              session_id TEXT PRIMARY KEY,
              conversation TEXT,
              highest_tokens_in INTEGER,
              highest_tokens_out INTEGER,
              highest_tokens_cache_read INTEGER,
              highest_tokens_cache_write INTEGER,
              highest_cost_usd REAL,
              given_tokens_in INTEGER,
              given_tokens_out INTEGER,
              given_tokens_cache_read INTEGER,
              given_tokens_cache_write INTEGER,
              given_cost_usd REAL
          ) WITHOUT ROWID""",
          "CREATE INDEX idx_session_usage_conversation ON session_usage(conversation)",
          """
          CREATE TABLE uncounted_runs (
              run_id TEXT PRIMARY KEY,
              spec_id TEXT
          ) WITHOUT ROWID""");

  /**
   * Every change to the schema since the baseline, one entry a version, the last {@value
   * #CURRENT_VERSION}. An entry is appended and never edited, moved or removed: a live database has
   * run the ones before it, and runs only those after its stamp.
   */
  static final List<Migration> MIGRATIONS =
      List.of(
          new Migration(
              1009,
              List.of(
                  """
                  CREATE TABLE commit_emails (
                      person TEXT NOT NULL REFERENCES fdes(id) ON DELETE CASCADE,
                      project TEXT NOT NULL,
                      email TEXT NOT NULL,
                      PRIMARY KEY (person, project)
                  ) WITHOUT ROWID""")),
          new Migration(
              1010,
              List.of(
                  """
                  CREATE TABLE channels (
                      id TEXT PRIMARY KEY,
                      name TEXT NOT NULL UNIQUE,
                      created_by TEXT NOT NULL,
                      client_id TEXT NOT NULL,
                      created_at INTEGER NOT NULL
                  )""",
                  "CREATE UNIQUE INDEX idx_channels_creator_client ON channels(created_by, client_id)",
                  """
                  CREATE TABLE channel_members (
                      channel_id TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
                      member_id TEXT NOT NULL,
                      kind TEXT NOT NULL CHECK (kind IN ('person', 'agent')),
                      name TEXT NOT NULL,
                      read_through INTEGER NOT NULL DEFAULT 0,
                      unread_above INTEGER NOT NULL DEFAULT 0,
                      joined_at INTEGER NOT NULL,
                      left_at INTEGER,
                      PRIMARY KEY (channel_id, member_id)
                  ) WITHOUT ROWID""",
                  "CREATE INDEX idx_channel_members_member"
                      + " ON channel_members(member_id, channel_id)",
                  """
                  CREATE TABLE threads (
                      id TEXT PRIMARY KEY,
                      channel_id TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
                      title TEXT NOT NULL DEFAULT '',
                      visibility TEXT NOT NULL CHECK (visibility IN ('channel', 'restricted')),
                      owner_id TEXT NOT NULL,
                      client_id TEXT,
                      last_seq INTEGER NOT NULL,
                      last_author_id TEXT NOT NULL,
                      last_text TEXT NOT NULL,
                      last_at INTEGER NOT NULL,
                      activity INTEGER NOT NULL,
                      created_at INTEGER NOT NULL
                  )""",
                  "CREATE UNIQUE INDEX idx_threads_channel_activity ON threads(channel_id, activity)",
                  "CREATE UNIQUE INDEX idx_threads_channel_client"
                      + " ON threads(channel_id, owner_id, client_id) WHERE client_id IS NOT NULL",
                  """
                  CREATE TABLE thread_participants (
                      thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
                      member_id TEXT NOT NULL,
                      since INTEGER NOT NULL,
                      PRIMARY KEY (thread_id, member_id)
                  ) WITHOUT ROWID""",
                  "CREATE INDEX idx_thread_participants_member"
                      + " ON thread_participants(member_id, thread_id)",
                  """
                  CREATE TABLE thread_reads (
                      thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
                      person_id TEXT NOT NULL,
                      seq INTEGER NOT NULL,
                      PRIMARY KEY (thread_id, person_id)
                  ) WITHOUT ROWID""",
                  """
                  CREATE TABLE messages (
                      thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
                      seq INTEGER NOT NULL,
                      author_id TEXT NOT NULL,
                      kind TEXT NOT NULL CHECK (kind IN ('text', 'steps', 'ask', 'answer', 'note')),
                      text TEXT,
                      client_id TEXT,
                      reply_when TEXT CHECK (reply_when IN ('now', 'after_this_step')),
                      at INTEGER NOT NULL,
                      event INTEGER NOT NULL,
                      PRIMARY KEY (thread_id, seq)
                  ) WITHOUT ROWID""",
                  "CREATE UNIQUE INDEX idx_messages_thread_client"
                      + " ON messages(thread_id, author_id, client_id) WHERE client_id IS NOT NULL",
                  """
                  CREATE TABLE stream_events (
                      seq INTEGER PRIMARY KEY AUTOINCREMENT,
                      channel_id TEXT NOT NULL,
                      thread_id TEXT,
                      person_id TEXT,
                      type TEXT NOT NULL,
                      payload TEXT NOT NULL,
                      at INTEGER NOT NULL
                  )""",
                  "CREATE TRIGGER fdes_left_channels AFTER DELETE ON fdes BEGIN"
                      + " UPDATE channel_members SET name = COALESCE(NULLIF(OLD.display_name, ''),"
                      + " OLD.handle), left_at = COALESCE(left_at, "
                      + NOW
                      + ") WHERE member_id = OLD.id;"
                      + " DELETE FROM thread_participants WHERE member_id = OLD.id; END")),
          new Migration(
              1011,
              List.of(
                  "ALTER TABLE threads ADD COLUMN agent TEXT",
                  "ALTER TABLE threads ADD COLUMN direct TEXT NOT NULL DEFAULT 'participants'"
                      + " CHECK (direct IN ('owner', 'participants'))",
                  "ALTER TABLE messages ADD COLUMN mentions TEXT")),
          new Migration(
              1012,
              List.of(
                  "ALTER TABLE chat_sessions ADD COLUMN thread_id TEXT",
                  "CREATE UNIQUE INDEX idx_chat_sessions_thread ON chat_sessions(thread_id)"
                      + " WHERE thread_id IS NOT NULL AND ended_at IS NULL",
                  "ALTER TABLE threads ADD COLUMN agent_handed INTEGER NOT NULL DEFAULT 0",
                  "CREATE INDEX idx_threads_agent ON threads(agent) WHERE agent IS NOT NULL",
                  "ALTER TABLE messages ADD COLUMN turn INTEGER",
                  "ALTER TABLE messages ADD COLUMN steps INTEGER",
                  "ALTER TABLE messages ADD COLUMN seconds INTEGER",
                  """
                  CREATE TABLE thread_turns (
                      thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
                      turn INTEGER NOT NULL,
                      agent TEXT NOT NULL,
                      session TEXT NOT NULL,
                      handed_from INTEGER NOT NULL,
                      handed_to INTEGER NOT NULL,
                      first_item INTEGER,
                      last_item INTEGER,
                      since INTEGER NOT NULL,
                      ended_at INTEGER,
                      steps INTEGER,
                      tokens_in INTEGER,
                      tokens_out INTEGER,
                      cost_usd REAL,
                      duration_ms INTEGER,
                      PRIMARY KEY (thread_id, turn)
                  ) WITHOUT ROWID""",
                  "CREATE UNIQUE INDEX idx_thread_turns_open ON thread_turns(thread_id)"
                      + " WHERE ended_at IS NULL",
                  "CREATE INDEX idx_thread_turns_session ON thread_turns(session)"
                      + " WHERE ended_at IS NULL")),
          new Migration(1013, List.of("ALTER TABLE messages ADD COLUMN detail TEXT")),
          new Migration(
              1014,
              List.of(
                  "ALTER TABLE threads ADD COLUMN computer_project TEXT",
                  "ALTER TABLE threads ADD COLUMN computer_workspace TEXT")),
          new Migration(
              1015,
              List.of(
                  "UPDATE threads SET direct = 'owner'",
                  "ALTER TABLE threads ADD COLUMN direct_since INTEGER NOT NULL DEFAULT 0")),
          new Migration(
              1016,
              List.of(
                  """
                  CREATE TABLE thread_tasks (
                      thread_id TEXT PRIMARY KEY REFERENCES threads(id) ON DELETE CASCADE,
                      channel_id TEXT NOT NULL,
                      stage TEXT NOT NULL CHECK (stage IN ('ready','in_progress','in_review','done','dropped')),
                      stage_at INTEGER NOT NULL,
                      board_order INTEGER GENERATED ALWAYS AS (CASE stage WHEN 'ready' THEN 3
                          WHEN 'in_progress' THEN 2 WHEN 'in_review' THEN 1 WHEN 'done' THEN 0 END) VIRTUAL,
                      accountable TEXT NOT NULL,
                      needs TEXT,
                      limit_cents INTEGER,
                      limit_seconds INTEGER,
                      claimant TEXT,
                      claim_token TEXT,
                      claim_client_id TEXT,
                      claimed_at INTEGER,
                      claim_lapses_at INTEGER,
                      CHECK ((claimant IS NULL) = (stage <> 'in_progress')),
                      CHECK ((claimant IS NULL) = (claim_token IS NULL))
                  ) WITHOUT ROWID""",
                  "CREATE INDEX idx_thread_tasks_board"
                      + " ON thread_tasks(channel_id, board_order, stage_at, thread_id)"
                      + " WHERE board_order IS NOT NULL",
                  "CREATE INDEX idx_thread_tasks_lapse ON thread_tasks(claim_lapses_at)"
                      + " WHERE claim_lapses_at IS NOT NULL AND needs IS NULL",
                  """
                  CREATE TABLE task_waits (
                      thread_id TEXT NOT NULL REFERENCES thread_tasks(thread_id) ON DELETE CASCADE,
                      waits_for TEXT NOT NULL REFERENCES thread_tasks(thread_id) ON DELETE CASCADE,
                      PRIMARY KEY (thread_id, waits_for)
                  ) WITHOUT ROWID""",
                  "CREATE INDEX idx_task_waits_target ON task_waits(waits_for)")),
          new Migration(
              1017,
              Stream.concat(
                      Stream.of(
                          """
                  CREATE TABLE inbox_items (
                      id TEXT PRIMARY KEY,
                      person_id TEXT NOT NULL REFERENCES fdes(id) ON DELETE CASCADE,
                      thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
                      channel_id TEXT NOT NULL,
                      cause TEXT NOT NULL CHECK (cause IN ('ask', 'needs', 'review', 'mention')),
                      ask_seq INTEGER NOT NULL DEFAULT 0,
                      kind TEXT NOT NULL CHECK (kind IN ('ask', 'approval', 'review', 'waits', 'mention')),
                      message_seq INTEGER,
                      text TEXT NOT NULL,
                      options TEXT,
                      at INTEGER NOT NULL,
                      snoozed_until INTEGER,
                      snoozed_to_reply INTEGER NOT NULL DEFAULT 0 CHECK (snoozed_to_reply IN (0, 1)),
                      open INTEGER GENERATED ALWAYS AS
                          (snoozed_until IS NULL AND snoozed_to_reply = 0) VIRTUAL,
                      CHECK (snoozed_until IS NULL OR snoozed_to_reply = 0)
                  )""",
                          "CREATE UNIQUE INDEX idx_inbox_items_cause"
                              + " ON inbox_items(person_id, thread_id, cause, ask_seq)",
                          "CREATE INDEX idx_inbox_items_person ON inbox_items(person_id, open, at, id)",
                          "CREATE INDEX idx_inbox_items_wake ON inbox_items(snoozed_until, id)"
                              + " WHERE snoozed_until IS NOT NULL",
                          "CREATE INDEX idx_inbox_items_reply ON inbox_items(thread_id)"
                              + " WHERE snoozed_to_reply = 1"),
                      InboxItems.BACKFILL.stream())
                  .toList()),
          new Migration(
              1018,
              List.of(
                  """
                  CREATE TABLE thread_computers (
                      thread_id TEXT PRIMARY KEY REFERENCES threads(id) ON DELETE CASCADE,
                      project TEXT NOT NULL,
                      workspace TEXT NOT NULL,
                      state TEXT NOT NULL
                          CHECK (state IN ('starting', 'running', 'stopped', 'failed', 'gone')),
                      template_version TEXT,
                      reason TEXT,
                      shared INTEGER NOT NULL DEFAULT 0 CHECK (shared IN (0, 1)),
                      since INTEGER NOT NULL,
                      attempt INTEGER NOT NULL DEFAULT 0,
                      kept_told INTEGER
                  ) WITHOUT ROWID""",
                  "CREATE UNIQUE INDEX idx_thread_computers_name"
                      + " ON thread_computers(project, workspace) WHERE shared = 0 AND state <> 'gone'",
                  "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
                      + " SELECT id, computer_project, computer_workspace, 'running', 1, "
                      + NOW
                      + " FROM threads"
                      + " WHERE computer_project IS NOT NULL AND computer_workspace IS NOT NULL")),
          new Migration(1019, EnvironmentStore.MIGRATION),
          new Migration(1020, TemplateEdits.MIGRATION),
          new Migration(
              1021,
              List.of(
                  """
          CREATE TABLE switch_crossing (
              id INTEGER PRIMARY KEY CHECK (id = 1),
              at INTEGER NOT NULL
          )""",
                  """
          CREATE TABLE switch_projects (
              project TEXT PRIMARY KEY,
              created_at INTEGER NOT NULL
          ) WITHOUT ROWID""",
                  """
          CREATE TABLE switched_projects (
              project TEXT PRIMARY KEY,
              channel_id TEXT NOT NULL,
              at INTEGER NOT NULL
          ) WITHOUT ROWID""",
                  """
          CREATE TABLE switched_workspaces (
              project TEXT NOT NULL,
              workspace TEXT NOT NULL,
              owner_id TEXT NOT NULL,
              thread_id TEXT NOT NULL,
              at INTEGER NOT NULL,
              PRIMARY KEY (project, workspace)
          ) WITHOUT ROWID""",
                  """
          CREATE TABLE switch_settled (
              id INTEGER PRIMARY KEY CHECK (id = 1),
              at INTEGER NOT NULL
          )""",
                  "INSERT INTO switch_crossing (id, at) VALUES (1, " + NOW + ")",
                  "INSERT INTO switch_projects (project, created_at) SELECT name, created_at FROM"
                      + " projects",
                  "INSERT INTO switch_settled (id, at) SELECT 1, "
                      + NOW
                      + " WHERE NOT EXISTS (SELECT 1 FROM switch_projects)")),
          new Migration(
              1022,
              List.of(
                  "ALTER TABLE channels ADD COLUMN default_agent TEXT",
                  """
                  CREATE TABLE thread_agents (
                      thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
                      agent TEXT NOT NULL,
                      handed INTEGER NOT NULL DEFAULT 0,
                      joined_at INTEGER NOT NULL,
                      PRIMARY KEY (thread_id, agent)
                  ) WITHOUT ROWID""",
                  "INSERT INTO thread_agents (thread_id, agent, handed, joined_at)"
                      + " SELECT id, agent, agent_handed, created_at"
                      + " FROM threads WHERE agent IS NOT NULL",
                  "ALTER TABLE messages ADD COLUMN target_agents TEXT",
                  "DROP INDEX idx_chat_sessions_thread",
                  "CREATE UNIQUE INDEX idx_chat_sessions_thread_harness"
                      + " ON chat_sessions(thread_id, harness)"
                      + " WHERE thread_id IS NOT NULL AND ended_at IS NULL",
                  """
                  CREATE TABLE default_template (
                      id INTEGER PRIMARY KEY CHECK (id = 1),
                      project TEXT NOT NULL,
                      template_current TEXT
                  ) WITHOUT ROWID""")),
          new Migration(
              1023,
              List.of(
                  "DROP TRIGGER IF EXISTS specs_born",
                  "DROP TRIGGER IF EXISTS specs_moved",
                  "DROP TRIGGER IF EXISTS runs_counted",
                  "DROP TRIGGER IF EXISTS runs_recounted_from",
                  "DROP TRIGGER IF EXISTS runs_recounted_into",
                  "DROP TABLE IF EXISTS run_delivered_messages",
                  "DROP TABLE IF EXISTS room_guard",
                  "DROP TABLE IF EXISTS run_principals",
                  "DROP TABLE IF EXISTS run_credentials",
                  "DROP TABLE IF EXISTS runs",
                  "DROP TABLE IF EXISTS review_findings",
                  "DROP TABLE IF EXISTS review_stages",
                  "DROP TABLE IF EXISTS reviews",
                  "DROP TABLE IF EXISTS room_messages",
                  "DROP TABLE IF EXISTS rooms",
                  "DROP TABLE IF EXISTS spec_dependencies",
                  "DROP TABLE IF EXISTS spec_repos",
                  "DROP TABLE IF EXISTS spec_content",
                  "DROP TABLE IF EXISTS slack_threads",
                  "DROP TABLE IF EXISTS specs",
                  "DROP TABLE IF EXISTS container_leases",
                  "DROP TABLE IF EXISTS session_usage",
                  "DROP TABLE IF EXISTS uncounted_runs",
                  "DROP TABLE IF EXISTS attention",
                  "DROP TABLE IF EXISTS events",
                  "DROP TABLE IF EXISTS change_log",
                  "DROP TABLE IF EXISTS change_heads",
                  "DROP TABLE IF EXISTS sync_conflicts",
                  "DROP TABLE IF EXISTS sync_health",
                  "DROP TABLE IF EXISTS sync_state",
                  "DROP TABLE IF EXISTS sync_offers",
                  "DROP TABLE IF EXISTS sync_scope",
                  "DROP TABLE IF EXISTS compacted_entries",
                  "DROP TABLE IF EXISTS erase_requests",
                  "DROP TABLE IF EXISTS fde_boxes",
                  "DROP TABLE IF EXISTS main_limits",
                  "DROP TABLE IF EXISTS fde_pairings",
                  "DROP TABLE IF EXISTS box_credential",
                  "DELETE FROM chat_sessions WHERE thread_id IS NULL")),
          new Migration(
              1024,
              List.of(
                  "ALTER TABLE catalog ADD COLUMN name TEXT",
                  "ALTER TABLE thread_computers ADD COLUMN ended_verb TEXT"
                      + " CHECK (ended_verb IS NULL OR ended_verb IN ('stop', 'delete'))",
                  "ALTER TABLE thread_computers ADD COLUMN ended_reason TEXT",
                  "CREATE INDEX idx_thread_tasks_global_board"
                      + " ON thread_tasks(board_order, stage_at, thread_id)"
                      + " WHERE board_order IS NOT NULL",
                  "CREATE INDEX idx_thread_tasks_open_accountable"
                      + " ON thread_tasks(accountable, thread_id)"
                      + " WHERE board_order > 0",
                  "CREATE INDEX idx_thread_tasks_open_claimant"
                      + " ON thread_tasks(claimant, thread_id)"
                      + " WHERE claimant IS NOT NULL AND board_order > 0",
                  "CREATE INDEX idx_thread_computers_up"
                      + " ON thread_computers(state, thread_id)"
                      + " WHERE state IN ('starting', 'running')")),
          new Migration(
              1025,
              List.of(
                  """
                  CREATE TABLE runners (
                      id TEXT PRIMARY KEY,
                      name TEXT NOT NULL,
                      kind TEXT NOT NULL CHECK (kind IN ('cloud_incus', 'personal_mac')),
                      owner_id TEXT REFERENCES fdes(id) ON DELETE CASCADE,
                      token_hash TEXT NOT NULL UNIQUE,
                      os TEXT NOT NULL DEFAULT '',
                      arch TEXT NOT NULL DEFAULT '',
                      capabilities_json TEXT NOT NULL DEFAULT '{}',
                      status TEXT NOT NULL DEFAULT 'offline'
                          CHECK (status IN ('online', 'offline', 'draining')),
                      last_seen INTEGER,
                      active_computers INTEGER NOT NULL DEFAULT 0,
                      max_computers INTEGER NOT NULL DEFAULT 16,
                      created_by TEXT NOT NULL,
                      created_at INTEGER NOT NULL,
                      revoked_at INTEGER,
                      CHECK ((kind = 'personal_mac' AND owner_id IS NOT NULL)
                          OR (kind = 'cloud_incus' AND owner_id IS NULL))
                  )""",
                  "CREATE INDEX idx_runners_kind_status ON runners(kind, status)"
                      + " WHERE revoked_at IS NULL",
                  "CREATE INDEX idx_runners_owner ON runners(owner_id)"
                      + " WHERE owner_id IS NOT NULL AND revoked_at IS NULL",
                  "ALTER TABLE thread_computers ADD COLUMN runner_id TEXT"
                      + " REFERENCES runners(id) ON DELETE SET NULL")),
          new Migration(
              1026,
              List.of(
                  "ALTER TABLE channels ADD COLUMN agents_paused INTEGER NOT NULL DEFAULT 0"
                      + " CHECK (agents_paused IN (0, 1))",
                  """
                  CREATE TABLE routines (
                      id TEXT PRIMARY KEY,
                      slug TEXT NOT NULL UNIQUE,
                      name TEXT NOT NULL,
                      description TEXT NOT NULL DEFAULT '',
                      enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
                      trigger_kind TEXT NOT NULL CHECK (trigger_kind IN ('schedule', 'webhook', 'manual')),
                      schedule_cron TEXT,
                      timezone TEXT NOT NULL DEFAULT 'UTC',
                      webhook_secret_hash TEXT,
                      channel_id TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
                      owner_id TEXT REFERENCES fdes(id) ON DELETE SET NULL,
                      agent TEXT NOT NULL,
                      prompt TEXT NOT NULL,
                      thread_mode TEXT NOT NULL DEFAULT 'new_thread'
                          CHECK (thread_mode IN ('new_thread', 'reuse_thread')),
                      thread_id TEXT REFERENCES threads(id) ON DELETE SET NULL,
                      budget_cents INTEGER NOT NULL DEFAULT 500 CHECK (budget_cents >= 0),
                      approval_policy TEXT NOT NULL DEFAULT 'ask_outbound'
                          CHECK (approval_policy IN ('auto', 'ask_blueprint', 'ask_outbound', 'ask_all')),
                      next_run_at INTEGER,
                      last_run_at INTEGER,
                      created_by TEXT NOT NULL,
                      created_at INTEGER NOT NULL,
                      updated_at INTEGER NOT NULL
                  )""",
                  "CREATE INDEX idx_routines_due"
                      + " ON routines(next_run_at, id)"
                      + " WHERE enabled = 1 AND trigger_kind = 'schedule' AND next_run_at IS NOT NULL",
                  "CREATE INDEX idx_routines_channel ON routines(channel_id)",
                  """
                  CREATE TABLE routine_runs (
                      id TEXT PRIMARY KEY,
                      routine_id TEXT NOT NULL REFERENCES routines(id) ON DELETE CASCADE,
                      trigger_source TEXT NOT NULL,
                      thread_id TEXT REFERENCES threads(id) ON DELETE SET NULL,
                      status TEXT NOT NULL
                          CHECK (status IN ('queued', 'running', 'waiting_approval', 'completed',
                                            'failed', 'budget_exceeded', 'cancelled')),
                      cost_cents INTEGER NOT NULL DEFAULT 0 CHECK (cost_cents >= 0),
                      summary TEXT,
                      error TEXT,
                      started_at INTEGER NOT NULL,
                      ended_at INTEGER
                  )""",
                  "CREATE INDEX idx_routine_runs_routine"
                      + " ON routine_runs(routine_id, started_at DESC, id DESC)",
                  "CREATE INDEX idx_routine_runs_active"
                      + " ON routine_runs(routine_id)"
                      + " WHERE status IN ('queued', 'running', 'waiting_approval')",
                  "CREATE INDEX idx_routine_runs_thread"
                      + " ON routine_runs(thread_id, started_at DESC)"
                      + " WHERE thread_id IS NOT NULL",
                  """
                  CREATE TABLE company_seeds (
                      seed_key TEXT PRIMARY KEY,
                      seeded_at INTEGER NOT NULL
                  ) WITHOUT ROWID""",
                  """
                  CREATE TABLE skills (
                      id TEXT PRIMARY KEY,
                      slug TEXT NOT NULL UNIQUE,
                      name TEXT NOT NULL,
                      description TEXT NOT NULL DEFAULT '',
                      version INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1),
                      content_md TEXT NOT NULL,
                      content_sha256 TEXT NOT NULL,
                      auto_attach INTEGER NOT NULL DEFAULT 0 CHECK (auto_attach IN (0, 1)),
                      created_by TEXT NOT NULL,
                      updated_by TEXT NOT NULL,
                      created_at INTEGER NOT NULL,
                      updated_at INTEGER NOT NULL
                  )""",
                  "CREATE INDEX idx_skills_auto_attach ON skills(slug) WHERE auto_attach = 1",
                  """
                  CREATE TABLE integrations (
                      id TEXT PRIMARY KEY,
                      slug TEXT NOT NULL UNIQUE,
                      name TEXT NOT NULL,
                      kind TEXT NOT NULL CHECK (kind IN ('mcp_stdio', 'mcp_http')),
                      enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
                      transport_json TEXT NOT NULL,
                      secrets_enc BLOB,
                      tool_policies_json TEXT NOT NULL DEFAULT '{}',
                      auto_attach INTEGER NOT NULL DEFAULT 0 CHECK (auto_attach IN (0, 1)),
                      created_by TEXT NOT NULL,
                      updated_by TEXT NOT NULL,
                      created_at INTEGER NOT NULL,
                      updated_at INTEGER NOT NULL
                  )""",
                  "CREATE INDEX idx_integrations_auto_attach"
                      + " ON integrations(slug) WHERE enabled = 1 AND auto_attach = 1",
                  """
                  CREATE TABLE channel_skills (
                      channel_id TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
                      skill_id TEXT NOT NULL REFERENCES skills(id) ON DELETE CASCADE,
                      attached_by TEXT NOT NULL,
                      attached_at INTEGER NOT NULL,
                      PRIMARY KEY (channel_id, skill_id)
                  ) WITHOUT ROWID""",
                  """
                  CREATE TABLE channel_integrations (
                      channel_id TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
                      integration_id TEXT NOT NULL REFERENCES integrations(id) ON DELETE CASCADE,
                      tool_policies_override_json TEXT,
                      attached_by TEXT NOT NULL,
                      attached_at INTEGER NOT NULL,
                      PRIMARY KEY (channel_id, integration_id)
                  ) WITHOUT ROWID""")),
          new Migration(
              1027,
              List.of(
                  """
                  CREATE TABLE thread_checkpoints (
                      id TEXT PRIMARY KEY,
                      thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
                      snapshot_name TEXT NOT NULL,
                      kind TEXT NOT NULL CHECK (kind IN ('manual', 'auto_pre_turn', 'pre_restore')),
                      label TEXT NOT NULL DEFAULT '',
                      git_head TEXT,
                      turn_id TEXT,
                      created_by TEXT NOT NULL,
                      created_at INTEGER NOT NULL,
                      UNIQUE (thread_id, snapshot_name)
                  )""",
                  "CREATE INDEX idx_thread_checkpoints_thread"
                      + " ON thread_checkpoints(thread_id, created_at DESC, id DESC)",
                  "CREATE INDEX idx_thread_checkpoints_thread_kind"
                      + " ON thread_checkpoints(thread_id, kind, created_at DESC, id DESC)")),
          new Migration(
              1028,
              List.of(
                  "ALTER TABLE catalog ADD COLUMN logo BLOB",
                  "ALTER TABLE catalog ADD COLUMN logo_etag TEXT",
                  """
                  CREATE TABLE terminal_session_titles (
                      thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
                      session_name TEXT NOT NULL,
                      title TEXT NOT NULL,
                      updated_at INTEGER NOT NULL,
                      PRIMARY KEY (thread_id, session_name)
                  ) WITHOUT ROWID""")),
          new Migration(
              1029,
              List.of(
                  """
                  CREATE TABLE inbox_items_v1029 (
                      id TEXT PRIMARY KEY,
                      person_id TEXT NOT NULL REFERENCES fdes(id) ON DELETE CASCADE,
                      thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
                      channel_id TEXT NOT NULL,
                      cause TEXT NOT NULL CHECK (cause IN ('ask', 'needs', 'review', 'mention')),
                      ask_seq INTEGER NOT NULL DEFAULT 0,
                      kind TEXT NOT NULL CHECK (kind IN ('ask', 'approval', 'review', 'waits', 'mention')),
                      message_seq INTEGER,
                      text TEXT NOT NULL,
                      options TEXT,
                      at INTEGER NOT NULL,
                      state TEXT NOT NULL DEFAULT 'open' CHECK (state IN ('open', 'snoozed', 'done')),
                      snoozed_until INTEGER,
                      snoozed_to_reply INTEGER NOT NULL DEFAULT 0 CHECK (snoozed_to_reply IN (0, 1)),
                      done_at INTEGER,
                      open INTEGER GENERATED ALWAYS AS (state = 'open') VIRTUAL,
                      CHECK (snoozed_until IS NULL OR snoozed_to_reply = 0),
                      CHECK ((state = 'done' AND done_at IS NOT NULL AND snoozed_until IS NULL AND snoozed_to_reply = 0)
                          OR (state = 'snoozed' AND done_at IS NULL AND (snoozed_until IS NOT NULL OR snoozed_to_reply = 1))
                          OR (state = 'open' AND done_at IS NULL AND snoozed_until IS NULL AND snoozed_to_reply = 0))
                  )""",
                  """
                  INSERT INTO inbox_items_v1029
                      (id, person_id, thread_id, channel_id, cause, ask_seq, kind, message_seq,
                       text, options, at, state, snoozed_until, snoozed_to_reply, done_at)
                  SELECT id, person_id, thread_id, channel_id, cause, ask_seq, kind, message_seq,
                         text, options, at,
                         CASE WHEN snoozed_until IS NULL AND snoozed_to_reply = 0
                              THEN 'open' ELSE 'snoozed' END,
                         snoozed_until, snoozed_to_reply, NULL
                  FROM inbox_items""",
                  "DROP TABLE inbox_items",
                  "ALTER TABLE inbox_items_v1029 RENAME TO inbox_items",
                  "CREATE UNIQUE INDEX idx_inbox_items_cause"
                      + " ON inbox_items(person_id, thread_id, cause, ask_seq)"
                      + " WHERE state != 'done'",
                  "CREATE INDEX idx_inbox_items_person"
                      + " ON inbox_items(person_id, open DESC, at DESC, id DESC)"
                      + " WHERE state != 'done'",
                  "CREATE INDEX idx_inbox_person_done"
                      + " ON inbox_items(person_id, done_at DESC, id DESC)"
                      + " WHERE state = 'done'",
                  "CREATE INDEX idx_inbox_person_scope"
                      + " ON inbox_items(person_id, channel_id, thread_id)",
                  "CREATE INDEX idx_inbox_items_wake ON inbox_items(snoozed_until, id)"
                      + " WHERE snoozed_until IS NOT NULL",
                  "CREATE INDEX idx_inbox_items_reply ON inbox_items(thread_id)"
                      + " WHERE snoozed_to_reply = 1")),
          new Migration(
              1030,
              List.of(
                  """
                  CREATE TABLE channels_v1030 (
                      id TEXT PRIMARY KEY,
                      name TEXT NOT NULL,
                      created_by TEXT NOT NULL,
                      client_id TEXT NOT NULL,
                      created_at INTEGER NOT NULL,
                      default_agent TEXT,
                      agents_paused INTEGER NOT NULL DEFAULT 0 CHECK (agents_paused IN (0, 1)),
                      archived_at INTEGER
                  )""",
                  """
                  INSERT INTO channels_v1030
                      (id, name, created_by, client_id, created_at, default_agent, agents_paused,
                       archived_at)
                  SELECT id, name, created_by, client_id, created_at, default_agent, agents_paused,
                         NULL
                  FROM channels""",
                  "DROP TABLE channels",
                  "ALTER TABLE channels_v1030 RENAME TO channels",
                  "CREATE UNIQUE INDEX idx_channels_creator_client"
                      + " ON channels(created_by, client_id)",
                  "CREATE UNIQUE INDEX idx_channels_active_name"
                      + " ON channels(name) WHERE archived_at IS NULL",
                  "ALTER TABLE channel_members ADD COLUMN notifications TEXT NOT NULL DEFAULT 'all'"
                      + " CHECK (notifications IN ('all', 'needs_you', 'none'))",
                  "ALTER TABLE channel_members ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0"
                      + " CHECK (pinned IN (0, 1))",
                  "ALTER TABLE channel_members ADD COLUMN pinned_at INTEGER",
                  "ALTER TABLE thread_reads ADD COLUMN done_at INTEGER",
                  "ALTER TABLE threads ADD COLUMN open_ask_to TEXT",
                  """
                  UPDATE threads
                  SET open_ask_to = (
                      SELECT json_extract(o.detail, '$.ask.to')
                      FROM thread_turns u
                      JOIN messages o
                        ON o.thread_id = u.thread_id AND o.seq > u.handed_to AND o.turn = u.turn
                      WHERE u.thread_id = threads.id AND u.ended_at IS NULL AND %s
                      ORDER BY o.seq ASC
                      LIMIT 1
                  )
                  WHERE EXISTS (
                      SELECT 1 FROM thread_turns u
                      WHERE u.thread_id = threads.id AND u.ended_at IS NULL
                  )"""
                      .formatted(AskDetail.open("o")),
                  "CREATE INDEX idx_threads_open_ask"
                      + " ON threads(channel_id, open_ask_to, id)"
                      + " WHERE open_ask_to IS NOT NULL",
                  "CREATE INDEX idx_thread_tasks_needs"
                      + " ON thread_tasks(channel_id, needs, thread_id)"
                      + " WHERE needs IS NOT NULL")),
          new Migration(
              1031,
              List.of(
                  "ALTER TABLE threads ADD COLUMN parent_thread_id TEXT"
                      + " REFERENCES threads(id) ON DELETE SET NULL",
                  "ALTER TABLE threads ADD COLUMN spawn_depth INTEGER NOT NULL DEFAULT 0"
                      + " CHECK (spawn_depth >= 0 AND spawn_depth <= 2)",
                  "ALTER TABLE threads ADD COLUMN cloak_override INTEGER"
                      + " CHECK (cloak_override IS NULL OR cloak_override IN (0, 1))",
                  "CREATE INDEX idx_threads_parent"
                      + " ON threads(parent_thread_id, created_at DESC, id DESC)"
                      + " WHERE parent_thread_id IS NOT NULL",
                  "ALTER TABLE thread_turns ADD COLUMN wake_id TEXT",
                  "ALTER TABLE catalog ADD COLUMN cloak_default INTEGER NOT NULL DEFAULT 0"
                      + " CHECK (cloak_default IN (0, 1))",
                  "ALTER TABLE catalog ADD COLUMN rl_opt_in INTEGER NOT NULL DEFAULT 0"
                      + " CHECK (rl_opt_in IN (0, 1))")),
          new Migration(
              1032,
              List.of(
                  """
                  CREATE TABLE agent_wakes (
                      id TEXT PRIMARY KEY,
                      agent_id TEXT NOT NULL,
                      thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
                      trigger_kind TEXT NOT NULL
                          CHECK (trigger_kind IN ('schedule', 'event', 'webhook', 'manual', 'child_settled')),
                      coalesce_key TEXT,
                      payload_json TEXT NOT NULL DEFAULT '{}',
                      status TEXT NOT NULL DEFAULT 'pending'
                          CHECK (status IN ('pending', 'running', 'done', 'skipped_precheck', 'failed', 'dead_letter')),
                      attempt INTEGER NOT NULL DEFAULT 0 CHECK (attempt >= 0),
                      max_attempts INTEGER NOT NULL DEFAULT 3 CHECK (max_attempts >= 1),
                      available_at INTEGER NOT NULL,
                      lease_until INTEGER,
                      lease_owner TEXT,
                      last_error TEXT,
                      created_at INTEGER NOT NULL,
                      updated_at INTEGER NOT NULL
                  )""",
                  "CREATE UNIQUE INDEX idx_agent_wakes_coalesce"
                      + " ON agent_wakes(agent_id, coalesce_key)"
                      + " WHERE status = 'pending' AND coalesce_key IS NOT NULL",
                  "CREATE UNIQUE INDEX idx_agent_wakes_running"
                      + " ON agent_wakes(agent_id)"
                      + " WHERE status = 'running'",
                  "CREATE INDEX idx_agent_wakes_due"
                      + " ON agent_wakes(available_at, id)"
                      + " WHERE status = 'pending'",
                  "CREATE INDEX idx_agent_wakes_lease"
                      + " ON agent_wakes(lease_until)"
                      + " WHERE status = 'running'",
                  "CREATE INDEX idx_agent_wakes_thread"
                      + " ON agent_wakes(thread_id, created_at, id)",
                  "ALTER TABLE routines ADD COLUMN precheck_command TEXT",
                  "ALTER TABLE routines ADD COLUMN silent_on_noop INTEGER NOT NULL DEFAULT 1"
                      + " CHECK (silent_on_noop IN (0, 1))",
                  "ALTER TABLE routines ADD COLUMN consecutive_failures INTEGER NOT NULL DEFAULT 0"
                      + " CHECK (consecutive_failures >= 0)",
                  "ALTER TABLE routines ADD COLUMN paused_reason TEXT")),
          new Migration(
              1033,
              List.of(
                  "ALTER TABLE routines ADD COLUMN runtime_kind TEXT NOT NULL DEFAULT 'harness'"
                      + " CHECK (runtime_kind IN ('harness', 'helios'))",
                  "ALTER TABLE routines ADD COLUMN model TEXT",
                  "ALTER TABLE routines ADD COLUMN cloak_mode TEXT NOT NULL DEFAULT 'inherit'"
                      + " CHECK (cloak_mode IN ('inherit', 'on', 'off'))",
                  "ALTER TABLE routines ADD COLUMN instructions_md TEXT",
                  "ALTER TABLE routines ADD COLUMN daily_budget_cents INTEGER NOT NULL DEFAULT 0"
                      + " CHECK (daily_budget_cents >= 0)",
                  "ALTER TABLE catalog ADD COLUMN daily_budget_cents INTEGER NOT NULL DEFAULT 0"
                      + " CHECK (daily_budget_cents >= 0)",
                  """
                  CREATE TABLE routine_triggers (
                      id TEXT PRIMARY KEY,
                      routine_id TEXT NOT NULL REFERENCES routines(id) ON DELETE CASCADE,
                      kind TEXT NOT NULL CHECK (kind IN ('schedule', 'event', 'webhook', 'manual')),
                      enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
                      schedule_cron TEXT,
                      timezone TEXT NOT NULL DEFAULT 'UTC',
                      next_run_at INTEGER,
                      event_type TEXT
                          CHECK (event_type IS NULL OR event_type IN ('thread.added', 'task.changed')),
                      event_channel_id TEXT REFERENCES channels(id) ON DELETE CASCADE,
                      event_stage TEXT,
                      webhook_secret_hash TEXT,
                      precheck_command TEXT,
                      prompt_override TEXT,
                      created_at INTEGER NOT NULL,
                      updated_at INTEGER NOT NULL
                  )""",
                  "CREATE INDEX idx_routine_triggers_routine"
                      + " ON routine_triggers(routine_id, created_at, id)",
                  "CREATE INDEX idx_routine_triggers_due"
                      + " ON routine_triggers(next_run_at, id)"
                      + " WHERE enabled = 1 AND kind = 'schedule' AND next_run_at IS NOT NULL",
                  "CREATE INDEX idx_routine_triggers_event"
                      + " ON routine_triggers(event_type, event_channel_id)"
                      + " WHERE enabled = 1 AND kind = 'event'",
                  "CREATE INDEX idx_routine_runs_started ON routine_runs(started_at)")),
          new Migration(
              1034,
              List.of(
                  "ALTER TABLE messages ADD COLUMN directed INTEGER"
                      + " CHECK (directed IS NULL OR directed IN (0, 1))",
                  "ALTER TABLE thread_agents ADD COLUMN priority_at INTEGER",
                  """
                  CREATE TABLE thread_queue_actions (
                      thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
                      person_id TEXT NOT NULL,
                      client_id TEXT NOT NULL,
                      action TEXT NOT NULL CHECK (action IN ('run_now', 'cancel')),
                      agent TEXT NOT NULL,
                      at INTEGER NOT NULL,
                      PRIMARY KEY (thread_id, person_id, client_id)
                  ) WITHOUT ROWID""")),
          new Migration(
              1035,
              List.of(
                  """
                  CREATE TABLE person_agent_auth (
                      person_id TEXT NOT NULL REFERENCES fdes(id) ON DELETE CASCADE,
                      harness TEXT NOT NULL,
                      signed_out_at INTEGER,
                      PRIMARY KEY (person_id, harness)
                  ) WITHOUT ROWID""",
                  "ALTER TABLE thread_turns ADD COLUMN billing_source TEXT"
                      + " CHECK (billing_source IS NULL"
                      + " OR billing_source IN ('subscription', 'api_key'))",
                  "ALTER TABLE routine_runs ADD COLUMN billing_source TEXT"
                      + " CHECK (billing_source IS NULL"
                      + " OR billing_source IN ('subscription', 'api_key'))")),
          new Migration(
              1036,
              List.of(
                  """
                  CREATE TABLE inbox_items_v1036 (
                      id TEXT PRIMARY KEY,
                      person_id TEXT NOT NULL REFERENCES fdes(id) ON DELETE CASCADE,
                      thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
                      channel_id TEXT NOT NULL,
                      cause TEXT NOT NULL
                          CHECK (cause IN ('ask', 'needs', 'review', 'mention', 'agent_paused')),
                      ask_seq INTEGER NOT NULL DEFAULT 0,
                      kind TEXT NOT NULL
                          CHECK (kind IN ('ask', 'approval', 'review', 'waits', 'mention',
                                          'agent_paused')),
                      message_seq INTEGER,
                      text TEXT NOT NULL,
                      options TEXT,
                      detail TEXT CHECK (detail IS NULL OR json_valid(detail)),
                      at INTEGER NOT NULL,
                      state TEXT NOT NULL DEFAULT 'open' CHECK (state IN ('open', 'snoozed', 'done')),
                      snoozed_until INTEGER,
                      snoozed_to_reply INTEGER NOT NULL DEFAULT 0 CHECK (snoozed_to_reply IN (0, 1)),
                      done_at INTEGER,
                      open INTEGER GENERATED ALWAYS AS (state = 'open') VIRTUAL,
                      CHECK (snoozed_until IS NULL OR snoozed_to_reply = 0),
                      CHECK ((state = 'done' AND done_at IS NOT NULL AND snoozed_until IS NULL AND snoozed_to_reply = 0)
                          OR (state = 'snoozed' AND done_at IS NULL AND (snoozed_until IS NOT NULL OR snoozed_to_reply = 1))
                          OR (state = 'open' AND done_at IS NULL AND snoozed_until IS NULL AND snoozed_to_reply = 0))
                  )""",
                  """
                  INSERT INTO inbox_items_v1036
                      (id, person_id, thread_id, channel_id, cause, ask_seq, kind, message_seq,
                       text, options, detail, at, state, snoozed_until, snoozed_to_reply, done_at)
                  SELECT id, person_id, thread_id, channel_id, cause, ask_seq, kind, message_seq,
                         text, options, NULL, at, state, snoozed_until, snoozed_to_reply, done_at
                  FROM inbox_items""",
                  "DROP TABLE inbox_items",
                  "ALTER TABLE inbox_items_v1036 RENAME TO inbox_items",
                  "CREATE UNIQUE INDEX idx_inbox_items_cause"
                      + " ON inbox_items(person_id, thread_id, cause, ask_seq)"
                      + " WHERE state != 'done'",
                  "CREATE INDEX idx_inbox_items_person"
                      + " ON inbox_items(person_id, open DESC, at DESC, id DESC)"
                      + " WHERE state != 'done'",
                  "CREATE INDEX idx_inbox_person_done"
                      + " ON inbox_items(person_id, done_at DESC, id DESC)"
                      + " WHERE state = 'done'",
                  "CREATE INDEX idx_inbox_person_scope"
                      + " ON inbox_items(person_id, channel_id, thread_id)",
                  "CREATE INDEX idx_inbox_items_wake ON inbox_items(snoozed_until, id)"
                      + " WHERE snoozed_until IS NOT NULL",
                  "CREATE INDEX idx_inbox_items_reply ON inbox_items(thread_id)"
                      + " WHERE snoozed_to_reply = 1",
                  "CREATE INDEX idx_inbox_items_agent_paused ON inbox_items(cause)"
                      + " WHERE cause = 'agent_paused' AND state != 'done'",
                  """
                  CREATE TABLE routine_runs_v1036 (
                      id TEXT PRIMARY KEY,
                      routine_id TEXT NOT NULL REFERENCES routines(id) ON DELETE CASCADE,
                      trigger_source TEXT NOT NULL,
                      thread_id TEXT REFERENCES threads(id) ON DELETE SET NULL,
                      status TEXT NOT NULL
                          CHECK (status IN ('queued', 'running', 'waiting_approval', 'completed',
                                            'noop', 'skipped_precheck', 'failed', 'budget_exceeded',
                                            'cancelled')),
                      cost_cents INTEGER NOT NULL DEFAULT 0 CHECK (cost_cents >= 0),
                      summary TEXT,
                      error TEXT,
                      started_at INTEGER NOT NULL,
                      ended_at INTEGER,
                      billing_source TEXT
                          CHECK (billing_source IS NULL
                              OR billing_source IN ('subscription', 'api_key'))
                  )""",
                  """
                  INSERT INTO routine_runs_v1036
                      (id, routine_id, trigger_source, thread_id, status, cost_cents, summary,
                       error, started_at, ended_at, billing_source)
                  SELECT id, routine_id, trigger_source, thread_id, status, cost_cents, summary,
                         error, started_at, ended_at, billing_source
                  FROM routine_runs""",
                  "DROP TABLE routine_runs",
                  "ALTER TABLE routine_runs_v1036 RENAME TO routine_runs",
                  "CREATE INDEX idx_routine_runs_routine"
                      + " ON routine_runs(routine_id, started_at DESC, id DESC)",
                  "CREATE INDEX idx_routine_runs_active"
                      + " ON routine_runs(routine_id)"
                      + " WHERE status IN ('queued', 'running', 'waiting_approval')",
                  "CREATE INDEX idx_routine_runs_thread"
                      + " ON routine_runs(thread_id, started_at DESC)"
                      + " WHERE thread_id IS NOT NULL",
                  "CREATE INDEX idx_routine_runs_started ON routine_runs(started_at)",
                  """
                  CREATE TABLE routine_channel_grants (
                      id TEXT PRIMARY KEY,
                      routine_id TEXT NOT NULL REFERENCES routines(id) ON DELETE CASCADE,
                      channel_id TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
                      action TEXT NOT NULL CHECK (action IN ('post_message')),
                      granted_by TEXT REFERENCES fdes(id) ON DELETE SET NULL,
                      created_at INTEGER NOT NULL,
                      UNIQUE (routine_id, channel_id, action)
                  )""",
                  "CREATE INDEX idx_routine_channel_grants_routine"
                      + " ON routine_channel_grants(routine_id, created_at DESC, id DESC)",
                  "CREATE INDEX idx_routines_thread"
                      + " ON routines(thread_id, created_at, id) WHERE thread_id IS NOT NULL")),
          new Migration(
              1037,
              List.of(
                  "ALTER TABLE catalog ADD COLUMN agents_paused INTEGER NOT NULL DEFAULT 0"
                      + " CHECK (agents_paused IN (0, 1))",
                  "ALTER TABLE chat_sessions ADD COLUMN owner_agent TEXT",
                  "DROP INDEX idx_chat_sessions_thread_harness",
                  "CREATE UNIQUE INDEX idx_chat_sessions_thread_agent"
                      + " ON chat_sessions(thread_id, COALESCE(owner_agent, harness))"
                      + " WHERE thread_id IS NOT NULL AND ended_at IS NULL")),
          new Migration(
              1038,
              List.of(
                  """
                  CREATE TABLE threads_fts_map (
                      fts_rowid INTEGER PRIMARY KEY,
                      thread_id TEXT NOT NULL UNIQUE
                  )""",
                  """
                  CREATE VIEW threads_fts_source AS
                  SELECT f.fts_rowid, t.title
                  FROM threads_fts_map f
                  JOIN threads t ON t.id = f.thread_id""",
                  """
                  CREATE VIRTUAL TABLE threads_fts USING fts5(
                      title,
                      content='threads_fts_source',
                      content_rowid='fts_rowid',
                      tokenize='unicode61 remove_diacritics 2'
                  )""",
                  """
                  CREATE TRIGGER threads_fts_ai AFTER INSERT ON threads BEGIN
                      INSERT INTO threads_fts_map (thread_id) VALUES (NEW.id);
                      INSERT INTO threads_fts (rowid, title) VALUES (last_insert_rowid(), NEW.title);
                  END""",
                  """
                  CREATE TRIGGER threads_fts_ad AFTER DELETE ON threads BEGIN
                      INSERT INTO threads_fts (threads_fts, rowid, title)
                      SELECT 'delete', fts_rowid, OLD.title
                      FROM threads_fts_map WHERE thread_id = OLD.id;
                      DELETE FROM threads_fts_map WHERE thread_id = OLD.id;
                  END""",
                  """
                  CREATE TRIGGER threads_fts_au AFTER UPDATE OF title ON threads BEGIN
                      INSERT INTO threads_fts (threads_fts, rowid, title)
                      SELECT 'delete', fts_rowid, OLD.title
                      FROM threads_fts_map WHERE thread_id = OLD.id;
                      INSERT INTO threads_fts (rowid, title)
                      SELECT fts_rowid, NEW.title
                      FROM threads_fts_map WHERE thread_id = OLD.id;
                  END""",
                  "INSERT INTO threads_fts_map (thread_id) SELECT id FROM threads ORDER BY id",
                  "INSERT INTO threads_fts(threads_fts) VALUES('rebuild')",
                  """
                  CREATE TABLE messages_fts_map (
                      fts_rowid INTEGER PRIMARY KEY,
                      thread_id TEXT NOT NULL,
                      seq INTEGER NOT NULL,
                      UNIQUE (thread_id, seq)
                  )""",
                  """
                  CREATE VIEW messages_fts_source AS
                  SELECT f.fts_rowid, m.text
                  FROM messages_fts_map f
                  JOIN messages m ON m.thread_id = f.thread_id AND m.seq = f.seq""",
                  """
                  CREATE VIRTUAL TABLE messages_fts USING fts5(
                      text,
                      content='messages_fts_source',
                      content_rowid='fts_rowid',
                      tokenize='unicode61 remove_diacritics 2'
                  )""",
                  """
                  CREATE TRIGGER messages_fts_ai AFTER INSERT ON messages
                  WHEN NEW.kind = 'text' AND NEW.text IS NOT NULL AND NEW.text != '' BEGIN
                      INSERT INTO messages_fts_map (thread_id, seq)
                      VALUES (NEW.thread_id, NEW.seq);
                      INSERT INTO messages_fts (rowid, text)
                      VALUES (last_insert_rowid(), NEW.text);
                  END""",
                  """
                  CREATE TRIGGER messages_fts_ad AFTER DELETE ON messages
                  WHEN OLD.kind = 'text' AND OLD.text IS NOT NULL AND OLD.text != '' BEGIN
                      INSERT INTO messages_fts (messages_fts, rowid, text)
                      SELECT 'delete', fts_rowid, OLD.text
                      FROM messages_fts_map
                      WHERE thread_id = OLD.thread_id AND seq = OLD.seq;
                      DELETE FROM messages_fts_map
                      WHERE thread_id = OLD.thread_id AND seq = OLD.seq;
                  END""",
                  """
                  CREATE TRIGGER messages_fts_au AFTER UPDATE OF kind, text ON messages
                  WHEN (OLD.kind = 'text' AND OLD.text IS NOT NULL AND OLD.text != '')
                    OR (NEW.kind = 'text' AND NEW.text IS NOT NULL AND NEW.text != '') BEGIN
                      INSERT INTO messages_fts (messages_fts, rowid, text)
                      SELECT 'delete', fts_rowid, OLD.text
                      FROM messages_fts_map
                      WHERE OLD.kind = 'text' AND OLD.text IS NOT NULL AND OLD.text != ''
                        AND thread_id = OLD.thread_id AND seq = OLD.seq;
                      DELETE FROM messages_fts_map
                      WHERE OLD.kind = 'text' AND OLD.text IS NOT NULL AND OLD.text != ''
                        AND thread_id = OLD.thread_id AND seq = OLD.seq;
                      INSERT INTO messages_fts_map (thread_id, seq)
                      SELECT NEW.thread_id, NEW.seq
                      WHERE NEW.kind = 'text' AND NEW.text IS NOT NULL AND NEW.text != '';
                      INSERT INTO messages_fts (rowid, text)
                      SELECT fts_rowid, NEW.text
                      FROM messages_fts_map
                      WHERE NEW.kind = 'text' AND NEW.text IS NOT NULL AND NEW.text != ''
                        AND thread_id = NEW.thread_id AND seq = NEW.seq;
                  END""",
                  "INSERT INTO messages_fts_map (thread_id, seq)"
                      + " SELECT thread_id, seq FROM messages"
                      + " WHERE kind = 'text' AND text IS NOT NULL AND text != ''"
                      + " ORDER BY thread_id, seq",
                  "INSERT INTO messages_fts(messages_fts) VALUES('rebuild')")),
          new Migration(
              1039,
              List.of(
                  """
                  CREATE TABLE connector_oauth_apps (
                      provider TEXT PRIMARY KEY
                          CHECK (provider IN ('google_workspace', 'microsoft_365')),
                      client_id TEXT NOT NULL,
                      client_secret_enc BLOB,
                      tenant_id TEXT,
                      redirect_base_url TEXT,
                      updated_by TEXT NOT NULL,
                      updated_at INTEGER NOT NULL
                  )""",
                  """
                  CREATE TABLE connectors (
                      id TEXT PRIMARY KEY,
                      slug TEXT NOT NULL,
                      name TEXT NOT NULL,
                      scope TEXT NOT NULL CHECK (scope IN ('company', 'channel', 'person')),
                      channel_id TEXT REFERENCES channels(id) ON DELETE CASCADE,
                      person_id TEXT REFERENCES fdes(id) ON DELETE CASCADE,
                      provider TEXT NOT NULL
                          CHECK (provider IN (
                              'google_workspace', 'microsoft_365', 'http_api', 'custom_mcp')),
                      account_email TEXT,
                      status TEXT NOT NULL
                          CHECK (status IN ('connected', 'needs_reauth', 'disabled')),
                      config_json TEXT NOT NULL DEFAULT '{}',
                      credentials_enc BLOB,
                      scopes_json TEXT NOT NULL DEFAULT '[]',
                      tool_policies_json TEXT NOT NULL DEFAULT '{}',
                      created_by TEXT NOT NULL,
                      updated_by TEXT NOT NULL,
                      created_at INTEGER NOT NULL,
                      updated_at INTEGER NOT NULL,
                      CHECK (
                          (scope = 'company' AND channel_id IS NULL AND person_id IS NULL)
                          OR (scope = 'channel' AND channel_id IS NOT NULL AND person_id IS NULL)
                          OR (scope = 'person' AND channel_id IS NULL AND person_id IS NOT NULL)
                      )
                  )""",
                  "CREATE UNIQUE INDEX idx_connectors_company_slug"
                      + " ON connectors(slug) WHERE scope = 'company'",
                  "CREATE UNIQUE INDEX idx_connectors_channel_slug"
                      + " ON connectors(channel_id, slug) WHERE scope = 'channel'",
                  "CREATE UNIQUE INDEX idx_connectors_person_slug"
                      + " ON connectors(person_id, slug) WHERE scope = 'person'",
                  "CREATE INDEX idx_connectors_channel"
                      + " ON connectors(channel_id) WHERE channel_id IS NOT NULL",
                  "CREATE INDEX idx_connectors_person"
                      + " ON connectors(person_id) WHERE person_id IS NOT NULL")),
          new Migration(
              1040,
              List.of(
                  """
                  CREATE TABLE skills_v1040 (
                      id TEXT PRIMARY KEY,
                      slug TEXT NOT NULL,
                      name TEXT NOT NULL,
                      description TEXT NOT NULL DEFAULT '',
                      scope TEXT NOT NULL DEFAULT 'company' CHECK (scope IN ('company', 'person')),
                      person_id TEXT REFERENCES fdes(id) ON DELETE CASCADE,
                      version INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1),
                      content_md TEXT NOT NULL,
                      content_sha256 TEXT NOT NULL,
                      auto_attach INTEGER NOT NULL DEFAULT 0 CHECK (auto_attach IN (0, 1)),
                      created_by TEXT NOT NULL,
                      updated_by TEXT NOT NULL,
                      created_at INTEGER NOT NULL,
                      updated_at INTEGER NOT NULL,
                      CHECK (
                          (scope = 'company' AND person_id IS NULL)
                          OR (scope = 'person' AND person_id IS NOT NULL AND auto_attach = 0)
                      )
                  )""",
                  """
                  INSERT INTO skills_v1040 (
                      id, slug, name, description, scope, person_id, version, content_md,
                      content_sha256, auto_attach, created_by, updated_by, created_at, updated_at)
                  SELECT id, slug, name, description, 'company', NULL, version, content_md,
                         content_sha256, auto_attach, created_by, updated_by, created_at, updated_at
                  FROM skills""",
                  "DROP TABLE skills",
                  "ALTER TABLE skills_v1040 RENAME TO skills",
                  "CREATE UNIQUE INDEX idx_skills_company_slug"
                      + " ON skills(slug) WHERE scope = 'company'",
                  "CREATE UNIQUE INDEX idx_skills_person_slug"
                      + " ON skills(person_id, slug) WHERE scope = 'person'",
                  "CREATE INDEX idx_skills_auto_attach"
                      + " ON skills(slug) WHERE scope = 'company' AND auto_attach = 1",
                  "CREATE INDEX idx_skills_person"
                      + " ON skills(person_id) WHERE person_id IS NOT NULL",
                  """
                  CREATE TABLE skill_versions (
                      skill_id TEXT NOT NULL REFERENCES skills(id) ON DELETE CASCADE,
                      version INTEGER NOT NULL CHECK (version >= 1),
                      name TEXT NOT NULL,
                      description TEXT NOT NULL DEFAULT '',
                      content_md TEXT NOT NULL,
                      content_sha256 TEXT NOT NULL,
                      created_by TEXT NOT NULL,
                      created_at INTEGER NOT NULL,
                      PRIMARY KEY (skill_id, version)
                  ) WITHOUT ROWID""",
                  """
                  INSERT INTO skill_versions (
                      skill_id, version, name, description, content_md, content_sha256,
                      created_by, created_at)
                  SELECT id, version, name, description, content_md, content_sha256,
                         updated_by, updated_at
                  FROM skills""",
                  "ALTER TABLE connectors ADD COLUMN last_used_at INTEGER",
                  "ALTER TABLE connectors ADD COLUMN last_checked_at INTEGER",
                  "ALTER TABLE connectors ADD COLUMN last_error TEXT")),
          new Migration(
              1041,
              List.of(
                  """
                  CREATE TABLE IF NOT EXISTS artifacts (
                      id TEXT PRIMARY KEY,
                      title TEXT NOT NULL,
                      kind TEXT NOT NULL CHECK (
                          kind IN ('doc','sheet','slides','pdf','html','code','image','data','file')
                      ),
                      mime_type TEXT NOT NULL,
                      filename TEXT NOT NULL,
                      content_hash TEXT NOT NULL,
                      size_bytes INTEGER NOT NULL CHECK (size_bytes >= 0),
                      scope TEXT NOT NULL CHECK (
                          scope IN ('thread','channel','company','person')
                      ),
                      channel_id TEXT,
                      thread_id TEXT,
                      owner_id TEXT NOT NULL,
                      created_by TEXT NOT NULL,
                      workspace_path TEXT,
                      source_url TEXT,
                      meta_json TEXT NOT NULL DEFAULT '{}',
                      created_at INTEGER NOT NULL,
                      updated_at INTEGER NOT NULL,
                      CHECK (
                          (scope = 'thread' AND thread_id IS NOT NULL)
                          OR (scope = 'channel' AND channel_id IS NOT NULL)
                          OR scope IN ('company', 'person')
                      )
                  )""",
                  "CREATE INDEX IF NOT EXISTS idx_artifacts_updated"
                      + " ON artifacts(updated_at DESC, id DESC)",
                  "CREATE INDEX IF NOT EXISTS idx_artifacts_thread"
                      + " ON artifacts(thread_id, updated_at DESC, id DESC)"
                      + " WHERE thread_id IS NOT NULL",
                  "CREATE INDEX IF NOT EXISTS idx_artifacts_channel"
                      + " ON artifacts(channel_id, updated_at DESC, id DESC)"
                      + " WHERE channel_id IS NOT NULL",
                  "CREATE INDEX IF NOT EXISTS idx_artifacts_owner"
                      + " ON artifacts(owner_id, updated_at DESC, id DESC)",
                  "CREATE INDEX IF NOT EXISTS idx_artifacts_hash ON artifacts(content_hash)",
                  """
                  CREATE TABLE IF NOT EXISTS artifacts_fts_map (
                      fts_rowid INTEGER PRIMARY KEY,
                      artifact_id TEXT NOT NULL UNIQUE
                  )""",
                  """
                  CREATE VIEW IF NOT EXISTS artifacts_fts_source AS
                  SELECT f.fts_rowid, a.title, a.filename, a.kind
                  FROM artifacts_fts_map f
                  JOIN artifacts a ON a.id = f.artifact_id""",
                  """
                  CREATE VIRTUAL TABLE IF NOT EXISTS artifacts_fts USING fts5(
                      title,
                      filename,
                      kind,
                      content='artifacts_fts_source',
                      content_rowid='fts_rowid',
                      tokenize='unicode61 remove_diacritics 2'
                  )""",
                  """
                  CREATE TRIGGER IF NOT EXISTS artifacts_fts_ai AFTER INSERT ON artifacts BEGIN
                      INSERT INTO artifacts_fts_map (artifact_id) VALUES (NEW.id);
                      INSERT INTO artifacts_fts (rowid, title, filename, kind)
                      VALUES (last_insert_rowid(), NEW.title, NEW.filename, NEW.kind);
                  END""",
                  """
                  CREATE TRIGGER IF NOT EXISTS artifacts_fts_ad AFTER DELETE ON artifacts BEGIN
                      INSERT INTO artifacts_fts (artifacts_fts, rowid, title, filename, kind)
                      SELECT 'delete', fts_rowid, OLD.title, OLD.filename, OLD.kind
                      FROM artifacts_fts_map WHERE artifact_id = OLD.id;
                      DELETE FROM artifacts_fts_map WHERE artifact_id = OLD.id;
                  END""",
                  """
                  CREATE TRIGGER IF NOT EXISTS artifacts_fts_au
                  AFTER UPDATE OF title, filename, kind ON artifacts BEGIN
                      INSERT INTO artifacts_fts (artifacts_fts, rowid, title, filename, kind)
                      SELECT 'delete', fts_rowid, OLD.title, OLD.filename, OLD.kind
                      FROM artifacts_fts_map WHERE artifact_id = OLD.id;
                      INSERT INTO artifacts_fts (rowid, title, filename, kind)
                      SELECT fts_rowid, NEW.title, NEW.filename, NEW.kind
                      FROM artifacts_fts_map WHERE artifact_id = OLD.id;
                  END""")),
          new Migration(
              1042,
              List.of(
                  """
                  CREATE TABLE IF NOT EXISTS person_devices (
                      person_id TEXT NOT NULL REFERENCES fdes(id) ON DELETE CASCADE,
                      device_id TEXT NOT NULL,
                      platform TEXT NOT NULL CHECK (platform IN ('ios')),
                      token TEXT NOT NULL,
                      environment TEXT NOT NULL CHECK (environment IN ('development', 'production')),
                      app TEXT NOT NULL,
                      created_at INTEGER NOT NULL,
                      updated_at INTEGER NOT NULL,
                      PRIMARY KEY (person_id, device_id)
                  ) WITHOUT ROWID""",
                  "CREATE UNIQUE INDEX IF NOT EXISTS idx_person_devices_token"
                      + " ON person_devices(token)")),
          new Migration(
              1043,
              List.of(
                  "ALTER TABLE person_devices ADD COLUMN credential_hash TEXT",
                  "CREATE INDEX IF NOT EXISTS idx_person_devices_credential"
                      + " ON person_devices(credential_hash)")),
          new Migration(
              1044,
              List.of(
                  "ALTER TABLE threads ADD COLUMN cross_channel_scope INTEGER NOT NULL DEFAULT 0"
                      + " CHECK (cross_channel_scope IN (0, 1))",
                  "ALTER TABLE thread_agents ADD COLUMN agent_kind TEXT NOT NULL DEFAULT 'harness'"
                      + " CHECK (agent_kind IN ('harness', 'company_agent'))",
                  "UPDATE thread_agents SET agent_kind = 'company_agent'"
                      + " WHERE agent NOT IN ('claude-code', 'codex', 'antigravity')")),
          new Migration(
              1045,
              List.of(
                  "ALTER TABLE thread_turns ADD COLUMN doing TEXT",
                  "ALTER TABLE thread_computers ADD COLUMN changed_files INTEGER")),
          new Migration(1046, List.of("ALTER TABLE messages ADD COLUMN refs_json TEXT")),
          new Migration(
              1047,
              List.of(
                  "ALTER TABLE fdes ADD COLUMN last_active_at INTEGER",
                  "ALTER TABLE routine_runs ADD COLUMN woke_at INTEGER")),
          new Migration(
              1048,
              List.of(
                  "CREATE INDEX IF NOT EXISTS idx_inbox_items_thread"
                      + " ON inbox_items(thread_id, person_id, id) WHERE state != 'done'")),
          new Migration(
              1049,
              List.of(
                  "ALTER TABLE routines ADD COLUMN paused_at INTEGER",
                  "ALTER TABLE routines ADD COLUMN paused_by TEXT")),
          new Migration(
              1050,
              List.of(
                  "DROP TRIGGER IF EXISTS artifacts_fts_ai",
                  "DROP TRIGGER IF EXISTS artifacts_fts_ad",
                  "DROP TRIGGER IF EXISTS artifacts_fts_au",
                  "DROP VIEW IF EXISTS artifacts_fts_source",
                  """
                  CREATE TABLE artifacts_v1050 (
                      id TEXT PRIMARY KEY,
                      title TEXT NOT NULL,
                      kind TEXT NOT NULL CHECK (
                          kind IN (
                              'doc','sheet','slides','pdf','html',
                              'code','image','data','file','widget'
                          )
                      ),
                      mime_type TEXT NOT NULL,
                      filename TEXT NOT NULL,
                      content_hash TEXT NOT NULL,
                      size_bytes INTEGER NOT NULL CHECK (size_bytes >= 0),
                      scope TEXT NOT NULL CHECK (
                          scope IN ('thread','channel','company','person')
                      ),
                      channel_id TEXT,
                      thread_id TEXT,
                      owner_id TEXT NOT NULL,
                      created_by TEXT NOT NULL,
                      workspace_path TEXT,
                      source_url TEXT,
                      meta_json TEXT NOT NULL DEFAULT '{}',
                      created_at INTEGER NOT NULL,
                      updated_at INTEGER NOT NULL,
                      CHECK (
                          (scope = 'thread' AND thread_id IS NOT NULL)
                          OR (scope = 'channel' AND channel_id IS NOT NULL)
                          OR scope IN ('company', 'person')
                      )
                  )""",
                  """
                  INSERT INTO artifacts_v1050 (
                      id, title, kind, mime_type, filename, content_hash, size_bytes,
                      scope, channel_id, thread_id, owner_id, created_by,
                      workspace_path, source_url, meta_json, created_at, updated_at)
                  SELECT id, title, kind, mime_type, filename, content_hash, size_bytes,
                      scope, channel_id, thread_id, owner_id, created_by,
                      workspace_path, source_url, meta_json, created_at, updated_at
                  FROM artifacts""",
                  "DROP TABLE artifacts",
                  "ALTER TABLE artifacts_v1050 RENAME TO artifacts",
                  "CREATE INDEX IF NOT EXISTS idx_artifacts_updated"
                      + " ON artifacts(updated_at DESC, id DESC)",
                  "CREATE INDEX IF NOT EXISTS idx_artifacts_thread"
                      + " ON artifacts(thread_id, updated_at DESC, id DESC)"
                      + " WHERE thread_id IS NOT NULL",
                  "CREATE INDEX IF NOT EXISTS idx_artifacts_channel"
                      + " ON artifacts(channel_id, updated_at DESC, id DESC)"
                      + " WHERE channel_id IS NOT NULL",
                  "CREATE INDEX IF NOT EXISTS idx_artifacts_owner"
                      + " ON artifacts(owner_id, updated_at DESC, id DESC)",
                  "CREATE INDEX IF NOT EXISTS idx_artifacts_hash ON artifacts(content_hash)",
                  """
                  CREATE VIEW IF NOT EXISTS artifacts_fts_source AS
                  SELECT f.fts_rowid, a.title, a.filename, a.kind
                  FROM artifacts_fts_map f
                  JOIN artifacts a ON a.id = f.artifact_id""",
                  """
                  CREATE TRIGGER IF NOT EXISTS artifacts_fts_ai AFTER INSERT ON artifacts BEGIN
                      INSERT INTO artifacts_fts_map (artifact_id) VALUES (NEW.id);
                      INSERT INTO artifacts_fts (rowid, title, filename, kind)
                      VALUES (last_insert_rowid(), NEW.title, NEW.filename, NEW.kind);
                  END""",
                  """
                  CREATE TRIGGER IF NOT EXISTS artifacts_fts_ad AFTER DELETE ON artifacts BEGIN
                      INSERT INTO artifacts_fts (artifacts_fts, rowid, title, filename, kind)
                      SELECT 'delete', fts_rowid, OLD.title, OLD.filename, OLD.kind
                      FROM artifacts_fts_map WHERE artifact_id = OLD.id;
                      DELETE FROM artifacts_fts_map WHERE artifact_id = OLD.id;
                  END""",
                  """
                  CREATE TRIGGER IF NOT EXISTS artifacts_fts_au
                  AFTER UPDATE OF title, filename, kind ON artifacts BEGIN
                      INSERT INTO artifacts_fts (artifacts_fts, rowid, title, filename, kind)
                      SELECT 'delete', fts_rowid, OLD.title, OLD.filename, OLD.kind
                      FROM artifacts_fts_map WHERE artifact_id = OLD.id;
                      INSERT INTO artifacts_fts (rowid, title, filename, kind)
                      SELECT fts_rowid, NEW.title, NEW.filename, NEW.kind
                      FROM artifacts_fts_map WHERE artifact_id = OLD.id;
                  END""",
                  """
                  CREATE TABLE IF NOT EXISTS widget_states (
                      artifact_id TEXT PRIMARY KEY REFERENCES artifacts(id) ON DELETE CASCADE,
                      version INTEGER NOT NULL DEFAULT 1 CHECK (version >= 1),
                      state_json TEXT NOT NULL DEFAULT '{}',
                      updated_by TEXT NOT NULL,
                      updated_at INTEGER NOT NULL
                  ) WITHOUT ROWID""")),
          new Migration(
              1051,
              List.of(
                  "ALTER TABLE thread_checkpoints ADD COLUMN agent TEXT",
                  """
                  UPDATE thread_checkpoints
                  SET agent = (
                      SELECT tt.agent FROM thread_turns tt
                      WHERE tt.thread_id = thread_checkpoints.thread_id
                        AND thread_checkpoints.turn_id = tt.thread_id || '.' || tt.turn
                  )
                  WHERE kind = 'auto_pre_turn' AND agent IS NULL AND turn_id IS NOT NULL""")),
          new Migration(
              1052,
              List.of(
                  """
                  CREATE TABLE IF NOT EXISTS knowledge_files (
                      id TEXT PRIMARY KEY,
                      scope TEXT NOT NULL CHECK (scope IN ('company', 'channel', 'person')),
                      channel_id TEXT NOT NULL DEFAULT '',
                      owner_id TEXT NOT NULL DEFAULT '',
                      path TEXT NOT NULL,
                      content_hash TEXT NOT NULL,
                      size_bytes INTEGER NOT NULL CHECK (size_bytes >= 0),
                      line_count INTEGER NOT NULL CHECK (line_count >= 0),
                      revision INTEGER NOT NULL DEFAULT 1 CHECK (revision >= 1),
                      protected INTEGER NOT NULL DEFAULT 0 CHECK (protected IN (0, 1)),
                      created_by TEXT NOT NULL,
                      created_at INTEGER NOT NULL,
                      updated_by TEXT NOT NULL,
                      updated_at INTEGER NOT NULL,
                      deleted_at INTEGER
                  )""",
                  """
                  CREATE UNIQUE INDEX IF NOT EXISTS idx_knowledge_files_active_path
                      ON knowledge_files (scope, channel_id, owner_id, path)
                      WHERE deleted_at IS NULL""",
                  """
                  CREATE INDEX IF NOT EXISTS idx_knowledge_files_scope_channel
                      ON knowledge_files (scope, channel_id, deleted_at, path, id)""",
                  """
                  CREATE INDEX IF NOT EXISTS idx_knowledge_files_scope_owner
                      ON knowledge_files (scope, owner_id, deleted_at, path, id)""",
                  """
                  CREATE INDEX IF NOT EXISTS idx_knowledge_files_updated
                      ON knowledge_files (deleted_at, updated_at DESC, id DESC)""",
                  """
                  CREATE TABLE IF NOT EXISTS knowledge_revisions (
                      file_id TEXT NOT NULL REFERENCES knowledge_files(id) ON DELETE CASCADE,
                      revision INTEGER NOT NULL CHECK (revision >= 1),
                      content_hash TEXT NOT NULL,
                      size_bytes INTEGER NOT NULL CHECK (size_bytes >= 0),
                      line_count INTEGER NOT NULL CHECK (line_count >= 0),
                      author_id TEXT NOT NULL,
                      summary TEXT NOT NULL DEFAULT '',
                      created_at INTEGER NOT NULL,
                      PRIMARY KEY (file_id, revision)
                  ) WITHOUT ROWID""",
                  """
                  CREATE TABLE IF NOT EXISTS knowledge_fts_map (
                      fts_rowid INTEGER PRIMARY KEY,
                      file_id TEXT NOT NULL UNIQUE REFERENCES knowledge_files(id) ON DELETE CASCADE
                  )""",
                  """
                  CREATE VIRTUAL TABLE IF NOT EXISTS knowledge_fts USING fts5(
                      path,
                      body,
                      tokenize = 'unicode61 remove_diacritics 2'
                  )""")),
          new Migration(
              1053,
              List.of(
                  """
                  CREATE TABLE routine_channel_grants_v1053 (
                      id TEXT PRIMARY KEY,
                      routine_id TEXT NOT NULL REFERENCES routines(id) ON DELETE CASCADE,
                      channel_id TEXT NOT NULL REFERENCES channels(id) ON DELETE CASCADE,
                      action TEXT NOT NULL CHECK (action IN ('post_message', 'knowledge_read')),
                      granted_by TEXT REFERENCES fdes(id) ON DELETE SET NULL,
                      created_at INTEGER NOT NULL,
                      UNIQUE (routine_id, channel_id, action)
                  )""",
                  """
                  INSERT INTO routine_channel_grants_v1053 (
                      id, routine_id, channel_id, action, granted_by, created_at)
                  SELECT id, routine_id, channel_id, action, granted_by, created_at
                  FROM routine_channel_grants""",
                  "DROP TABLE routine_channel_grants",
                  "ALTER TABLE routine_channel_grants_v1053 RENAME TO routine_channel_grants",
                  "CREATE INDEX idx_routine_channel_grants_routine"
                      + " ON routine_channel_grants(routine_id, created_at DESC, id DESC)")),
          new Migration(
              1054,
              List.of("ALTER TABLE threads ADD COLUMN auto_title INTEGER NOT NULL DEFAULT 0")),
          new Migration(
              1055,
              List.of(
                  "ALTER TABLE thread_computers ADD COLUMN keep_alive INTEGER NOT NULL DEFAULT 0"
                      + " CHECK (keep_alive IN (0, 1))",
                  "ALTER TABLE thread_computers ADD COLUMN pin_local INTEGER NOT NULL DEFAULT 0"
                      + " CHECK (pin_local IN (0, 1))",
                  "CREATE INDEX idx_thread_computers_present"
                      + " ON thread_computers(state, thread_id)"
                      + " WHERE state IN ('starting', 'running', 'stopped')")),
          new Migration(
              1056,
              List.of(
                  "DROP TABLE IF EXISTS switch_crossing",
                  "DROP TABLE IF EXISTS switch_projects",
                  "DROP TABLE IF EXISTS switched_projects",
                  "DROP TABLE IF EXISTS switched_workspaces",
                  "DROP TABLE IF EXISTS switch_settled",
                  """
                  CREATE TABLE templates (
                      slug TEXT PRIMARY KEY REFERENCES projects(name) ON DELETE CASCADE ON UPDATE CASCADE,
                      name TEXT NOT NULL,
                      description TEXT NOT NULL DEFAULT '',
                      is_default INTEGER NOT NULL DEFAULT 0 CHECK (is_default IN (0, 1)),
                      template_current TEXT,
                      created_at INTEGER NOT NULL,
                      updated_at INTEGER NOT NULL
                  ) WITHOUT ROWID""",
                  """
                  INSERT OR IGNORE INTO templates
                      (slug, name, description, is_default, template_current, created_at, updated_at)
                  SELECT p.name,
                         p.name,
                         '',
                         CASE WHEN EXISTS (
                             SELECT 1 FROM default_template dt WHERE dt.id = 1 AND dt.project = p.name)
                             THEN 1 ELSE 0 END,
                         COALESCE(
                             (SELECT dt.template_current FROM default_template dt
                              WHERE dt.id = 1 AND dt.project = p.name),
                             (SELECT ce.template_current FROM channel_environments ce
                              WHERE ce.project = p.name LIMIT 1)),
                         p.created_at,
                         p.updated_at
                  FROM projects p""",
                  """
                  CREATE TABLE channel_environments_v1056 (
                      channel_id TEXT PRIMARY KEY REFERENCES channels(id) ON DELETE CASCADE,
                      project TEXT NOT NULL,
                      shown TEXT,
                      shown_seq INTEGER NOT NULL DEFAULT 0,
                      template_current TEXT
                  ) WITHOUT ROWID""",
                  """
                  INSERT INTO channel_environments_v1056
                      (channel_id, project, shown, shown_seq, template_current)
                  SELECT channel_id, project, shown, shown_seq, template_current
                  FROM channel_environments""",
                  "DROP TABLE channel_environments",
                  "ALTER TABLE channel_environments_v1056 RENAME TO channel_environments",
                  "CREATE INDEX idx_channel_environments_project ON channel_environments(project)",
                  """
                  CREATE TABLE template_edits_v1056 (
                      project TEXT PRIMARY KEY REFERENCES projects(name) ON DELETE CASCADE ON UPDATE CASCADE,
                      channel_id TEXT REFERENCES channels(id) ON DELETE SET NULL,
                      editor TEXT,
                      since INTEGER NOT NULL,
                      phase TEXT NOT NULL
                          CHECK (phase IN ('opening', 'open', 'saving', 'discarding', 'taking_over')),
                      note TEXT,
                      from_editor TEXT,
                      from_since INTEGER,
                      rested_at INTEGER,
                      mark_by TEXT,
                      mark_since INTEGER
                  ) WITHOUT ROWID""",
                  """
                  INSERT OR IGNORE INTO template_edits_v1056
                      (project, channel_id, editor, since, phase, note, from_editor, from_since,
                       rested_at, mark_by, mark_since)
                  SELECT ce.project, te.channel_id, te.editor, te.since, te.phase, te.note,
                         te.from_editor, te.from_since, te.rested_at, te.mark_by, te.mark_since
                  FROM template_edits te
                  JOIN channel_environments ce ON ce.channel_id = te.channel_id
                  JOIN projects p ON p.name = ce.project""",
                  "DROP TABLE template_edits",
                  "ALTER TABLE template_edits_v1056 RENAME TO template_edits",
                  "ALTER TABLE threads ADD COLUMN template TEXT",
                  "CREATE INDEX idx_threads_template ON threads(template)"
                      + " WHERE template IS NOT NULL")),
          // Slice C: drop legacy v1026 integrations tables (superseded by host-side Connectors).
          new Migration(
              1057,
              List.of(
                  "DROP TABLE IF EXISTS channel_integrations",
                  "DROP TABLE IF EXISTS integrations")),
          new Migration(
              1058,
              List.of(
                  "ALTER TABLE connectors ADD COLUMN reauth_since INTEGER",
                  "UPDATE connectors SET reauth_since = updated_at"
                      + " WHERE status = 'needs_reauth' AND reauth_since IS NULL",
                  "CREATE INDEX IF NOT EXISTS idx_channel_skills_skill ON channel_skills(skill_id)",
                  "ALTER TABLE routines ADD COLUMN updated_by TEXT",
                  "UPDATE routines SET updated_by = created_by WHERE updated_by IS NULL",
                  "ALTER TABLE routines ADD COLUMN client_id TEXT",
                  "CREATE UNIQUE INDEX IF NOT EXISTS idx_routines_creator_client"
                      + " ON routines(created_by, client_id) WHERE client_id IS NOT NULL",
                  "ALTER TABLE routine_triggers ADD COLUMN client_id TEXT",
                  "CREATE UNIQUE INDEX IF NOT EXISTS idx_routine_triggers_client"
                      + " ON routine_triggers(routine_id, client_id)"
                      + " WHERE client_id IS NOT NULL")),
          new Migration(
              1059,
              List.of(
                  "ALTER TABLE threads ADD COLUMN initial_agent TEXT",
                  "DROP INDEX IF EXISTS idx_thread_computers_present",
                  "CREATE INDEX idx_thread_computers_present"
                      + " ON thread_computers(state, thread_id)"
                      + " WHERE state IN ('starting', 'running', 'stopped', 'failed')",
                  "UPDATE connectors SET created_by ="
                      + " COALESCE((SELECT id FROM fdes WHERE handle = connectors.created_by),"
                      + " created_by) WHERE substr(created_by, 1, 4) != 'fde_'",
                  "UPDATE connectors SET updated_by ="
                      + " COALESCE((SELECT id FROM fdes WHERE handle = connectors.updated_by),"
                      + " updated_by) WHERE substr(updated_by, 1, 4) != 'fde_'",
                  "UPDATE connector_oauth_apps SET updated_by ="
                      + " COALESCE((SELECT id FROM fdes WHERE handle ="
                      + " connector_oauth_apps.updated_by), updated_by)"
                      + " WHERE substr(updated_by, 1, 4) != 'fde_'",
                  "UPDATE skills SET created_by ="
                      + " COALESCE((SELECT id FROM fdes WHERE handle = skills.created_by),"
                      + " created_by) WHERE substr(created_by, 1, 4) != 'fde_'",
                  "UPDATE skills SET updated_by ="
                      + " COALESCE((SELECT id FROM fdes WHERE handle = skills.updated_by),"
                      + " updated_by) WHERE substr(updated_by, 1, 4) != 'fde_'",
                  "UPDATE skill_versions SET created_by ="
                      + " COALESCE((SELECT id FROM fdes WHERE handle = skill_versions.created_by),"
                      + " created_by) WHERE substr(created_by, 1, 4) != 'fde_'",
                  "UPDATE channel_skills SET attached_by ="
                      + " COALESCE((SELECT id FROM fdes WHERE handle = channel_skills.attached_by),"
                      + " attached_by) WHERE substr(attached_by, 1, 4) != 'fde_'")));

  private final Sqlite db;

  public SchemaManager(Sqlite db) {
    this.db = db;
  }

  /**
   * Creates the schema on a fresh database and stamps it, atomically; walks a database a release
   * since the floor made to this one, atomically ({@link #MIGRATIONS}). Any other database is
   * refused naming what to do: an older one was made by a release before the floor, as is one
   * holding tables but no version, and a newer one needs a newer binary. Before a database file is
   * walked, a copy of it is taken beside it ({@link DatabaseCopy}), and before migration {@code
   * 1023} drops the retired tables any rows they hold are archived ({@link LegacyArchive}); a walk
   * whose copy or archive fails is refused. Answers the backup copy, none when nothing was walked.
   */
  public Optional<Path> migrate() {
    db.execute(SCHEMA_VERSION_TABLE);
    var before = currentVersion();
    if (before == CURRENT_VERSION) {
      return Optional.empty();
    }
    if (before != 0 && before < FLOOR_VERSION) {
      throw refused(before);
    }
    var copy =
        db.path() != null && before >= FLOOR_VERSION && before < CURRENT_VERSION
            ? Optional.of(DatabaseCopy.take(db, before))
            : Optional.<Path>empty();
    if (db.path() != null && before >= FLOOR_VERSION && before < 1023) {
      LegacyArchive.archive(db);
    }
    if (before == 0) {
      runWithForeignKeysOff(
          () -> {
            var current = currentVersion();
            if (current == CURRENT_VERSION) return;
            if (holdsOtherTables()) throw unversioned();
            createBaseline();
          });
      return copy;
    }
    if (before > CURRENT_VERSION) {
      throw refused(before);
    }
    if (before < 1030) {
      db.transaction(
          () -> {
            var current = currentVersion();
            if (current < FLOOR_VERSION || current > CURRENT_VERSION) throw refused(current);
            walkUpTo(current, 1029);
          });
    }
    if (currentVersion() < CURRENT_VERSION) {
      runWithForeignKeysOff(
          () -> {
            var current = currentVersion();
            if (current == CURRENT_VERSION) return;
            walkFrom(current);
          });
    }
    return copy;
  }

  private void runWithForeignKeysOff(Runnable body) {
    db.execute("PRAGMA foreign_keys = OFF");
    try {
      db.transaction(
          () -> {
            body.run();
            var violations = db.query("PRAGMA foreign_key_check", row -> row.text(0));
            if (!violations.isEmpty()) {
              throw new IllegalStateException(
                  "Foreign key check failed after schema migration: " + violations);
            }
          });
    } finally {
      db.execute("PRAGMA foreign_keys = ON");
    }
  }

  /** Creates this release's schema in a fresh database and stamps it. */
  private void createBaseline() {
    db.execute(SCHEMA_VERSION_TABLE);
    BASELINE.forEach(db::execute);
    MIGRATIONS.forEach(migration -> migration.statements().forEach(db::execute));
    stamp(CURRENT_VERSION);
  }

  /**
   * Runs each migration after {@code version} up to {@code maxVersion} inclusive, in order,
   * stamping each as it lands.
   */
  private void walkUpTo(int version, int maxVersion) {
    for (var migration : MIGRATIONS) {
      if (migration.version() > version && migration.version() <= maxVersion) {
        migration.statements().forEach(db::execute);
        stamp(migration.version());
      }
    }
  }

  /**
   * Runs each migration after {@code version}, in order, stamping each as it lands, so the database
   * a release before made ends as a fresh one of this release is made.
   */
  private void walkFrom(int version) {
    walkUpTo(version, CURRENT_VERSION);
  }

  private boolean holdsOtherTables() {
    return db.queryOne(
                "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table'"
                    + " AND name NOT IN ('schema_version', 'sqlite_sequence')",
                row -> row.integer(0))
            .orElse(0L)
        > 0;
  }

  private IllegalStateException unversioned() {
    return Remedied.state(
        "Database " + db.path() + " holds tables but no schema version: Sail did not make it.",
        freshStart());
  }

  private Remedy freshStart() {
    return Remedy.of(
        "Move " + db.path() + " aside and run '", Remedy.sail("init"), "' to make a fresh one.");
  }

  private IllegalStateException refused(int version) {
    if (version > CURRENT_VERSION) {
      return Remedied.state(
          "Database schema v"
              + version
              + " is newer than this Sail binary supports (v"
              + CURRENT_VERSION
              + ").",
          Remedy.of("Run '", Remedy.sail("upgrade"), "' before opening this database."));
    }
    if (version >= BASELINE_VERSION) {
      return belowTheFloor(version);
    }
    return Remedied.state(
        "Database schema v"
            + version
            + " was made by a Sail release before 0.79.0, which no later release upgrades: the box"
            + " is reinstalled.",
        freshStart());
  }

  /**
   * The refusal of a database a release before {@value #FLOOR_RELEASE} made (V8, rule 29): that
   * release walks it, then this one walks what that release leaves. Said before anything is copied
   * or changed.
   */
  private IllegalStateException belowTheFloor(int version) {
    var made =
        RELEASED.containsKey(version)
            ? "Sail " + RELEASED.get(version)
            : "a Sail build before " + FLOOR_RELEASE;
    return Remedied.state(
        "Database "
            + db.path()
            + " is at schema v"
            + version
            + ", made by "
            + made
            + ": this release upgrades only a database Sail "
            + FLOOR_RELEASE
            + " or later made, so upgrade to Sail "
            + FLOOR_RELEASE
            + " first, then to this release.",
        Remedy.of(
            "Put Sail "
                + FLOOR_RELEASE
                + " back with 'curl -fsSL"
                + " https://raw.githubusercontent.com/standardapplied/sail/main/install.sh | bash -s "
                + FLOOR_RELEASE
                + "', run '",
            Remedy.sail("migrate"),
            "' with it, then '",
            Remedy.sail("upgrade"),
            "' again."));
  }

  private void stamp(int version) {
    db.execute(
        "INSERT INTO schema_version (version, applied_at) VALUES (?, ?)",
        version,
        DateTimeUtils.now());
  }

  public int currentVersion() {
    try {
      return db.queryOne("SELECT MAX(version) FROM schema_version", row -> (int) row.integer(0))
          .orElse(0);
    } catch (SqliteException e) {
      return 0;
    }
  }
}
