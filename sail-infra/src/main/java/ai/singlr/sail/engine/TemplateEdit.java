/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Instant;
import java.time.format.DateTimeParseException;
import java.util.Collection;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.TimeoutException;
import java.util.function.Function;
import java.util.function.LongSupplier;
import java.util.function.Supplier;
import java.util.stream.Stream;

/**
 * Hand-editing a project's template: opening an edit session starts the template without anyone's
 * credentials and marks it being edited, and opening one already open starts the template if it
 * stopped and leaves the mark as it is; saving strips and searches it as a build does, stops it,
 * records who saved it with their note and snapshots the next version; discarding stops it,
 * restores the newest version's snapshot and clears the edit mark. The template's lock is held only
 * for the duration of each verb, never across the edit session.
 */
public final class TemplateEdit {

  static final String EDITING_BY_KEY = "user.sail.template.editing.by";
  static final String EDITING_SINCE_KEY = "user.sail.template.editing.since";
  static final String SAVED_BY_KEY = "user.sail.template.saved.by";
  static final String SAVED_AT_KEY = "user.sail.template.saved.at";
  static final String NOTE_KEY = "user.sail.template.note";

  /** The assignments that clear the edit mark. */
  static final List<String> CLOSED = List.of(EDITING_BY_KEY + "=", EDITING_SINCE_KEY + "=");

  private static final int MAX_NOTE_LENGTH = 200;

  /** An open edit session recorded on the template instance. */
  public record Editing(String by, Instant since) {
    public Editing {
      Objects.requireNonNull(by, "by");
      Objects.requireNonNull(since, "since");
    }
  }

  /** The edit session a caller is now in, and whether it was open before they asked. */
  public record Opened(Editing editing, boolean alreadyOpen) {
    public Opened {
      Objects.requireNonNull(editing, "editing");
    }
  }

  /** Who saved the current template version by hand, when, and what they changed. */
  public record Saved(String by, Instant at, String note) {
    public Saved {
      Objects.requireNonNull(by, "by");
      Objects.requireNonNull(at, "at");
      Objects.requireNonNull(note, "note");
    }
  }

  /** A template version saved from an edit session. */
  public record SavedVersion(String project, String instance, String version, Saved saved) {
    public SavedVersion {
      Objects.requireNonNull(project, "project");
      Objects.requireNonNull(instance, "instance");
      Objects.requireNonNull(version, "version");
      Objects.requireNonNull(saved, "saved");
    }
  }

  @FunctionalInterface
  private interface Action<T> {
    T run() throws Exception;
  }

  private final ShellExec observer;
  private final ShellExec shell;
  private final Path locks;
  private final Path projectsDir;
  private final Supplier<Instant> clock;
  private final LongSupplier nanos;

  /**
   * @param observer reads Incus, always for real
   * @param shell makes every change, narrating it instead in a dry run
   * @param locks the box's lock directory, where each verb holds the template's lock
   * @param projectsDir where each project keeps its template build record
   * @param clock supplies the timestamps recorded on open and save
   * @param nanos monotonic clock used to bound waiting on the template's lock
   */
  public TemplateEdit(
      ShellExec observer,
      ShellExec shell,
      Path locks,
      Path projectsDir,
      Supplier<Instant> clock,
      LongSupplier nanos) {
    this.observer = Objects.requireNonNull(observer, "observer");
    this.shell = Objects.requireNonNull(shell, "shell");
    this.locks = Objects.requireNonNull(locks, "locks");
    this.projectsDir = Objects.requireNonNull(projectsDir, "projectsDir");
    this.clock = Objects.requireNonNull(clock, "clock");
    this.nanos = Objects.requireNonNull(nanos, "nanos");
  }

  /** The open edit session recorded on {@code instance}, empty when none is recorded. */
  public static Optional<Editing> editingOf(BoxInstances.Instance instance) {
    var by = instance.key(EDITING_BY_KEY);
    var since = instance.key(EDITING_SINCE_KEY).flatMap(TemplateEdit::parseInstant);
    if (by.isEmpty() || since.isEmpty()) {
      return Optional.empty();
    }
    return Optional.of(new Editing(by.get(), since.get()));
  }

