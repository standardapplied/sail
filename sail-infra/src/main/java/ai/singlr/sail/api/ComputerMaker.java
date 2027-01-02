/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.BoxInstances;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.function.Predicate;

/**
 * The box's side of a thread's computer: what it can make now, and making, starting, stopping,
 * seeing and retiring the workspace a computer is. The one seam between {@link ComputerStarts} and
 * {@link ComputerLifecycle}, which decide, and Incus ({@link IncusComputers}), which a unit test
 * never reaches.
 */
public interface ComputerMaker {

  /** Workspace {@code workspace} of project {@code project}. */
  record Place(String project, String workspace) {}

  /**
   * Whose computer a workspace must still be to be acted on: thread {@code threadId}'s own, by its
   * label; or, for one a thread shares with its owner's other threads ({@code threadId} null), the
   * workspace of person {@code ownerId}, by the id its owner label stores.
   */
  record Whose(String threadId, String ownerId) {

    /** Thread {@code threadId}'s own computer. */
    static Whose thread(String threadId) {
      return new Whose(Objects.requireNonNull(threadId, "threadId"), null);
    }

    /** The workspace of {@code ownerId} that a thread shares with their other threads. */
    static Whose sharedOf(String ownerId) {
      return new Whose(null, Objects.requireNonNull(ownerId, "ownerId"));
    }

    /** Whether workspace {@code found} is still this, by its thread label or its owner id label. */
    boolean holds(BoxInstances.Instance found) {
      return threadId != null
          ? found.key(BoxInstances.THREAD_KEY).equals(Optional.of(threadId))
          : found.key(BoxInstances.OWNER_ID_KEY).equals(Optional.of(ownerId));
    }
  }

  /** What a project's computers are made from now. */
  sealed interface Readiness {}

  /** A computer is cloned from version {@code templateVersion} of the project's template. */
  record Ready(String templateVersion) implements Readiness {}

  /** The project's template has no version yet. */
  record NoTemplate() implements Readiness {}

  /** The box makes no computer now, said in {@code words}: no Incus, no ZFS pool. */
  record Unavailable(String words) implements Readiness {}

  /**
   * The requested remote runner is offline or revoked (surfaced as {@code 409} on {@code
   * runner_id}).
   */
  record RunnerUnavailable(String words) implements Readiness {}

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
      Optional<String> unattended,
      Set<String> unreachableRunners,
      Map<String, Seen> remote) {

    /** Empty snapshot used when a remote runner reports no computers. */
    public static final Seen EMPTY =
        new Seen(Map.of(), Set.of(), Set.of(), Map.of(), Optional.empty());

    public Seen {
      running = Map.copyOf(running);
      attended = Set.copyOf(attended);
      kept = Set.copyOf(kept);
      threads = Map.copyOf(threads);
      Objects.requireNonNull(unattended, "unattended");
      unreachableRunners = unreachableRunners == null ? Set.of() : Set.copyOf(unreachableRunners);
      remote = remote == null ? Map.of() : Map.copyOf(remote);
    }

    public Seen(
        Map<Place, Boolean> running,
        Set<Place> attended,
        Set<Place> kept,
        Map<Place, String> threads,
        Optional<String> unattended) {
      this(running, attended, kept, threads, unattended, Set.of(), Map.of());
    }

    /** Returns the snapshot scoped to {@code runnerId} (null for the local box). */
    public Seen forRunner(String runnerId) {
      return runnerId == null ? this : remote.getOrDefault(runnerId, EMPTY);
    }
  }

  /** A computer that shared its owner's workspace found it gone, so it is started no more. */
  final class Gone extends Exception {
    Gone(Place place) {
      super("Workspace " + place.workspace() + " of " + place.project() + " is gone.");
    }
  }

  /** A stopped computer was found running, so what was asked of it stopped is not done. */
  final class Running extends Exception {
    Running(Place place) {
      super("Workspace " + place.workspace() + " of " + place.project() + " is running.");
    }
  }

  /**
   * Whether local Incus is available on the control-plane box for explicit {@code "local"} pins.
   */
  default boolean localAvailable() {
    return true;
  }

  /** Whether the box holds a project named {@code project}. */
  boolean hasProject(String project);

  /** What {@code project}'s computers are made from now, read without waiting on a build. */
  Readiness readiness(String project);

  /**
   * What {@code project}'s computers are made from when targeting optional {@code runnerId} (null
   * for automatic scheduling or local box).
   */
  default Readiness readiness(String project, String runnerId) {
    return readiness(project);
  }

  /**
   * Makes thread {@code threadId}'s computer {@code place}, titled {@code title} in its owner's
   * Workspaces list, as the bound actor, its owner, or starts it when it is whole already; one that
   * is {@code shared} is never made, and is {@link Gone} once absent or no longer labelled for its
   * owner. Answers the template version it is a clone of, as made or as labelled when only started
   * (null for a workspace that says none).
   */
  String bringUp(Place place, String threadId, String title, boolean shared) throws Exception;

  /**
   * Makes or starts {@code place} for {@code threadId}, skipping automatic cloud runner selection
   * when {@code pinLocal} is {@code true}.
   */
  default String bringUp(
      Place place, String threadId, String title, boolean shared, boolean pinLocal)
      throws Exception {
    return bringUp(place, threadId, title, shared);
  }

  /** The box's workspaces now ({@link Seen}). */
  Seen seen() throws Exception;

  /**
   * What ends a computer as this box's machinery: its stop, the look at what a delete would lose,
   * and its delete ({@link Ends}).
   */
  Ends ends();

  /** A computer stopped, looked at and deleted on the box, each while it is still {@code whose}. */
  interface Ends {
    /**
     * Stops {@code place}, as this box's machinery, while it is {@code whose}; refused otherwise.
     */
    void stop(Place place, Whose whose) throws Exception;

    /**
     * What deleting stopped {@code place}, {@code whose}, would lose ({@link Holdings}), looked at
     * as this box's machinery under the workspace's lock: started for the look and stopped again
     * after. A look that cannot be made answers why; one no longer {@code whose}, or running, is
     * refused.
     */
    Holdings holdings(Place place, Whose whose) throws Exception;

    /**
     * Deletes stopped {@code place}, {@code whose}, as this box's machinery, once a look at it made
     * under the workspace's lock, the one the delete holds, is what its owner {@code confirmed}: so
     * nothing a start or an edit put in it since their look is lost. One running, or no longer
     * {@code whose}, is refused there and left; one whose look is not confirmed ({@link
     * Unconfirmed}) is left stopped; a look that cannot be made is a look that reads so ({@link
     * Holdings#unreadFor}).
     */
    void delete(Place place, Whose whose, Predicate<Holdings> confirmed) throws Exception;
  }

  /** A computer to delete holds what its owner did not confirm losing, so it is left. */
  final class Unconfirmed extends Exception {
    public Unconfirmed(Place place) {
      super(
          "Workspace "
              + place.workspace()
              + " of "
              + place.project()
              + " holds what its owner did not confirm losing.");
    }
  }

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
