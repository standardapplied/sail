/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.util.concurrent.CompletableFuture;
import java.util.function.Function;
import java.util.function.LongSupplier;

/**
 * How a drop starts, and the decision it asks as it starts, resumes and lands: its begin checked
 * whole and staged as a write of its files connection, the person's decision asked beside the
 * stage's one run, so its first byte waits for one exec and the slower of the two, not both.
 */
final class DropStart {

  private DropStart() {}

  /**
   * A drop's first byte split, in nanoseconds on the drops' clock: its stage's run until it said
   * ready, and the person's decision asked beside it.
   */
  record Split(long staging, long asking) {}

  /** The person's decision as a begin asked it: why it refused, null when it did not; how long. */
  private record Asked(Drop.Refused refused, long nanos) {}

  /**
   * Checks {@code begin} whole and stages it, a write of {@code connection}'s: refused when a name,
   * a count or a size is one a drop does not make, when the folder is not one in the home, when the
   * person may no longer change the workspace, or when the disk has no room for its bytes. It is
   * answered once the stage's run said ready and the decision was asked, each timed on {@code
   * clock}; the run asks the workspace for a stuck save (once for its lock) after it said ready,
   * which {@link Drop#checked} reads. {@code session} says whether a session's drops folder is the
   * person's own, asked only for a drop into one.
   */
  static Drop begin(
      PtyMessage.DropBegin begin,
      FilesConnection connection,
      Function<String, DropGate> session,
      LongSupplier clock)
      throws Drop.Refused {
    var files = connection.files();
    var folder = DropStage.folder(begin, files, session);
    var declared = DropDeclared.of(begin);
    var started = clock.getAsLong();
    var asking =
        CompletableFuture.supplyAsync(
            () -> asked(connection, clock),
            ask -> Thread.ofVirtual().name("pty-drop-ask").start(ask));
    DropStage stage;
    long staging;
    FilesConnection.StuckAsk stuck;
    Asked asked;
    try {
      stuck = connection.stuckUnasked();
      stage =
          DropStage.open(
              files,
              connection.container(),
              folder,
              begin.bytes(),
              !begin.session().isBlank(),
              stuck);
      staging = clock.getAsLong() - started;
    } finally {
      asked = asking.join();
    }
    if (asked.refused() != null) {
      stage.remove();
      throw asked.refused();
    }
    return new Drop(begin, declared, stage, new Split(staging, asked.nanos()), stuck != null);
  }

  /**
   * The person's decision, asked while the drop is staged, and how long it took on {@code clock}.
   */
  private static Asked asked(FilesConnection connection, LongSupplier clock) {
    var started = clock.getAsLong();
    Drop.Refused refused = null;
    try {
      permitted(connection);
    } catch (Drop.Refused refusal) {
      refused = refusal;
    }
    return new Asked(refused, clock.getAsLong() - started);
  }

  /**
   * Refused unless {@code connection}'s person may still change its workspace's files, the
   * workspace's decision asked now: as a drop begins, resumes, and lands.
   */
  static void permitted(FilesConnection connection) throws Drop.Refused {
    PtyMessage.Err refusal;
    try {
      refusal = connection.writes().gate().refusal();
    } catch (IOException | RuntimeException unasked) {
      throw new Drop.Refused(
          FilesRefusal.FAILED,
          "Sail could not ask whether you may still change the workspace's files; try again.");
    }
    if (refusal != null) {
      throw new Drop.Refused(FilesRefusal.NOT_PERMITTED, refusal.reason());
    }
  }
}
