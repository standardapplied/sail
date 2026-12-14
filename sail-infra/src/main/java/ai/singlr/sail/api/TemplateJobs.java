/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.pty.PtyAdmission;
import ai.singlr.sail.store.EnvironmentObjects;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.TemplateEdits;
import java.time.Instant;
import java.time.InstantSource;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executor;
import java.util.function.Supplier;

/**
 * Runs what a channel's template verb asked of the box, off the request that asked it (V5a2, rule
 * 19), and settles the edit it was asked of by what the box did: one verb of a project at a time,
 * under the lock its template is read under ({@link Environments#settled}), so the Environment told
 * after it is the one it left. A verb acts on the edit its row stands for and no other ({@link
 * TemplateEdits.Mark}): one that finds another edit on the box closes its row and touches nothing
 * there. A verb that fails leaves the edit as it was before it, and says why ({@link
 * TemplateNotes}); whatever the failure, its channel is told. A verb with no job (one a restart
 * cut, or one whose end could not be written) is run again as the server starts and on each pass
 * ({@link #recover}): each is safe to repeat.
 */
final class TemplateJobs {

  static final String EDITOR_GONE = "This edit's editor may no longer act on this box.";
  static final String OPENED_OUTSIDE =
      "Someone else opened an edit of this template on the box a moment ago.";
  static final String CLOSED_ON_THE_BOX =
      "This edit was closed on the box, and another is open there now: nothing of it was saved or"
          + " discarded.";
  static final String TEMPLATE_GONE =
      "The template this edit was open on is gone from the box, so the edit is closed. Build the"
          + " template again.";

  private final Environments environments;
  private final TemplateEdits edits;
  private final TemplateBox box;
  private final TemplateNotes notes;
  private final TemplateTending tending;
  private final Executor executor;
  private final InstantSource clock;

  /**
   * How many hold each channel's verb now, by channel: a verb asked, from before its write until
   * its job holds it, and each job queued, until it ends. A channel held is one {@link #recover}
   * leaves.
   */
  private final Map<String, Integer> holding = new ConcurrentHashMap<>();

  /**
   * How many verbs people asked of each channel's edit since this server started, by channel: what
   * a job the pass queued compares with what it was when the pass read the edit.
   */
  private final Map<String, Integer> verbsAsked = new ConcurrentHashMap<>();

  /** What {@link #queue} is given for a verb a person asked, which no pass read. */
  private static final int ASKED = -1;

  private final Set<String> resuming = ConcurrentHashMap.newKeySet();

  /** What the last read of each channel's template said that would close its idle edit. */
  private final Map<String, Doubt> doubted = new ConcurrentHashMap<>();

  /**
   * @param tending told each template an edit's verb entered, which its idle time counts from
   */
  TemplateJobs(
      Environments environments,
      TemplateEdits edits,
      TemplateBox box,
      TemplateNotes notes,
      TemplateTending tending,
      Executor executor,
      InstantSource clock) {
    this.environments = Objects.requireNonNull(environments, "environments");
    this.edits = Objects.requireNonNull(edits, "edits");
    this.box = Objects.requireNonNull(box, "box");
    this.notes = Objects.requireNonNull(notes, "notes");
    this.tending = Objects.requireNonNull(tending, "tending");
    this.executor = Objects.requireNonNull(executor, "executor");
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /** Who keeps the templates of open edits to who is at them, told each one a verb entered. */
  TemplateTending tending() {
    return tending;
  }

  /**
   * Builds {@code project}'s template as the bound actor, {@code builder} by handle, asked at
   * {@code at}: a build that cannot begin is recorded as one that ended at once, in its words. Its
   * end is read before the build asked stops being laid over it ({@link Environments#built}).
   */
  void build(String project, String builder, Instant at) {
    executor.execute(
        Actor.carrying(
            () -> {
              try {
                box.build(project);
              } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
              } catch (Exception failed) {
                ComputerStarts.reasonOf(failed);
                box.neverBegan(project, builder, at, failed);
              } finally {
                environments.built(project, () -> notes.began(project));
              }
            }));
  }

