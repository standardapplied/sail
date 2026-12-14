/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.api.ComputerMaker.Kept;
import ai.singlr.sail.api.ComputerMaker.Place;
import ai.singlr.sail.api.ComputerMaker.Why;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerConfig;
import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.ContainerState;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.Workspaces;
import java.io.IOException;
import java.nio.file.Path;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BiConsumer;
import java.util.function.Function;
import java.util.function.Predicate;

/**
 * Retires a thread's computer on this box's Incus (rule 10), as this box's machinery: deleted when
 * no repository under its dev user's home holds work no remote has; otherwise marked kept, with
 * why, and stopped. A look that cannot be made keeps it too ({@link Why#UNREAD}), so one whose look
 * keeps failing is looked at again a day on, never each pass.
 */
final class ComputerRetirement implements ComputerMaker.Ends {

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
  private final Function<String, List<ProjectDefinition.Repo>> repos;

  /**
   * @param locks the box's lock directory, which a kept mark is written under
   * @param forget erases what this box keeps of a workspace it deleted, by project and name
   * @param repos the repositories a project's definition names, by project
   */
  ComputerRetirement(
      Workspaces workspaces,
      ShellExec shell,
      Path locks,
      Presence presence,
      BiConsumer<String, String> forget,
      Function<String, List<ProjectDefinition.Repo>> repos) {
    this.workspaces = Objects.requireNonNull(workspaces, "workspaces");
    this.git = new WorkspaceGit(shell);
    this.labels = new ContainerConfig(shell, locks);
    this.presence = Objects.requireNonNull(presence, "presence");
    this.forget = Objects.requireNonNull(forget, "forget");
    this.repos = Objects.requireNonNull(repos, "repos");
  }

  /**
   * Deletes {@code place} once {@code enter} admits it, when nothing in it would be lost; its
   * definition's repositories are read missing or not. Answers why it was kept, or empty once it is
   * deleted.
   */
  Optional<Kept> retire(Place place, Workspaces.Entry enter) throws Exception {
    var underHome = underHome(place);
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
   * What deleting stopped {@code place}, still {@code whose}, would lose: its repositories read as
   * a retire reads them, its definition's among them, started for the look and stopped again after.
   * A look that cannot be made, its start included, answers why.
   */
  @Override
  public void stop(Place place, ComputerMaker.Whose whose) throws Exception {
    workspaces.stop(
        place.project(),
        place.workspace(),
        NO_LIVE_RUN,
        found -> requireWhose(place, found, whose),
        Workspaces.Entry.ANY);
  }

  @Override
  public Holdings holdings(Place place, ComputerMaker.Whose whose) throws Exception {
    var underHome = underHome(place);
    var seen = new AtomicReference<Holdings>();
    try {
      workspaces.whileLookedAt(
          place.project(),
          place.workspace(),
          ComputerRules.REQUEST_WAIT,
          found -> requireStopped(place, found, whose),
          running -> seen.set(look(running, underHome)));
    } catch (Workspaces.Absent absent) {
      throw new ComputerMaker.Gone(place);
    } catch (IOException | TimeoutException unread) {
      return Holdings.unreadFor(unread.getMessage());
    }
    return seen.get();
  }

  /** What {@code running}'s repositories hold, or why that could not be read. */
  private Holdings look(BoxInstances.Instance running, List<String> underHome)
      throws InterruptedException {
    try {
      return new Holdings(
          read(running, underHome).map(WorkspaceGit.Held::repositories).orElse(List.of()),
          Optional.empty());
    } catch (IOException | TimeoutException unread) {
      return Holdings.unreadFor(unread.getMessage());
    }
  }

  /**
   * Deletes stopped {@code place}, still {@code whose}, once a look at it, made under the
   * workspace's lock the delete holds ({@link #holdings}'s read, started for it), is what its owner
   * {@code confirmed}; otherwise it is stopped again and left ({@link ComputerMaker.Unconfirmed}).
   * What this box keeps of a deleted one goes too.
   */
  @Override
  public void delete(Place place, ComputerMaker.Whose whose, Predicate<Holdings> confirmed)
      throws Exception {
    var underHome = underHome(place);
    try {
      workspaces.delete(
          place.project(),
          place.workspace(),
          NO_LIVE_RUN,
          found -> requireStopped(place, found, whose),
          found ->
              workspaces.whileRunning(
                  found,
                  running -> {
                    if (!confirmed.test(look(running, underHome))) {
                      throw new ComputerMaker.Unconfirmed(place);
                    }
                  }));
    } catch (Workspaces.Absent absent) {
      throw new ComputerMaker.Gone(place);
    }
    forget.accept(place.project(), place.workspace());
  }

  /**
   * Refuses {@code found}, {@code place}, unless it is still {@code whose}: a thread's own by its
   * label, or a shared one by the owner id its label stores ({@link ComputerMaker.Gone} otherwise).
   */
  private static void requireWhose(
      Place place, BoxInstances.Instance found, ComputerMaker.Whose whose)
      throws ComputerMaker.Gone {
    var held =
        whose.threadId() != null
            ? found.key(BoxInstances.THREAD_KEY).equals(Optional.of(whose.threadId()))
            : found.key(BoxInstances.OWNER_ID_KEY).equals(Optional.of(whose.ownerId()));
    if (!held) {
      throw new ComputerMaker.Gone(place);
    }
  }

  /**
   * As {@link #requireWhose}, and refuses {@code found} running ({@link ComputerMaker.Running}).
   */
  private static void requireStopped(
      Place place, BoxInstances.Instance found, ComputerMaker.Whose whose)
      throws ComputerMaker.Gone, ComputerMaker.Running {
    requireWhose(place, found, whose);
    if (found.state() instanceof ContainerState.Running) {
      throw new ComputerMaker.Running(place);
    }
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
    var held = read(running, declared);
    if (held.isPresent()) {
      throw new Keeping(held.get().unsaved() ? Why.UNSAVED : Why.MISSING, held.get().said());
    }
    if (attended(place, running)) {
      throw new InUse();
    }
  }

  /**
   * What {@code running}'s repositories hold: every one under the dev user's home, {@code declared}
   * (by their path under it) among them, missing or not.
   */
  private Optional<WorkspaceGit.Held> read(BoxInstances.Instance running, List<String> declared)
      throws IOException, TimeoutException, InterruptedException {
    var repos = new LinkedHashSet<>(declared);
    repos.addAll(git.reposIn(running.name(), ContainerExec.DEV_HOME));
    return git.held(running.name(), ContainerExec.DEV_HOME, List.copyOf(repos), "");
  }

  /**
   * The repositories {@code place}'s project's definition names, by their path under the dev user's
   * home, read missing or not.
   */
  private List<String> underHome(Place place) {
    return Objects.requireNonNullElse(
            repos.apply(place.project()), List.<ProjectDefinition.Repo>of())
        .stream()
        .map(repo -> WORKSPACE_IN_HOME + "/" + repo.path())
        .toList();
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
