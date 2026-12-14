/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.io.IOException;
import java.util.Map;

/**
 * The control plane's door onto host-owned terminal sessions: ending live sessions in a workspace
 * that is being stopped or deleted, and reading current session attendance.
 */
public interface SessionYield {

  /**
   * How a session is ended: {@code line}, what its terminal shows last at the moment, and {@code
   * record}, what its listing says happened, once and in the past tense, while the ended session is
   * kept.
   */
  record Ending(String line, String record) {}

  SessionYield NONE = new SessionYield() {};

  /**
   * Ends every live session in workspace {@code workspace} of {@code project}, and every connection
   * reading its files, as {@code ending} says. A seam with no host ends nothing.
   */
  default void endIn(String project, String workspace, Ending ending) throws IOException {}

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