  /**
   * Asks {@code verb} of channel {@code channelId}'s edit, which writes it, and runs it when it
   * began one: the channel is held from before the write until the verb's job holds it, so no pass
   * finds the verb written and no job holding it ({@link #recover}), and none runs it twice; and it
   * is counted asked before it is written, so a job the pass queued from an earlier read runs
   * nothing of it.
   */
  EnvironmentStore.Asked asking(String channelId, Supplier<EnvironmentStore.Asked> verb) {
    hold(channelId);
    try {
      verbsAsked.merge(channelId, 1, Integer::sum);
      var asked = verb.get();
      if (asked.began()) {
        run(channelId, asked.project());
      }
      return asked;
    } finally {
      release(channelId);
    }
  }

  /** Runs the verb channel {@code channelId}'s edit of {@code project}'s template waits on. */
  void run(String channelId, String project) {
    hold(channelId);
    queue(channelId, project, ASKED);
  }

  /**
   * Runs again, as this box's machinery, every verb of a channel of {@code linked} that nothing of
   * this server's holds: one a restart cut, and one that ended with nothing written of it. A
   * channel is held for the job queued here in the one step that finds it free. What people had
   * asked of each channel is read before the edits are, so a job queued here runs nothing once a
   * person asked a verb since: what it read may be the verb before, and the person's own job runs
   * theirs.
   */
  void recover(List<EnvironmentStore.Linked> linked) {
    var projects = TemplateTending.projects(linked);
    var askedBefore = Map.copyOf(verbsAsked);
    Actor.run(
        Actor.system(),
        () ->
            edits.all().stream()
                .filter(edit -> edit.phase() != TemplateEdits.Phase.OPEN)
                .filter(edit -> projects.containsKey(edit.channelId()))
                .filter(edit -> holdIfFree(edit.channelId()))
                .forEach(
                    edit ->
                        queue(
                            edit.channelId(),
                            projects.get(edit.channelId()),
                            askedBefore.getOrDefault(edit.channelId(), 0))));
  }

  /**
   * Queues the verb channel {@code channelId}'s edit waits on, under the hold its caller took for
   * it, which its job lets go as it ends: the edit read again when its turn comes, and nothing done
   * when it waits on no verb then (another job settled it). {@code readAt} is {@link #ASKED} for a
   * verb a person asked; for one the pass runs again, which this server did not see asked and whose
   * end on the box it may have missed, how many verbs people had asked of the channel when the pass
   * read it: the job runs nothing once that moved.
   */
  private void queue(String channelId, String project, int readAt) {
    var again = readAt != ASKED;
    try {
      executor.execute(
          Actor.carrying(
              () -> {
                try {
                  environments.settled(
                      project,
                      () ->
                          edits
                              .find(channelId)
                              .filter(edit -> edit.phase() != TemplateEdits.Phase.OPEN)
                              .filter(
                                  edit -> !again || readAt == verbsAsked.getOrDefault(channelId, 0))
                              .ifPresent(edit -> run(edit, project, again)));
                } finally {
                  release(channelId);
                }
              }));
    } catch (RuntimeException unqueued) {
      release(channelId);
      throw unqueued;
    }
  }

  private void hold(String channelId) {
    holding.merge(channelId, 1, Integer::sum);
  }

  /** Holds channel {@code channelId} when nothing holds it: whether it did. */
  private boolean holdIfFree(String channelId) {
    return holding.putIfAbsent(channelId, 1) == null;
  }

  private void release(String channelId) {
    holding.computeIfPresent(channelId, (channel, held) -> held == 1 ? null : held - 1);
  }

  /**
   * Starts {@code project}'s edited template for the terminal of person {@code personId}, its
   * editor in channel {@code channelId}, when it is not known to run: the terminal host starts it
   * too, and this tells the channel sooner. One start of a project waits at a time, and it starts
   * nothing once the edit is no longer theirs.
   */
  void resume(String channelId, String project, String personId) {
    if (!resuming.add(project)) {
      return;
    }
    executor.execute(
        Actor.carrying(
            () ->
                environments.settled(
                    project,
                    () -> {
                      resuming.remove(project);
                      edits
                          .find(channelId)
                          .filter(edit -> edit.phase() == TemplateEdits.Phase.OPEN)
                          .filter(edit -> edit.by(personId))
                          .ifPresent(edit -> resume(edit, project));
                    })));
  }

  private void resume(TemplateEdits.Edit edit, String project) {
    try {
      box.resume(project, markOf(edit));
      tending.entered(project);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    } catch (Exception failed) {
      ComputerStarts.reasonOf(failed);
    }
  }