  /** The hand-saved version facts recorded on {@code instance}, empty for a built version. */
  public static Optional<Saved> savedOf(BoxInstances.Instance instance) {
    var by = instance.key(SAVED_BY_KEY);
    var at = instance.key(SAVED_AT_KEY).flatMap(TemplateEdit::parseInstant);
    var note = instance.key(NOTE_KEY);
    if (by.isEmpty() || at.isEmpty() || note.isEmpty()) {
      return Optional.empty();
    }
    return Optional.of(new Saved(by.get(), at.get(), note.get()));
  }

  /**
   * Validates a save note once, before anything is read or changed: stripped, 1 to {@value
   * #MAX_NOTE_LENGTH} characters, no ISO control characters, and at least one letter or digit.
   */
  public static String validateNote(String note) {
    if (note == null) {
      throw new IllegalArgumentException("A note describing what changed is required.");
    }
    if (note.codePoints().anyMatch(Character::isISOControl)) {
      throw new IllegalArgumentException(
          "The note cannot contain control characters such as newlines or tabs.");
    }
    var stripped = note.strip();
    if (stripped.isEmpty()) {
      throw new IllegalArgumentException(
          "A note describing what changed is required (1 to " + MAX_NOTE_LENGTH + " characters).");
    }
    if (stripped.length() > MAX_NOTE_LENGTH) {
      throw new IllegalArgumentException(
          "The note is "
              + stripped.length()
              + " characters, and must be at most "
              + MAX_NOTE_LENGTH
              + ".");
    }
    if (stripped.codePoints().noneMatch(Character::isLetterOrDigit)) {
      throw new IllegalArgumentException("The note must include at least one letter or digit.");
    }
    return stripped;
  }

  /**
   * Opens an edit session on {@code project}'s template for {@code by}: starts the template if it
   * is not running and records the edit mark in one config write, without giving any credentials.
   * When an edit is already open, whoever opened it, the caller is put back in that one: the
   * template is started if it stopped and the recorded opener and time stay as they are.
   */
  public Opened open(String project, String by) throws Exception {
    NameValidator.requireValidProjectName(project);
    requirePerson(by);
    var template = WorkspaceTemplate.nameOf(project);
    return locked(
        project,
        template,
        () -> {
          var running =
              TemplateRecord.read(TemplateRecord.fileOf(projectsDir, project))
                  .filter(TemplateRecord::running);
          if (running.isPresent()) {
            throw Remedied.state(
                project
                    + "'s template has a build that did not finish (started by "
                    + running.get().by()
                    + " at "
                    + running.get().startedAt()
                    + "), so no edit can open yet.",
                Remedy.of(
                    "Wait for it to finish or be cleaned, or build it again: ",
                    Remedy.sail("project template build", project),
                    "."));
          }
          var inspected = new WorkspaceTemplate(observer, shell, locks).inspect(project);
          var existing = inspected.instance().flatMap(TemplateEdit::editingOf);
          if (existing.isPresent()) {
            var edited = inspected.instance().orElseThrow();
            WorkspaceTemplate.requireUsable(observer, edited.pool());
            startIfStopped(edited, template);
            return new Opened(existing.get(), true);
          }
          if (cut(inspected)) {
            throw Remedied.state(
                project + "'s template has a save that did not finish, so no edit is opened.",
                waysOut(project));
          }
          if (inspected.current().isEmpty()) {
            throw Remedied.state(
                project + "'s template has no current version to edit.",
                Remedy.of("Build it first: ", Remedy.sail("project template build", project), "."));
          }
          var instance = inspected.instance().orElseThrow();
          if (instance.key(WorkspaceTemplate.UNPROVEN_KEY).isPresent()) {
            throw Remedied.state(
                project
                    + "'s template may hold credentials from a build that did not finish, so it"
                    + " cannot be edited.",
                Remedy.of(
                    "Build it again first: ", Remedy.sail("project template build", project), "."));
          }
          WorkspaceTemplate.requireUsable(observer, instance.pool());
          var startedHere = startIfStopped(instance, template);
          try {
            var since = clock.get();
            var marked =
                new ContainerConfig(shell, locks)
                    .set(
                        template,
                        List.of(EDITING_BY_KEY + "=" + by, EDITING_SINCE_KEY + "=" + since));
            if (!marked.ok()) {
              throw new IOException(
                  "Could not mark " + template + " as being edited: " + marked.reason());
            }
            return new Opened(new Editing(by, since), false);
          } catch (Exception failure) {
            if (startedHere) {
              stopQuietly(template, failure);
            }
            throw failure;
          }
        });
  }

