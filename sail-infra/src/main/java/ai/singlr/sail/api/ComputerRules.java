/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.pty.PtyAdmission;
import java.time.Duration;
import java.util.List;
import java.util.Locale;

/**
 * The rules a thread's own computer keeps (V5, {@code V5-ENVIRONMENT-QUESTIONS.md} section 3), as
 * the owner ruled them on 13 Dec, each in one place here (the cap's default too, which {@code
 * host.yaml} may change: {@code ComputerConfig}):
 *
 * <ul>
 *   <li>6, when it is made: by the agent's first turn ({@link TurnRunner}) and the owner's start
 *       ({@link ComputerStarts#start}); a read or a ticket never makes one.
 *   <li>7, who waits: no request; the make runs off it ({@link ComputerStarts}).
 *   <li>8, a failure: {@link #FAILED_NOTE} to the thread, the reason to the owner alone.
 *   <li>9, a thread that shares its owner's workspace keeps it until it is gone ({@link
 *       TurnRunner}).
 *   <li>10, a done or dropped thread's computer: deleted {@link #DONE_KEPT} after, when no
 *       repository under its dev user's home holds work no remote has; otherwise kept, stopped, the
 *       thread told once ({@link #keptNote}), and looked at again each {@link #KEPT_RECHECK}
 *       ({@link ComputerLifecycle}). A look that fails keeps it so too.
 *   <li>11, its owner gone: stopped at once, nothing deleted ({@link ComputerLifecycle}).
 *   <li>12, idle: stopped after {@link #IDLE} ({@link ComputerLifecycle}); a kept one too.
 *   <li>13, at most {@link #RUNNING_CAP} starting or running a person, or {@code host.yaml}'s
 *       {@code computers.per_person} ({@code sail host config set computers-per-person}); the
 *       owner's refusal names, by title, their threads whose computers run and sends them to one of
 *       those threads to stop it; the thread is told without them.
 *   <li>14, reversed by V8 rule 16: its owner stops and deletes it from the thread ({@link
 *       ComputerEnds}), a delete only of a stopped one, confirmed when it holds work.
 *   <li>15, in the owner's Workspaces list as any workspace, labelled as theirs and named {@link
 *       #nameOf}, with its thread's title in their list alone.
 *   <li>25, its name: {@link #nameOf}, then {@link #namesOf} on a clash.
 * </ul>
 */
final class ComputerRules {

  /** Rule 12: how long a computer runs with nothing in it before it is stopped. */
  static final Duration IDLE = Duration.ofHours(2);

  /** Rule 10: how long after its task or thread is done or dropped a thread's computer is kept. */
  static final Duration DONE_KEPT = Duration.ofDays(7);

  /**
   * How long a non-{@code keep_alive}, non-enabled-desk stopped sandbox is kept before auto-retire.
   */
  static final Duration STOPPED_KEPT = Duration.ofDays(7);

  /** How long a stopped one-off {@code new_thread} routine sandbox is kept before auto-retire. */
  static final Duration ROUTINE_RUN_KEPT = Duration.ofDays(1);

  /** Rule 13: how many computers of their own a person has starting or running at most. */
  static final int RUNNING_CAP = 4;

  /**
   * How long a request waits for a thread's computer's lock, or its workspace's, before it is
   * answered busy: well inside a client's own wait for an answer.
   */
  static final Duration REQUEST_WAIT = Duration.ofSeconds(5);

  /** How often the lifecycle's pass runs. */
  static final Duration PASS = Duration.ofSeconds(60);

  /**
   * The longest name Incus gives an instance: a workspace's is its project's, a dash and its own.
   */
  static final int MAX_INSTANCE_NAME = 63;

  /** Rule 8: what Sail says in a thread whose computer could not start, to everyone. */
  static final String FAILED_NOTE =
      "This thread's computer could not start. Its owner can see why and try again.";

  /** Rule 10: how often a computer kept for what it holds is looked at again. */
  static final Duration KEPT_RECHECK = Duration.ofDays(1);

  /** How long a failure the lifecycle logged waits before it is logged again. */
  static final Duration LOG_AGAIN = Duration.ofHours(1);

  /**
   * Rule 10: what Sail says in a done thread whose computer is kept for {@code why}, to everyone,
   * once a keep: why in true, general terms, never a file, a repository or an address, and what to
   * do.
   */
  static String keptNote(ComputerMaker.Why why) {
    return switch (why) {
      case UNSAVED ->
          "This thread's computer is kept: it holds work that is not pushed or committed. Push or"
              + " discard it, or delete the computer from this thread.";
      case MISSING ->
          "This thread's computer is kept: a repository its Environment names is not in it, so Sail"
              + " cannot tell what it holds. Delete the computer from this thread once nothing in it"
              + " is needed.";
      case UNREAD ->
          "This thread's computer is kept: Sail could not look at what it holds, and looks again"
              + " in a day. Delete the computer from this thread once nothing in it is needed.";
    };
  }

  /**
   * {@code failed} in words a person reads: its own when it was written for one (a refusal, words
   * with their remedy, a busy box), else the runner's, the failure itself to the server's log.
   */
  static String reasonOf(Exception failed) {
    if (failed instanceof ApiException
        || failed instanceof IllegalArgumentException
        || failed instanceof Remedied
        || failed instanceof Workspaces.Busy) {
      return failed.getMessage();
    }
    ApiLog.unexpected("a thread's computer", failed);
    return PtyAdmission.Unavailable.UNFINISHED;
  }

  private static final List<Integer> NAME_CHARACTERS = List.of(8, 12, 16);

  private ComputerRules() {}

  /**
   * Rule 25: the workspace thread {@code threadId}'s computer is, {@code t-} and the last eight
   * hexadecimal characters of its id. Not the first: a thread's id is a UUID v7, whose first eight
   * are the top of a millisecond clock, the same for every thread made in the same 65 seconds.
   */
  static String nameOf(String threadId) {
    return named(threadId, NAME_CHARACTERS.getFirst());
  }

  /**
   * The names thread {@code threadId}'s computer may take in {@code project}, in the order it takes
   * them: {@link #nameOf}, then longer tails of its id should another thread's computer hold that
   * one; only those Incus names an instance with the project's name.
   */
  static List<String> namesOf(String project, String threadId) {
    return NAME_CHARACTERS.stream()
        .map(characters -> named(threadId, characters))
        .filter(name -> fits(project, name))
        .toList();
  }

  private static String named(String threadId, int characters) {
    var hex = threadId.replace("-", "").toLowerCase(Locale.ROOT);
    return "t-" + hex.substring(hex.length() - characters);
  }

  /** Whether workspace {@code workspace} of {@code project} is a name Incus gives an instance. */
  static boolean fits(String project, String workspace) {
    return project.length() + 1 + workspace.length() <= MAX_INSTANCE_NAME;
  }
}