  /**
   * Holds channel {@code channelId}'s edit to what the box says of {@code project}'s template
   * ({@code status}), under the project's lock. Two words of the box close an idle edit the server
   * holds, and neither is taken on one read: a template gone from the box (nothing of it can be
   * saved, so it is said as an edit that failed), and another edit open there than the row's
   * (closed and opened again on the box, or a take-over the box did that could not be written: the
   * row closes and the box's edit is adopted). Incus can list an instance that another change holds
   * with none of its keys, which reads as either; so each is acted on only when two reads in a row
   * say the same, the second confirmed under the template's lock ({@link TemplateBox#held}).
   */
  void reconcile(String channelId, String project, TemplateBuildService.Status status) {
    var current = status.current().isPresent();
    var seen =
        status.present()
            ? status
                .editing()
                .map(
                    mark ->
                        TemplateEdits.Seen.marked(
                            mark.by(), mark.since(), current, status.running()))
                .orElseGet(() -> TemplateEdits.Seen.unmarked(current, status.running()))
            : TemplateEdits.Seen.gone();
    var idle = edits.find(channelId).filter(edit -> edit.phase() == TemplateEdits.Phase.OPEN);
    var doubt = idle.flatMap(edit -> doubt(edit, seen));
    if (doubt.isEmpty()) {
      doubted.remove(channelId);
    } else if (!doubt.equals(Optional.ofNullable(doubted.put(channelId, doubt.get())))
        || !confirmed(idle.get(), project, doubt.get())) {
      return;
    }
    doubted.remove(channelId);
    if (doubt.flatMap(Doubt::mark).isPresent()) {
      edits.replaced(channelId, doubt.get().mark().get());
      return;
    }
    edits
        .reconcile(channelId, seen)
        .lost()
        .ifPresent(
            edit ->
                notes.failed(
                    project,
                    new EnvironmentStore.Failure(
                        TemplateEdits.Phase.OPENING.verb(),
                        editorOf(edit),
                        clock.instant(),
                        TEMPLATE_GONE,
                        null)));
  }

  /**
   * What the box says of an idle edit that would close it: its template gone (no mark), or another
   * edit open there (that edit's mark).
   */
  private record Doubt(Optional<TemplateEdits.Mark> mark) {}

  /** The doubt {@code seen} casts on idle {@code edit}, if any. */
  private static Optional<Doubt> doubt(TemplateEdits.Edit edit, TemplateEdits.Seen seen) {
    if (!seen.present()) {
      return Optional.of(new Doubt(Optional.empty()));
    }
    return seen.mark()
        .filter(mark -> edit.mark() != null && !mark.equals(edit.mark()))
        .map(mark -> new Doubt(Optional.of(mark)));
  }

  /**
   * Whether the box, read again under the template's lock, says of {@code edit} what {@code doubt}
   * says: gone, or holding another edit. A box that cannot say now confirms nothing.
   */
  private boolean confirmed(TemplateEdits.Edit edit, String project, Doubt doubt) {
    try {
      var held = box.held(project, markOf(edit));
      return doubt.mark().isPresent()
          ? held == TemplateEdit.Held.ANOTHER
          : held == TemplateEdit.Held.GONE;
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return false;
    } catch (Exception unread) {
      ComputerStarts.reasonOf(unread);
      return false;
    }
  }

  /** The mark the box holds {@code edit} under, as the engine reads one. */
  static TemplateEdit.Editing markOf(TemplateEdits.Edit edit) {
    return new TemplateEdit.Editing(edit.mark().by(), edit.mark().since());
  }

  /**
   * Runs the verb {@code edit} waits on, never an open edit's, which waits on none: an edit a verb
   * runs on is always a person's, the one who asked it, so its editor is never the nobody an edit
   * adopted from the box may have. A save or a discard run {@code again} that the box had finished
   * (it holds that edit no more) is only settled, and a discard of a template gone from the box has
   * nothing to restore: the edit closes. A verb run {@code again} that ends well is no longer the
   * one that failed, when it was said so.
   */
  private void run(TemplateEdits.Edit edit, String project, boolean again) {
    var channel = edit.channelId();
    try {
      switch (edit.phase()) {
        case OPENING -> open(edit, project);
        case SAVING -> {
          if (!(again && finished(edit, project))) {
            box.save(project, handleOf(edit), edit.note(), markOf(edit));
          }
          edits.closed(channel, TemplateEdits.Phase.SAVING);
        }
        case DISCARDING -> {
          if (!(again && finished(edit, project))
              && box.held(project, markOf(edit)) != TemplateEdit.Held.GONE) {
            box.discard(project, markOf(edit));
          }
          edits.closed(channel, TemplateEdits.Phase.DISCARDING);
        }
        case TAKING_OVER -> {
          var mark = new TemplateEdits.Mark(handleOf(edit), edit.since());
          box.takeOver(project, mark.by(), mark.since(), markOf(edit));
          edits.tookOver(channel, mark);
        }
      }
      if (again) {
        notes.asks(project);
      }
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    } catch (Exception failed) {
      ended(edit, project, failed, again);
    }
  }