  /**
   * Saves an open edit on {@code project}'s template as the next version: validates {@code rawNote}
   * first, then under the template's lock starts it if stopped, cleans and searches for the tokens
   * of {@code by} and of whoever opened the edit, stops it, writes the version and saved keys in
   * one call that also clears the edit mark (leaving {@value WorkspaceTemplate#INPUTS_KEY}
   * untouched), and snapshots {@code vN}, so a version's snapshot carries its own record and no
   * mark. A save that fails puts the keys back; one cut between the key write and the snapshot is
   * still an edit to finish ({@link #cut}).
   */
  public SavedVersion save(
      String project, String by, String rawNote, Function<String, Collection<String>> tokensOf)
      throws Exception {
    var note = validateNote(rawNote);
    NameValidator.requireValidProjectName(project);
    requirePerson(by);
    Objects.requireNonNull(tokensOf, "tokensOf");
    var template = WorkspaceTemplate.nameOf(project);
    return locked(
        project,
        template,
        () -> {
          var instance = requireEditing(project);
          WorkspaceTemplate.requireUsable(observer, instance.pool());
          var versions = WorkspaceTemplate.versionNumbers(observer, template);
          var before =
              editingOf(instance).map(Editing::by).or(() -> savedOf(instance).map(Saved::by));
          var tokens =
              Stream.concat(Stream.of(by), before.stream())
                  .distinct()
                  .flatMap(handle -> tokensOf.apply(handle).stream())
                  .distinct()
                  .toList();
          var startedHere = startIfStopped(instance, template);
          try {
            WorkspaceCredentials.clean(shell, template, tokens);
          } catch (Exception failure) {
            var thrown =
                failure instanceof Remedied held
                    ? Remedied.state(
                        held.reason(),
                        Remedy.of(
                            "Remove it in " + template + ", then save again (",
                            Remedy.sail(
                                "project template save", project, "--note", "\"<what changed>\""),
                            ") or discard (",
                            Remedy.sail("project template discard", project),
                            ")."))
                    : failure;
            if (startedHere) {
              stopQuietly(template, thrown);
            }
            throw thrown;
          }
          new ContainerManager(shell).stop(template);
          var version = WorkspaceTemplate.nextVersion(versions, Optional.of(instance));
          var at = clock.get();
          var config = new ContainerConfig(shell, locks);
          var keys =
              List.of(
                  WorkspaceTemplate.CURRENT_KEY + "=" + version,
                  WorkspaceTemplate.LAST_KEY + "=" + version,
                  SAVED_BY_KEY + "=" + by,
                  SAVED_AT_KEY + "=" + at,
                  NOTE_KEY + "=" + note,
                  EDITING_BY_KEY + "=",
                  EDITING_SINCE_KEY + "=");
          try {
            var recorded = config.set(template, keys);
            if (!recorded.ok()) {
              throw new IOException(
                  "Failed to record "
                      + version
                      + " as "
                      + project
                      + "'s current template: "
                      + recorded.reason());
            }
            new SnapshotManager(shell, locks).create(template, version);
          } catch (Exception failure) {
            restoreKeys(config, template, instance, failure);
            throw failure;
          }
          return new SavedVersion(project, template, version, new Saved(by, at, note));
        });
  }

  /**
   * Discards an open edit on {@code project}'s template: stops it if live, restores the newest
   * version's snapshot, clears the edit keys explicitly, and leaves it stopped.
   */
  public String discard(String project) throws Exception {
    NameValidator.requireValidProjectName(project);
    var template = WorkspaceTemplate.nameOf(project);
    return locked(
        project,
        template,
        () -> {
          var instance = requireEditing(project);
          WorkspaceTemplate.requireUsable(observer, instance.pool());
          var newest =
              WorkspaceTemplate.versionNumbers(observer, template).stream()
                  .mapToInt(Integer::intValue)
                  .max();
          if (newest.isEmpty()) {
            throw Remedied.state(
                project + "'s template has no version snapshot to restore.",
                Remedy.of("Build it again: ", Remedy.sail("project template build", project), "."));
          }
          return WorkspaceTemplate.restoreNewest(
              shell, locks, template, instance, newest.getAsInt());
        });
  }

