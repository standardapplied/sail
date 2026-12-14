/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.api.ComputerMaker.Place;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.Workspaces;
import java.io.IOException;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.TimeoutException;
import java.util.stream.Collectors;

/**
 * Whether someone is at an instance of this box now, as the terminal host and Incus tell it
 * together: while a client is attached to one of the host's sessions there, or while more runs
 * there than those sessions. Each session is one running Incus operation, attached or not, so a
 * session whose window was closed on a shell that runs on is nobody; anything else that runs is
 * someone: a shell the command line holds open, a files connection's watch and each of its reads
 * and writes, a drop, an agent's process. What a template left alone (V5 rule 18) and a thread's
 * computer idle or retired (rules 12 and 10) are decided by.
 */
final class Presence {

  /** What {@link #unlessAttended} runs, handed the guard to ask under its lock. */
  @FunctionalInterface
  interface Guarded {
    void run(Workspaces.Entry nobody) throws Exception;
  }

  /** Someone is at the place a guarded action asked of: it goes no further. */
  private static final class Attended extends Exception {
    Attended() {
      super("someone is at it", null, false, false);
    }
  }

  private final SessionYield sessions;
  private final BoxInstances instances;

  Presence(SessionYield sessions, BoxInstances instances) {
    this.sessions = Objects.requireNonNull(sessions, "sessions");
    this.instances = Objects.requireNonNull(instances, "instances");
  }

  /**
   * Whether someone is at {@code instance}, whose sessions the host places at {@code place}. Throws
   * when the host or Incus cannot say.
   */
  boolean at(Place place, String instance)
      throws IOException, InterruptedException, TimeoutException {
    return attended(Map.of(instance, place)).contains(place);
  }

  /**
   * Runs {@code action}, handing it a guard that refuses its instance while someone is at it, whose
   * sessions the host places at {@code place}: asked where the action calls it, under the action's
   * own lock. Whether the action went past the guard; what else it throws, the guard's own failure
   * to read included, is thrown.
   */
  boolean unlessAttended(Place place, Guarded action) throws Exception {
    try {
      action.run(
          found -> {
            if (at(place, found.name())) {
              throw new Attended();
            }
          });
      return true;
    } catch (Attended someone) {
      return false;
    }
  }

  /**
   * The places among {@code places}, each by its instance, someone is at now: the host asked once,
   * then Incus once, for all of them, so what starts between the two (a session, a shell) is
   * counted by Incus as someone, never missed. Throws when either cannot say.
   */
  Set<Place> attended(Map<String, Place> places)
      throws IOException, InterruptedException, TimeoutException {
    var host = sessions.attendance();
    var operations = instances.operations();
    return places.entrySet().stream()
        .filter(
            each -> {
              var there = host.getOrDefault(each.getValue(), SessionYield.Attendance.NONE);
              return there.attached() > 0
                  || operations.getOrDefault(each.getKey(), 0) > there.live();
            })
        .map(Map.Entry::getValue)
        .collect(Collectors.toUnmodifiableSet());
  }
}