  /**
   * Whether the box no longer holds {@code edit} open as the edit it was: it finished the save or
   * the discard before the server that asked it stopped. A box that cannot say has not.
   */
  private boolean finished(TemplateEdits.Edit edit, String project) throws InterruptedException {
    try {
      return box.held(project, markOf(edit)) != TemplateEdit.Held.OPEN;
    } catch (InterruptedException interrupted) {
      throw interrupted;
    } catch (Exception unread) {
      ComputerStarts.reasonOf(unread);
      return false;
    }
  }

  /**
   * Settles {@code edit} after its verb {@code failed}, and says so. The box holding another edit
   * than this one closes it, since it is that edit no more; said as the verb's failure unless the
   * verb was run {@code again}, when its end on the box is what was missed. Any other failure
   * leaves the edit as it was before the verb. A settling that cannot be written leaves the verb to
   * be run again by the next pass ({@link #recover}), and the failure is said all the same.
   */
  private void ended(TemplateEdits.Edit edit, String project, Exception failed, boolean again) {
    var another = failed instanceof TemplateEdit.NotThatEdit;
    try {
      if (another) {
        edits.closed(edit.channelId(), edit.phase());
      } else {
        undo(edit);
      }
    } catch (RuntimeException unwritten) {
      ApiLog.unexpected("settling the edit of " + project + "'s template", unwritten);
    }
    if (another && again) {
      return;
    }
    notes.failed(
        project,
        new EnvironmentStore.Failure(
            edit.phase().verb(),
            editorOf(edit),
            clock.instant(),
            another ? CLOSED_ON_THE_BOX : reasonOf(failed),
            Optional.of(Remedied.remedyOf(failed))
                .filter(remedy -> !remedy.isEmpty())
                .map(remedy -> remedy.toMaps())
                .orElse(null)));
  }

  private static String editorOf(TemplateEdits.Edit edit) {
    return Objects.requireNonNullElse(edit.editor(), EnvironmentObjects.SAIL);
  }

  /**
   * Why a verb failed, beside what to do about it: a failure that names its remedy apart says its
   * reason alone, since its message holds the remedy too, which the wire carries once; one that
   * says nothing is the runner's.
   */
  private static String reasonOf(Exception failed) {
    var said = failed instanceof Remedied told ? told.reason() : ComputerStarts.reasonOf(failed);
    return Strings.isBlank(said) ? PtyAdmission.Unavailable.UNFINISHED : said;
  }

  /**
   * Opens {@code edit}: an edit someone opened on the box in the moment before is theirs, and the
   * one asked is refused in words.
   */
  private void open(TemplateEdits.Edit edit, String project) throws Exception {
    var handle = handleOf(edit);
    var opened = box.open(project, handle);
    if (opened.alreadyOpen() && !opened.editing().by().equals(handle)) {
      throw new IllegalArgumentException(OPENED_OUTSIDE);
    }
    edits.opened(
        edit.channelId(), new TemplateEdits.Mark(opened.editing().by(), opened.editing().since()));
    tending.entered(project);
  }

  /** Leaves {@code edit} as it was before the verb that failed. */
  private void undo(TemplateEdits.Edit edit) {
    switch (edit.phase()) {
      case OPENING -> edits.closed(edit.channelId(), TemplateEdits.Phase.OPENING);
      case TAKING_OVER -> edits.handedBack(edit.channelId());
      default -> edits.reopened(edit.channelId(), edit.phase());
    }
  }

  private String handleOf(TemplateEdits.Edit edit) {
    return edits
        .handleOf(edit.editor())
        .orElseThrow(() -> new IllegalArgumentException(EDITOR_GONE));
  }
}
