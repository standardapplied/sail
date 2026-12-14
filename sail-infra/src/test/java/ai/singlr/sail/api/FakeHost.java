/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.io.IOException;
import java.util.List;
import java.util.Map;

/**
 * The terminal host as tests of who is at a place ({@link Presence}) need it: it says who is at its
 * sessions as the test sets it, throws while it cannot be asked, and runs what the test gives it at
 * each asking, so a test can change the answer between one asking and the next. It ends and locks
 * nothing.
 */
final class FakeHost implements SessionYield {

  /** Who is at the host's sessions, by place. */
  volatile Map<ComputerMaker.Place, Attendance> attendance = Map.of();

  /** What asking the host throws, while it does. */
  volatile IOException unread;

  /** What happens at each asking, before it is answered or refused. */
  volatile Runnable onAsked = () -> {};

  /**
   * {@code live} sessions at {@code place}, {@code attached} clients at them, and none elsewhere.
   */
  void at(ComputerMaker.Place place, int live, int attached) {
    attendance = Map.of(place, new Attendance(live, attached));
  }

  @Override
  public Hold lock(String project) {
    return NO_HOLD;
  }

  @Override
  public void end(List<String> sessions, Ending ending) {}

  @Override
  public Map<ComputerMaker.Place, Attendance> attendance() throws IOException {
    var refused = unread;
    var answer = attendance;
    onAsked.run();
    if (refused != null) {
      throw refused;
    }
    return answer;
  }
}
