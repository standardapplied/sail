/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;

/**
 * The box's side of a thread's computer: what it can make now, and making, starting, stopping,
 * seeing and retiring the workspace a computer is. The one seam between {@link ComputerStarts} and
 * {@link ComputerLifecycle}, which decide, and Incus ({@link IncusComputers}), which a unit test
 * never reaches.
 */
public interface ComputerMaker {

  /** Workspace {@code workspace} of project {@code project}. */
  record Place(String project, String workspace) {}

  /** What a project's computers are made from now. */
  sealed interface Readiness {}

  /** A computer is cloned from version {@code templateVersion} of the project's template. */
  record Ready(String templateVersion) implements Readiness {}

  /** The project's template has no version yet. */
  record NoTemplate() implements Readiness {}

  /** The box makes no computer now, said in {@code words}: no Incus, no ZFS pool. */
  record Unavailable(String words) implements Readiness {}

  /**
   * Every workspace on the box as one read of Incus says it: whether each runs, those someone is at
   * now ({@link Presence}: a terminal attached, a files connection, a shell or a process of its
   * own, never a session whose window was closed), those kept with what they hold, and the thread
   * each is the computer of, by its label. {@code unattended} says why who is at them could not be
   * read, when it could not: {@code attended} is then empty, and says nothing.
   */
  record Seen(
      Map<Place, Boolean> running,
      Set<Place> attended,
      Set<Place> kept,
      Map<Place, String> threads,
      Optional<String> unattended) {
    public Seen {
      running = Map.copyOf(running);
      attended = Set.copyOf(attended);
      kept = Set.copyOf(kept);
      threads = Map.copyOf(threads);
      Objects.requireNonNull(unattended, "unattended");
    }
  }

  /** A computer that shared its owner's workspace found it gone, so it is started no more. */
  final class Gone extends Exception {
    Gone(Place place) {
      super("Workspace " + place.workspace() + " of " + place.project() + " is gone.");
    }
  }

  /** Whether the box holds a project named {@code project}. */
  boolean hasProject(String project);

  /** What {@code project}'s computers are made from now, read without waiting on a build. */
  Readiness readiness(String project);

  /**
   * Makes thread {@code threadId}'s computer {@code place}, titled {@code title} in its owner's
   * Workspaces list, as the bound actor, its owner, or starts it when it is whole already; one that
   * is {@code shared} is never made, and is {@link Gone} once absent or no longer labelled for its
   * owner. Answers the template version it is a clone of, as made or as labelled when only started
   * (null for a workspace that says none).
   */
  String bringUp(Place place, String threadId, String title, boolean shared) throws Exception;

  /** The box's workspaces now ({@link Seen}). */
  Seen seen() throws Exception;

  /**
   * Stops {@code place}, as this box's machinery, while it is the computer of {@code threadId}
   * (null for one shared with its owner's other threads); refused otherwise.
   */
  void stop(Place place, String threadId) throws Exception;

  /**
   * Stops {@code place} as {@link #stop} does, only while nobody is at it ({@link Presence}), which
   * is asked under the workspace's lock with the stop: whoever is at it by then is seen, and a new
   * terminal or a turn that enters it after waits for that lock and starts it again. A client that
   * attaches to a session already there while it stops takes no lock, and loses that session with
   * the stop. Whether it is stopped now; when who is at it cannot be read it is left running, and
   * that is thrown.
   */
  boolean rest(Place place, String threadId) throws Exception;

  /**
   * Deletes {@code place}, thread {@code threadId}'s computer, as this box's machinery, when its
   * repositories hold nothing unpushed; otherwise marks it kept and leaves it stopped, as it does
   * when they could not be looked at. Answers why it was kept, or empty once it is deleted; one
   * someone is at ({@link Presence}) is refused, left as it is.
   */
  Optional<Kept> retire(Place place, String threadId) throws Exception;

  /** Why a computer is kept ({@code why}), and in the server log's words ({@code detail}). */
  record Kept(Why why, String detail) {}

  /** What keeps a computer that was to be deleted, each said in its own words (rule 10). */
  enum Why {
    /** A repository holds work no remote has: changes, untracked files, a stash, commits. */
    UNSAVED,
    /** A repository its Environment names is not in it, so what it held cannot be read. */
    MISSING,
    /** Its repositories could not be looked at: it would not start, or a look failed. */
    UNREAD
  }
}
