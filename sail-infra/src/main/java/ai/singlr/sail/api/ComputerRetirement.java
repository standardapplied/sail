/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.api.ComputerMaker.Kept;
import ai.singlr.sail.api.ComputerMaker.Place;
import ai.singlr.sail.api.ComputerMaker.Why;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerConfig;
import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.Workspaces;
import java.io.IOException;
import java.nio.file.Path;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.TimeoutException;
import java.util.function.BiConsumer;
import java.util.function.Predicate;

/**
 * Retires a thread's computer on this box's Incus (rule 10), as this box's machinery: deleted when
 * no repository under its dev user's home holds work no remote has; otherwise marked kept, with
 * why, and stopped. A look that cannot be made keeps it too ({@link Why#UNREAD}), so one whose look
 * keeps failing is looked at again a day on, never each pass.
 */
final class ComputerRetirement {

  /** Why a retiring workspace is kept: what deleting it would lose, or that no look could tell. */
  private static final class Keeping extends Exception {
    private final Why why;

    Keeping(Why why, String detail) {
      super(detail);
      this.why = why;
    }
  }

  /** Someone is at the computer: not deleted, nor kept, but left for the next pass. */
  private static final class InUse extends IllegalStateException {
    InUse() {
      super("someone is at it, so it is left for the next pass");
    }
  }

  /** The workspace folder's path under the dev user's home, which a retire reads from. */
  private static final String WORKSPACE_IN_HOME =
      ContainerExec.DEV_WORKSPACE.substring(ContainerExec.DEV_HOME.length() + 1);

  /** No run of a spec lives in a thread's computer: it is no spec's workspace. */
  private static final Predicate<String> NO_LIVE_RUN = Predicate.isEqual(null);

  private final Workspaces workspaces;
  private final WorkspaceGit git;
  private final ContainerConfig labels;
  private final Presence presence;
  private final BiConsumer<String, String> forget;

  /**
   * @param locks the box's lock directory, which a kept mark is written under
   * @param forget erases what this box keeps of a workspace it deleted, by project and name
   */
  ComputerRetirement(
      Workspaces workspaces,
      ShellExec shell,
      Path locks,
      Presence presence,
      BiConsumer<String, String> forget) {
    this.workspaces = Objects.requireNonNull(workspaces, "workspaces");
    this.git = new WorkspaceGit(shell);
    this.labels = new ContainerConfig(shell, locks);
    this.presence = Objects.requireNonNull(presence, "presence");
    this.forget = Objects.requireNonNull(forget, "forget");
  }

  /**
   * Deletes {@code place} once {@code enter} admits it, when nothing in it would be lost; {@code
   * declared}, its definition's repositories by their path under the workspace folder, are read
   * missing or not. Answers why it was kept, or empty once it is deleted.
   */
  Optional<Kept> retire(Place place, List<String> declared, Workspaces.Entry enter)
      throws Exception {
    var underHome = declared.stream().map(path -> WORKSPACE_IN_HOME + "/" + path).toList();
    try {
      workspaces.delete(
          place.project(),
          place.workspace(),
          NO_LIVE_RUN,
          enter,
          found -> looked(place, found, underHome));
    } catch (Keeping kept) {
      var instance = place.project() + "-" + place.workspace();
      var written = labels.set(instance, List.of(BoxInstances.KEPT_KEY + "=" + kept.getMessage()));
      if (!written.ok()) {
        throw new IOException("could not mark " + instance + " kept: " + written.reason());
      }
      workspaces.stop(place.project(), place.workspace(), NO_LIVE_RUN);
      return Optional.of(new Kept(kept.why, kept.getMessage()));
    }
    forget.accept(place.project(), place.workspace());
    return Optional.empty();
  }

  /**
   * Clears the kept mark of {@code instance}, started again: the next retire looks at once. One
   * that cannot be cleared is logged and left, which only holds that look back a day.
   */
  void unkept(String instance) throws InterruptedException {
    try {
      var cleared = labels.set(instance, List.of(BoxInstances.KEPT_KEY + "="));
      if (!cleared.ok()) {
        throw new IOException(cleared.reason());
      }
    } catch (IOException | TimeoutException unwritten) {
      ApiLog.unexpected("clearing the kept mark of " + instance, unwritten);
    }
  }

  /**
   * {@link #requireNothingIn} {@code found}, started for the look when stopped and stopped again
   * after: a look that cannot be made, the start included, keeps it ({@link Why#UNREAD}).
   */
  private void looked(Place place, BoxInstances.Instance found, List<String> declared)
      throws Exception {
    try {
      workspaces.whileRunning(found, running -> requireNothingIn(place, running, declared));
    } catch (IOException | TimeoutException unread) {
      throw new Keeping(Why.UNREAD, "could not look at what it holds: " + unread.getMessage());
    }
  }

  /**
   * Refuses, with what it would lose, deleting {@code running}: in any repository under the dev
   * user's home ({@link WorkspaceGit#REPOS}), its definition's or one made by hand, uncommitted
   * changes (staged or not), untracked files (ignored ones are not work: build output,
   * dependencies), a stash, or commits no remote has ({@link Why#UNSAVED}); else a definition's
   * repository missing ({@link Why#MISSING}). Someone at it ({@link Presence}) refuses it for now
   * ({@link InUse}); a session whose window was closed does not.
   */
  private void requireNothingIn(Place place, BoxInstances.Instance running, List<String> declared)
      throws Exception {
    var repos = new LinkedHashSet<>(declared);
    repos.addAll(git.reposIn(running.name(), ContainerExec.DEV_HOME));
    var held = git.held(running.name(), ContainerExec.DEV_HOME, List.copyOf(repos), "");
    if (held.isPresent()) {
      throw new Keeping(held.get().unsaved() ? Why.UNSAVED : Why.MISSING, held.get().said());
    }
    if (attended(place, running)) {
      throw new InUse();
    }
  }

  /**
   * Whether someone is at {@code running}, {@code place}'s workspace. One nobody can say that of is
   * left as it is for the next pass, never kept as one whose look failed.
   */
  private boolean attended(Place place, BoxInstances.Instance running) throws InterruptedException {
    try {
      return presence.at(place, running.name());
    } catch (IOException | TimeoutException unread) {
      throw new IllegalStateException(
          "who is at it could not be read, so it is left for the next pass: " + unread.getMessage(),
          unread);
    }
  }
}
