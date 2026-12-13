/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.time.Instant;
import java.util.List;
import java.util.Locale;
import java.util.Objects;
import java.util.Optional;

/**
 * The edit sessions of channels' templates (V5a2, {@code template_edits}): one editor a template at
 * a time (rule 17), who opened it or took it over and since when, and the verb the box is running
 * on it now ({@link Phase}). The row is the server's word of who edits: Incus carries the engine's
 * own mark that an edit is open, which a pass reconciles ({@link #adopted}, {@link #closed}). The
 * row keeps the mark it stands for ({@link Mark}), so a verb the box runs for it acts on that edit
 * and no other: one closed on the box, another opened there since, is not this row's. A verb is
 * decided and written in the transaction of the request that asks it ({@link #ask}); what the box
 * then does off the request settles the row by a compare-and-set on its phase, so a verb that ended
 * twice, or after a take-over, changes nothing.
 */
public final class TemplateEdits {

  /**
   * Migration 1020: the edit session of each channel's template, and beside each channel's
   * Environment its template's current version ({@link TemplateCurrent}).
   */
  public static final List<String> MIGRATION =
      List.of(
          """
          CREATE TABLE template_edits (
              channel_id TEXT PRIMARY KEY REFERENCES channels(id) ON DELETE CASCADE,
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
          TemplateCurrent.MIGRATION);

  static final String NONE_OPEN = "This channel's template has no edit open.";
  static final String NOT_THE_EDITOR =
      "Only the person who opened this edit saves or discards it: take it over first.";
  static final String SOMEONE_ELSE =
      "Someone else is editing this channel's template: take it over to edit it.";
  static final String YOURS_ALREADY = "You hold this edit already.";
  static final String CHANGED_HANDS =
      "This edit changed hands since you read it: read the Environment again.";
  static final String NO_TERMINAL = "This channel's template has no edit open: Edit opens one.";
  static final String NOT_THE_TYPIST = "Only the person editing this template opens its terminal.";

  /** What the box is doing with an edit: nothing ({@code OPEN}), or the verb it runs on it. */
  public enum Phase {
    OPENING("edit", "This edit is being opened."),
    OPEN("", ""),
    SAVING("save", "This edit is being saved."),
    DISCARDING("discard", "This edit is being discarded."),
    TAKING_OVER("take_over", "This edit is being taken over.");

    private final String verb;
    private final String busy;

    Phase(String verb, String busy) {
      this.verb = verb;
      this.busy = busy;
    }

    /** The verb the box runs in this phase, as the wire names it; none while it is open. */
    public String verb() {
      return verb;
    }

    /** As the wire and the table say it. */
    public String wire() {
      return name().toLowerCase(Locale.ROOT);
    }

    static Phase of(String stored) {
      return valueOf(stored.toUpperCase(Locale.ROOT));
    }
  }

  /**
   * The engine's mark of an open edit, as Incus carries it on the template: whose it says the edit
   * is, by handle, and since when. Two edits of one template never share one.
   */
  public record Mark(String by, Instant since) {
    public Mark {
      Objects.requireNonNull(by, "by");
      Objects.requireNonNull(since, "since");
    }
  }

  /**
   * A template's edit: its editor's person id (null for one opened on the box by someone the roster
   * does not hold) and since when, its phase, the note of a save under way, whom a take-over under
   * way takes it from, when the server stopped the template for being left alone (rule 18), and the
   * mark the box holds it under: null until the box opened it, and the one it is taken over from
   * while a take-over is under way.
   */
  public record Edit(
      String channelId,
      String editor,
      Instant since,
      Phase phase,
      String note,
      String fromEditor,
      Instant fromSince,
      Instant restedAt,
      Mark mark) {

    /** Whether person {@code personId} is its editor. */
    public boolean by(String personId) {
      return personId.equals(editor);
    }
  }

  /** A verb a person asks of a template's edit. */
  public sealed interface Ask {
    /** Open an edit. */
    record Open() implements Ask {}

    /** Save the open edit as the next version, with what changed. */
    record Save(String note) implements Ask {
      public Save {
        Objects.requireNonNull(note, "note");
      }
    }

    /** Discard the open edit. */
    record Discard() implements Ask {}

    /** Take the open edit over from person {@code from}. */
    record TakeOver(String from) implements Ask {
      public TakeOver {
        Objects.requireNonNull(from, "from");
      }
    }
  }

  private static final String COLUMNS =
      "channel_id, editor, since, phase, note, from_editor, from_since, rested_at, mark_by,"
          + " mark_since";

  private final Sqlite db;

  public TemplateEdits(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
  }

  /** Channel {@code channelId}'s template's edit, when one is open. */
  public Optional<Edit> find(String channelId) {
    return find(db, channelId);
  }

  /** As {@link #find(String)}, read through {@code db}. */
  static Optional<Edit> find(Sqlite db, String channelId) {
    return db.queryOne(
        "SELECT " + COLUMNS + " FROM template_edits WHERE channel_id = ?1",
        TemplateEdits::edit,
        channelId);
  }

  /** Every edit, by channel: what a restart resumes and the idle rule tends. */
  public List<Edit> all() {
    return db.read(
        () ->
            db.query(
                "SELECT " + COLUMNS + " FROM template_edits ORDER BY channel_id",
                TemplateEdits::edit));
  }

  /**
   * Person {@code personId}'s {@code ask} of channel {@code channelId}'s template's edit at {@code
   * now}, inside the caller's transaction: refused in words when it is not theirs to ask or the
   * edit is busy; written, and true, when it begins something; false when their own edit is open
   * already and they asked to open it.
   */
  boolean ask(String channelId, String personId, Ask ask, Instant now) {
    var held = find(channelId);
    return switch (ask) {
      case Ask.Open open -> {
        if (held.isEmpty()) {
          db.execute(
              "INSERT INTO template_edits (channel_id, editor, since, phase) VALUES (?1, ?2, ?3,"
                  + " 'opening')",
              channelId,
              personId,
              now);
          yield true;
        }
        if (!held.get().by(personId)) {
          throw new MessagingConflictException(SOMEONE_ELSE);
        }
        yield false;
      }
      case Ask.Save save -> {
        requireOpenBy(held, personId);
        db.execute(
            "UPDATE template_edits SET phase = 'saving', note = ?2 WHERE channel_id = ?1",
            channelId,
            save.note());
        yield true;
      }
      case Ask.Discard discard -> {
        requireOpenBy(held, personId);
        db.execute(
            "UPDATE template_edits SET phase = 'discarding' WHERE channel_id = ?1", channelId);
        yield true;
      }
      case Ask.TakeOver takeOver -> {
        var edit = held.orElseThrow(() -> new MessagingConflictException(NONE_OPEN));
        if (edit.by(personId)) {
          throw new MessagingConflictException(YOURS_ALREADY);
        }
        if (!takeOver
            .from()
            .equals(Objects.requireNonNullElse(edit.editor(), EnvironmentObjects.SAIL))) {
          throw new MessagingConflictException(CHANGED_HANDS);
        }
        requireIdle(edit);
        db.execute(
            """
            UPDATE template_edits
            SET editor = ?2, since = ?3, phase = 'taking_over', from_editor = editor,
                from_since = since, rested_at = NULL
            WHERE channel_id = ?1""",
            channelId,
            personId,
            now);
        yield true;
      }
    };
  }

  /**
   * The edit of channel {@code channelId}'s template whose terminal person {@code personId} opens:
   * theirs, and idle. Refused in words otherwise, to another admin no differently.
   */
  public Edit typedBy(String channelId, String personId) {
    var edit = find(channelId).orElseThrow(() -> new MessagingConflictException(NO_TERMINAL));
    if (!edit.by(personId)) {
      throw new MessagingRefusedException(NOT_THE_TYPIST);
    }
    requireIdle(edit);
    return edit;
  }

  /** An edit asked to open is open on the box under {@code mark}: whether it was opening. */
  public boolean opened(String channelId, Mark mark) {
    return changed(
        """
        UPDATE template_edits SET phase = 'open', mark_by = ?2, mark_since = ?3
        WHERE channel_id = ?1 AND phase = 'opening'""",
        channelId,
        mark.by(),
        mark.since());
  }

  /** A save or a discard that failed leaves the edit open: whether it was in {@code from}. */
  public boolean reopened(String channelId, Phase from) {
    return moved(channelId, from, Phase.OPEN);
  }

  /** The edit in {@code from} is over (saved, discarded, never opened, or closed on the box). */
  public boolean closed(String channelId, Phase from) {
    return changed(
        "DELETE FROM template_edits WHERE channel_id = ?1 AND phase = ?2", channelId, from.wire());
  }

  /** A take-over under way is done: its new editor's, open, held by the box under {@code mark}. */
  public boolean tookOver(String channelId, Mark mark) {
    return changed(
        """
        UPDATE template_edits
        SET phase = 'open', from_editor = NULL, from_since = NULL, mark_by = ?2, mark_since = ?3
        WHERE channel_id = ?1 AND phase = 'taking_over'""",
        channelId,
        mark.by(),
        mark.since());
  }

  /**
   * A take-over that failed gives the edit back to whom it was taken from, since when it was: the
   * mark it is held under is theirs still.
   */
  public boolean handedBack(String channelId) {
    return changed(
        """
        UPDATE template_edits
        SET editor = from_editor, since = from_since, phase = 'open',
        from_editor = NULL, from_since = NULL
        WHERE channel_id = ?1 AND phase = 'taking_over'""",
        channelId);
  }

  /**
   * An edit the box says is open under {@code mark} that the server holds none of (opened by the
   * command line) is person {@code editor}'s (null when the roster holds no such person) since the
   * mark's time: whether it was adopted.
   */
  public boolean adopted(String channelId, String editor, Mark mark) {
    return changed(
        """
        INSERT INTO template_edits (channel_id, editor, since, phase, mark_by, mark_since)
        VALUES (?1, ?2, ?3, 'open', ?4, ?3)
        ON CONFLICT (channel_id) DO NOTHING""",
        channelId,
        editor,
        mark.since(),
        mark.by());
  }

  /**
   * What the box says of a template with an edit the server may hold: the engine's mark of an open
   * edit when Incus carries one, whether the template's instance is there at all, whether a version
   * is current, and whether it runs.
   */
  public record Seen(Optional<Mark> mark, boolean present, boolean current, boolean running) {

    public Seen {
      Objects.requireNonNull(mark, "mark");
    }

    /** A template that carries the mark of an edit open by {@code by} since {@code since}. */
    public static Seen marked(String by, Instant since, boolean current, boolean running) {
      return new Seen(Optional.of(new Mark(by, since)), true, current, running);
    }

    /** A template that carries no edit mark. */
    public static Seen unmarked(boolean current, boolean running) {
      return new Seen(Optional.empty(), true, current, running);
    }

    /** A template whose instance the box no longer has. */
    public static Seen gone() {
      return new Seen(Optional.empty(), false, false, false);
    }
  }

  /**
   * What holding an edit to the box did: whether the row changed, and the idle edit it closed
   * because its template is gone from the box, which its channel is told in words.
   */
  public record Reconciled(boolean changed, Optional<Edit> lost) {

    private static Reconciled of(boolean changed) {
      return new Reconciled(changed, Optional.empty());
    }
  }

  /**
   * Holds channel {@code channelId}'s edit to what the box says ({@code seen}), read after every
   * verb of this server's that ended: an edit opened on the box that the server holds none of is
   * adopted as its opener's; an idle one the box closed (saved or discarded there, a version
   * current) is closed; an idle one whose template is gone from the box is closed, and answered;
   * one seen running again is no longer left alone. A save that was cut leaves its template there
   * with no version current and no mark: that edit stays, to be saved again or discarded.
   */
  public Reconciled reconcile(String channelId, Seen seen) {
    return db.transaction(
        () -> {
          var held = find(channelId);
          if (held.isEmpty()) {
            return Reconciled.of(
                seen.mark().isPresent()
                    && adopted(channelId, idOf(seen.mark().get().by()), seen.mark().get()));
          }
          var idle = held.get().phase() == Phase.OPEN;
          if (idle && !seen.present()) {
            return new Reconciled(closed(channelId, Phase.OPEN), held);
          }
          if (idle && seen.mark().isEmpty() && seen.current()) {
            return Reconciled.of(closed(channelId, Phase.OPEN));
          }
          return Reconciled.of(seen.running() && rested(channelId, null));
        });
  }

  /**
   * Channel {@code channelId}'s idle edit is not the one the box holds open, which carries {@code
   * mark}: the box's edit was closed there and another opened (the command line), or a take-over
   * the box did could not be written. The row stands for an edit that is no more, so it closes, and
   * the box's edit is adopted as its opener's in the same transaction. Nothing changes while a verb
   * runs on the row, or once it holds {@code mark} itself: whether it changed.
   */
  public boolean replaced(String channelId, Mark mark) {
    return db.transaction(
        () -> {
          var held = find(channelId);
          if (held.isEmpty()
              || held.get().phase() != Phase.OPEN
              || mark.equals(held.get().mark())) {
            return false;
          }
          closed(channelId, Phase.OPEN);
          return adopted(channelId, idOf(mark.by()), mark);
        });
  }

  /**
   * Whether the server holds an edit of {@code project}'s template, in the channel whose
   * Environment it is and in any phase, that is not person {@code handle}'s: another person's, or
   * one whose editor the roster does not hold (opened on the box by someone it never held, or since
   * removed from it).
   */
  public boolean heldFromAnother(String project, String handle) {
    return db.read(
        () ->
            db.queryOne(
                    """
                    SELECT COALESCE(f.handle = ?2, 0)
                    FROM template_edits e
                    JOIN channel_environments c ON c.channel_id = e.channel_id
                    LEFT JOIN fdes f ON f.id = e.editor
                    WHERE c.project = ?1""",
                    row -> row.integer(0) == 0,
                    project,
                    handle)
                .orElse(false));
  }

  /** The handle of person {@code personId}, when the roster holds them. */
  public Optional<String> handleOf(String personId) {
    return db.queryOne("SELECT handle FROM fdes WHERE id = ?1", row -> row.text(0), personId);
  }

  private String idOf(String handle) {
    return db.queryOne("SELECT id FROM fdes WHERE handle = ?1", row -> row.text(0), handle)
        .orElse(null);
  }

  /**
   * The server stopped an open edit's template at {@code at} for being left alone (rule 18), or it
   * is seen running again ({@code at} null): whether the row changed.
   */
  public boolean rested(String channelId, Instant at) {
    return changed(
        """
        UPDATE template_edits SET rested_at = ?2
        WHERE channel_id = ?1 AND phase = 'open' AND rested_at IS NOT ?2""",
        channelId,
        at);
  }

  private boolean moved(String channelId, Phase from, Phase to) {
    return changed(
        "UPDATE template_edits SET phase = ?3, note = NULL WHERE channel_id = ?1 AND"
            + " phase = ?2",
        channelId,
        from.wire(),
        to.wire());
  }

  /** Runs one write in a transaction of its own: whether it changed a row. */
  private boolean changed(String sql, Object... params) {
    return db.transaction(
        () -> {
          db.execute(sql, params);
          return db.changes() > 0;
        });
  }

  private static void requireOpenBy(Optional<Edit> held, String personId) {
    var edit = held.orElseThrow(() -> new MessagingConflictException(NONE_OPEN));
    if (!edit.by(personId)) {
      throw new MessagingRefusedException(NOT_THE_EDITOR);
    }
    requireIdle(edit);
  }

  private static void requireIdle(Edit edit) {
    if (edit.phase() != Phase.OPEN) {
      throw new MessagingConflictException(edit.phase().busy);
    }
  }

  private static Edit edit(Sqlite.Row row) {
    return new Edit(
        row.text(0),
        row.text(1),
        row.instant(2),
        Phase.of(row.text(3)),
        row.text(4),
        row.text(5),
        row.instant(6),
        row.instant(7),
        row.text(8) == null ? null : new Mark(row.text(8), row.instant(9)));
  }
}
