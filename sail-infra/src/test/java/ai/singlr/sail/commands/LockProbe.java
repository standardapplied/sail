/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.engine.Child;
import ai.singlr.sail.pty.InPlace;
import java.io.IOException;
import java.io.OutputStream;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;

/**
 * Another process's attempt at a lock file, taken as a host takes its own ({@link InPlace#claim}):
 * {@code HELD} when some process holds its lock, {@code ACQUIRED} when this one could take it.
 */
final class LockProbe {

  private LockProbe() {}

  /**
   * {@code <lock>}: says whether it could take the lock. {@code hold <lock>}: takes it, says {@code
   * HOLDING}, and keeps it until its standard input ends.
   */
  public static void main(String[] args) throws IOException {
    var hold = args[0].equals("hold");
    var claim = InPlace.claim(Path.of(args[hold ? 1 : 0]));
    if (!hold) {
      System.out.println(claim.isEmpty() ? "HELD" : "ACQUIRED");
      return;
    }
    System.out.println(claim.isEmpty() ? "REFUSED" : "HOLDING");
    System.in.transferTo(OutputStream.nullOutputStream());
  }

  /** What another JVM finds of {@code lock}. */
  static String from(Path lock) throws Exception {
    var probe = Child.run(probe(lock.toString()), "", LocalPtyHostTest.STEP);
    assertEquals(0, probe.exit());
    return probe.stdout().strip();
  }

  /** Another JVM holding {@code lock} until the returned holder is closed. */
  static AutoCloseable holding(Path lock) throws Exception {
    var holder = probe("hold", lock.toString()).start();
    var said = new LinkedBlockingQueue<String>();
    var reader = Child.drain(holder, said);
    AutoCloseable release =
        () -> {
          holder.getOutputStream().close();
          if (!holder.waitFor(LocalPtyHostTest.STEP.toMillis(), TimeUnit.MILLISECONDS)) {
            holder.destroyForcibly();
          }
          holder.waitFor();
          reader.join();
        };
    try {
      assertEquals(
          "HOLDING",
          said.poll(LocalPtyHostTest.STEP.toMillis(), TimeUnit.MILLISECONDS),
          "the holder took the lock");
    } catch (AssertionError | InterruptedException notHolding) {
      release.close();
      throw notHolding;
    }
    return release;
  }

  /** This class run in another JVM with {@code args}, its output and errors as one. */
  private static ProcessBuilder probe(String... args) {
    var command =
        new ArrayList<>(
            List.of(
                Path.of(System.getProperty("java.home"), "bin", "java").toString(),
                "--enable-native-access=ALL-UNNAMED",
                "-cp",
                System.getProperty("java.class.path"),
                LockProbe.class.getName()));
    command.addAll(List.of(args));
    return new ProcessBuilder(command).redirectErrorStream(true);
  }
}
