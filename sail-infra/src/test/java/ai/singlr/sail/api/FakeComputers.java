/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.identity.Actor;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.function.BiConsumer;
import java.util.function.Function;
import java.util.function.Predicate;

/**
 * A box's computers for tests of {@link ComputerStarts}, {@link ComputerLifecycle} and the turns
 * that ask for them: workspaces it holds by place, each running or not, made and started only as
 * asked, and every call it was asked, with the actor it was asked as. It answers only for what it
 * holds: a shared place it does not hold is {@link ComputerMaker.Gone}.
 */
final class FakeComputers implements ComputerMaker, ComputerMaker.Ends {

  /** One call to make or start a computer: where, for which thread, shared, and as whom. */
  record BroughtUp(Place place, String threadId, boolean shared, String as) {}

  final Set<String> projects = new HashSet<>(Set.of("acme", "beta"));
  final Map<Place, Boolean> running = new LinkedHashMap<>();

  /** The places someone is at, as the pass reads them and as a rest asks again under its lock. */
  final Set<Place> attended = new HashSet<>();

  final Set<Place> kept = new HashSet<>();

  /** Why each place is kept when retired; one not here is deleted. */
  final Map<Place, Why> holdsWork = new HashMap<>();

  final Map<Place, String> threads = new LinkedHashMap<>();
  final List<BroughtUp> broughtUp = new ArrayList<>();
  final List<Place> stopped = new ArrayList<>();
  final List<Place> retired = new ArrayList<>();

  /** What each place holds when looked at; one not here holds nothing. */
  final Map<Place, Holdings> holdings = new HashMap<>();

  final List<Place> looked = new ArrayList<>();
  final List<Place> deleted = new ArrayList<>();

  /** What a look throws, while set: the workspace's lock held, say. */
  volatile Exception lookFailure;

  /**
   * Runs as a look or a delete is asked, before it answers and outside this box's lock: what a test
   * does meanwhile, a pass of the lifecycle among it.
   */
  volatile Runnable onAsked = () -> {};

  volatile Readiness readiness = new Ready("v1");
  volatile Exception failure;
  volatile Exception unseen;

  /** Why who is at the places cannot be read, while it cannot. */
  volatile String unattended;

  /** Runs once a pass read the box, outside this box's lock: what happens before it decides. */
  volatile Runnable onSeen = () -> {};

  volatile Runnable onHasProject = () -> {};

  private final BiConsumer<Place, String> made;
  private final Function<String, Optional<Actor>> people;

  /**
   * {@code made} is told each place it makes and for which thread, so a bench can hold it where
   * chats look; {@code people} is whom each person acts as ({@link #machines}).
   */
  FakeComputers(BiConsumer<Place, String> made, Function<String, Optional<Actor>> people) {
    this.made = made;
    this.people = people;
  }

  FakeComputers() {
    this((place, thread) -> {}, id -> Optional.empty());
  }

  /** The box's side of threads' computers: these, each person acting as {@code people} says. */
  ThreadMachines machines() {
    return new ThreadMachines(this, people, ComputerRules.RUNNING_CAP, () -> false);
  }

  @Override
  public boolean hasProject(String project) {
    onHasProject.run();
    return projects.contains(project);
  }

  @Override
  public Readiness readiness(String project) {
    return readiness;
  }

  @Override
  public synchronized String bringUp(Place place, String threadId, String title, boolean shared)
      throws Exception {
    broughtUp.add(new BroughtUp(place, threadId, shared, Actor.current().handle()));
    if (failure != null) {
      throw failure;
    }
    if (running.containsKey(place)) {
      running.put(place, true);
      return null;
    }
    if (shared) {
      throw new Gone(place);
    }
    running.put(place, true);
    threads.put(place, threadId);
    made.accept(place, threadId);
    return readiness instanceof Ready(var version) ? version : null;
  }

  @Override
  public Seen seen() throws Exception {
    Seen seen;
    synchronized (this) {
      if (unseen != null) {
        throw unseen;
      }
      seen = new Seen(running, attended, kept, threads, Optional.ofNullable(unattended));
    }
    onSeen.run();
    return seen;
  }

  @Override
  public Ends ends() {
    return this;
  }

  @Override
  public synchronized void stop(Place place, Whose whose) throws Exception {
    if (failure != null) {
      throw failure;
    }
    stopped.add(place);
    running.put(place, false);
  }

  @Override
  public Holdings holdings(Place place, Whose whose) throws Exception {
    onAsked.run();
    synchronized (this) {
      if (lookFailure != null) {
        throw lookFailure;
      }
      requireStopped(place, whose);
      looked.add(place);
      return holdings.getOrDefault(place, new Holdings(List.of(), Optional.empty()));
    }
  }

  @Override
  public void delete(Place place, Whose whose, Predicate<Holdings> confirmed) throws Exception {
    onAsked.run();
    synchronized (this) {
      if (failure != null) {
        throw failure;
      }
      requireStopped(place, whose);
      if (!confirmed.test(
          holdings.getOrDefault(place, new Holdings(List.of(), Optional.empty())))) {
        throw new Unconfirmed(place);
      }
      deleted.add(place);
      running.remove(place);
      threads.remove(place);
    }
  }

  /**
   * Refuses {@code place} unless it is held, still {@code whose} (a thread's own by the thread it
   * is made for), and stopped.
   */
  private void requireStopped(Place place, Whose whose) throws Gone, Running {
    var held = running.get(place);
    if (held == null || whose.threadId() != null && !whose.threadId().equals(threads.get(place))) {
      throw new Gone(place);
    }
    if (held) {
      throw new Running(place);
    }
  }

  @Override
  public synchronized boolean rest(Place place, String threadId) throws Exception {
    if (attended.contains(place)) {
      return false;
    }
    stop(place, Whose.thread(threadId));
    return true;
  }

  @Override
  public synchronized Optional<Kept> retire(Place place, String threadId) {
    retired.add(place);
    var why = holdsWork.get(place);
    if (why != null) {
      kept.add(place);
      running.put(place, false);
      return Optional.of(new Kept(why, "main holds commits origin lacks"));
    }
    running.remove(place);
    kept.remove(place);
    return Optional.empty();
  }
}
