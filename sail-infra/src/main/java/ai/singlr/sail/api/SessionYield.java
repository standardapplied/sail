/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.io.IOException;
import java.util.List;
import java.util.Map;

/**
 * The reservation's door onto host-owned terminal sessions. A resumed agent conversation lives in
 * the pty session host under a name derived from its run, so when a dispatch reserves the repos
 * that conversation works in, the reservation names the displaced sessions and this seam ends them
 * — the decision stays with {@link RunReservation}, the pty host only executes the kill it is told.
 *
 * <p>The seam also owns the lock that makes the coupling sound: a claim and a resume session open
 * are each compound operations (read the run rows, then act on the host), and the two must not
 * interleave — a dispatch that scans for sessions before an attach creates one would find nothing
 * to yield, and the resumed agent would then work the repos the dispatch just took. {@link #lock}
 * serializes both sides per project, across processes, and every production lane wires the one
 * implementation that talks to the host. {@link #NONE} is for lanes with no host at all — tests —
 * where there is nothing to end and nothing to race.
 */
public interface SessionYield {

  /** A held per-project claim lock; releasing never throws. */
  interface Hold extends AutoCloseable {
    @Override
    void close();
  }

  Hold NO_HOLD = () -> {};

  /**
   * How a session is ended: {@code line}, what its terminal shows last at the moment, and {@code
   * record}, what its listing says happened, once and in the past tense, while the ended session is
   * kept.
   */
  record Ending(String line, String record) {}

  SessionYield NONE =
      new SessionYield() {
        @Override
        public Hold lock(String project) {
          return NO_HOLD;
        }

        @Override
        public void end(List<String> sessions, Ending ending) {}
      };

  /** The host session {@code sail agent attach} opens for a run's resumed conversation. */
  static String resumeSession(String runId) {
    return "resume-" + runId;
  }

  /**
   * Acquires the project's claim lock, blocking until it is free: held by a reservation from its
   * run-row insert through the yield of displaced sessions, and by an attach from its run-row read
   * through the session create.
   */
  Hold lock(String project) throws IOException;

  /**
   * Ends every live session among {@code sessions} as {@code ending} says; names with no live
   * session are skipped. Throws when the host refused or could not be reached while sessions may
   * still be live.
   */
  void end(List<String> sessions, Ending ending) throws IOException;

  /**
   * Ends every live session in workspace {@code workspace} of {@code project}, and every connection
   * reading its files, as {@code ending} says. A seam with no host ends nothing.
   */
  default void endIn(String project, String workspace, Ending ending) throws IOException {}

  /**
   * Whether the host runs a session named {@code session} now. A live member asks before it starts
   * over a recorded conversation: a terminal resumed on that conversation holds it, and two
   * processes on one conversation would corrupt it. A seam with no host runs no session; a host
   * that is there and could not be asked throws, and the member takes that as no answer.
   */
  default boolean live(String session) throws IOException {
    return false;
  }

  /**
   * The host's sessions in one place now: how many are {@code live}, and how many clients are
   * {@code attached} to those, all of them together. A session nobody is attached to stays live, so
   * the two differ whenever a terminal's window was closed on a shell that runs on.
   */
  record Attendance(int live, int attached) {
    /** No session, and nobody attached. */
    public static final Attendance NONE = new Attendance(0, 0);
  }

  /**
   * Who is at the host's sessions now, in one asking, by the place each runs in (a template's
   * workspace is {@code -tmpl}): a place with no live session is not among them. A seam with no
   * host has no session anywhere; a host that is there and could not be asked throws.
   */
  default Map<ComputerMaker.Place, Attendance> attendance() throws IOException {
    return Map.of();
  }
}
