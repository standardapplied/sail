/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.identity.Actor;
import java.util.EnumSet;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.function.Function;

/**
 * Who types in a template being edited (V5 rule 27), decided in one place for the two that ask: the
 * terminal host, of whoever asks for a session there ({@link #typing}), and the server, of each
 * open edit's editor once they may have stopped being that person ({@link #unseated}). The one who
 * types is the edit's editor: an active person the roster holds, a member of the channel whose
 * Environment the project is who has not left it, and one who builds its template as {@code
 * Access.decide(BUILD_TEMPLATE)} says of the project (rule 2).
 */
public final class TemplateTypists {

  /**
   * How an edit's editor stands in its channel: a member, one who left it or was removed from it,
   * or one who never was its member, as someone who opened the edit with the command line may be.
   */
  private enum Standing {
    MEMBER,
    LEFT,
    NEVER
  }

  /**
   * The edit of a project's template and how its editor stands: their handle (null for an editor
   * the roster no longer holds), whether the roster has them active, their standing in the channel,
   * who created the project, and the edit's phase and mark.
   */
  private record Seat(
      String handle,
      boolean active,
      Standing standing,
      String createdBy,
      TemplateEdits.Phase phase,
      TemplateEdits.Mark mark) {}

  private static final String SEAT_SQL =
      """
      SELECT f.handle, COALESCE(f.status = 'active', 0),
             CASE WHEN e.channel_id IS NULL THEN 'MEMBER'
                  WHEN m.member_id IS NULL THEN 'NEVER'
                  WHEN m.left_at IS NULL THEN 'MEMBER'
                  ELSE 'LEFT' END,
             p.created_by, e.phase, e.mark_by, e.mark_since
      FROM template_edits e
      JOIN projects p ON p.name = e.project
      LEFT JOIN fdes f ON f.id = e.editor
      LEFT JOIN channel_members m ON m.channel_id = e.channel_id AND m.member_id = e.editor
      WHERE e.project = ?1 AND e.editor IS NOT NULL""";

  /** The phases of an edit its editor's running session stays in: its own verbs under way. */
  private static final Set<TemplateEdits.Phase> KEEPS_TYPING =
      EnumSet.of(
          TemplateEdits.Phase.OPEN, TemplateEdits.Phase.SAVING, TemplateEdits.Phase.DISCARDING);

  private final Sqlite db;

  public TemplateTypists(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
  }

  /**
   * The mark of the open edit of {@code project}'s template that {@code who} types in: theirs,
   * idle, and they one who may. Empty for anyone else, another admin included, and while the box
   * runs a verb on the edit.
   */
  public Optional<TemplateEdits.Mark> typing(Actor who, String project) {
    return seat(project)
        .filter(seat -> who.handle().equals(seat.handle()) && seat.active())
        .filter(seat -> seat.standing() == Standing.MEMBER)
        .filter(seat -> seat.phase() == TemplateEdits.Phase.OPEN)
        .filter(seat -> builds(who, project, seat))
        .map(Seat::mark);
  }

  /**
   * Whether {@code who} still types in the edit of {@code project}'s template a session of theirs
   * runs in: its editor still, one who may, while the edit is open or the box saves or discards it
   * for them. A save or a discard that ends well stops the template, which ends the session; one
   * that fails leaves the edit as it was, its terminal with it. Asked of a session already running,
   * so a take-over (the edit someone else's), the edit closed, or its editor no longer one who may
   * ends it, and a verb its own editor asked does not.
   */
  public boolean stillTyping(Actor who, String project) {
    return seat(project)
        .filter(seat -> who.handle().equals(seat.handle()) && seat.active())
        .filter(seat -> seat.standing() == Standing.MEMBER)
        .filter(seat -> KEEPS_TYPING.contains(seat.phase()))
        .filter(seat -> builds(who, project, seat))
        .isPresent();
  }

  /**
   * Whether the editor of the edit of {@code project}'s template stopped being one who types in it:
   * the roster no longer holds them or has them inactive, they left the channel or were removed
   * from it, or they no longer build its template, acting as {@code acting} says a person, by
   * handle, acts now (empty for one who may not act at all). An editor who never was a member of
   * the channel opened the edit with the command line, whose door has its own rule: not being a
   * member unseats them from nothing. False while there is no edit, or one nobody the roster ever
   * held edits.
   */
  public boolean unseated(String project, Function<String, Optional<Actor>> acting) {
    return seat(project)
        .filter(
            seat ->
                seat.handle() == null
                    || seat.standing() == Standing.LEFT
                    || acting
                        .apply(seat.handle())
                        .filter(actor -> builds(actor, project, seat))
                        .isEmpty())
        .isPresent();
  }

  private static boolean builds(Actor who, String project, Seat seat) {
    return Access.decide(who, Action.BUILD_TEMPLATE, Resources.project(project, seat.createdBy()))
        instanceof Decision.Allowed;
  }

  private Optional<Seat> seat(String project) {
    return db.read(
        () ->
            db.queryOne(
                SEAT_SQL,
                row ->
                    new Seat(
                        row.text(0),
                        row.integer(1) == 1,
                        Standing.valueOf(row.text(2)),
                        row.text(3),
                        TemplateEdits.Phase.of(row.text(4)),
                        row.text(5) == null
                            ? null
                            : new TemplateEdits.Mark(row.text(5), row.instant(6))),
                project));
  }
}