  /** The refusal of a build while an edit is open. */
  static IllegalStateException notBuiltWhileEditing(String project, Editing editing) {
    return Remedied.state(
        project
            + "'s template is being edited by "
            + editing.by()
            + " since "
            + editing.since()
            + ", so it is not built.",
        waysOut(project));
  }

  private static Remedy waysOut(String project) {
    return Remedy.of(
        "Save it (",
        Remedy.sail("project template save", project, "--note", "\"<what changed>\""),
        ") or discard it (",
        Remedy.sail("project template discard", project),
        ").");
  }

  /**
   * Whether a save of the template was cut between its key write and its snapshot: it carries a
   * save's facts and no version is current. The key write clears the edit mark, so a version's
   * snapshot never carries one; this is how save and discard still know there is an edit to finish.
   */
  private static boolean cut(WorkspaceTemplate.Inspection inspected) {
    return inspected.current().isEmpty()
        && inspected.instance().flatMap(TemplateEdit::savedOf).isPresent();
  }

  private static void requirePerson(String by) {
    if (by == null || by.isBlank()) {
      throw new IllegalArgumentException(
          "A template is edited by a person, and this credential names none.");
    }
  }

  private <T> T locked(String project, String template, Action<T> action) throws Exception {
    if (shell.isDryRun()) {
      return action.run();
    }
    try (var held =
        FileMutex.acquireUntil(
                ContainerConfig.lockOf(locks, template),
                nanos.getAsLong() + Workspaces.CREATE_WAIT.toNanos(),
                nanos)
            .orElseThrow(() -> Workspaces.Busy.building(project))) {
      return action.run();
    }
  }

  private BoxInstances.Instance requireEditing(String project)
      throws IOException, InterruptedException, TimeoutException {
    var inspected = new WorkspaceTemplate(observer, shell, locks).inspect(project);
    if (inspected.instance().flatMap(TemplateEdit::editingOf).isEmpty() && !cut(inspected)) {
      throw Remedied.state(
          project + "'s template has no edit open.",
          Remedy.of("Open one first: ", Remedy.sail("project template edit", project), "."));
    }
    return inspected.instance().orElseThrow();
  }

  private boolean startIfStopped(BoxInstances.Instance instance, String template)
      throws IOException, InterruptedException, TimeoutException {
    if (instance.state() instanceof ContainerState.Running) {
      return false;
    }
    new ContainerManager(shell).start(template);
    return true;
  }

  private void stopQuietly(String template, Exception failure) throws InterruptedException {
    try {
      new ContainerManager(shell).stop(template);
    } catch (IOException | TimeoutException stopping) {
      failure.addSuppressed(stopping);
    }
  }

  private static void restoreKeys(
      ContainerConfig config, String template, BoxInstances.Instance before, Exception failure)
      throws InterruptedException {
    var revert =
        List.of(
            WorkspaceTemplate.CURRENT_KEY
                + "="
                + before.key(WorkspaceTemplate.CURRENT_KEY).orElse(""),
            SAVED_BY_KEY + "=" + before.key(SAVED_BY_KEY).orElse(""),
            SAVED_AT_KEY + "=" + before.key(SAVED_AT_KEY).orElse(""),
            NOTE_KEY + "=" + before.key(NOTE_KEY).orElse(""),
            EDITING_BY_KEY + "=" + before.key(EDITING_BY_KEY).orElse(""),
            EDITING_SINCE_KEY + "=" + before.key(EDITING_SINCE_KEY).orElse(""));
    try {
      var reverted = config.set(template, revert);
      if (!reverted.ok()) {
        failure.addSuppressed(
            new IOException("Could not restore keys on " + template + ": " + reverted.reason()));
      }
    } catch (IOException | TimeoutException reverting) {
      failure.addSuppressed(reverting);
    }
  }

  private static Optional<Instant> parseInstant(String value) {
    try {
      return Optional.of(Instant.parse(value));
    } catch (DateTimeParseException unreadable) {
      return Optional.empty();
    }
  }
}
