/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.Child;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * The lock and the {@code exec} a host becomes another binary with, on real descriptors and a real
 * process: every wait is for a line the process says or for its end, bounded by {@link #STEP}.
 */
class InPlaceTest {

  private static final Duration STEP = Duration.ofSeconds(30);

  @TempDir Path dir;

  @Test
  void aLockIsHeldByOneDescriptorAtATimeAndFreeOnceThatOneIsClosed() throws IOException {
    var lock = dir.resolve("pty.lock");

    var first = InPlace.claim(lock).orElseThrow();

    assertEquals("rw-------", PosixFilePermissions.toString(Files.getPosixFilePermissions(lock)));
    assertTrue(InPlace.holds(first), "its holder still holds it");
    assertTrue(InPlace.claim(lock).isEmpty(), "a second claim in the same process is refused");
    Pty.closeFd(first);
    Pty.closeFd(InPlace.claim(lock).orElseThrow());
    assertFalse(InPlace.holds(Integer.MAX_VALUE), "what is no descriptor holds nothing");
  }

  @Test
  void aLockThatCannotBeOpenedIsRefusedNamingItAndWhy() {
    var nowhere = dir.resolve("absent").resolve("pty.lock");

    var refused = assertThrows(IOException.class, () -> InPlace.claim(nowhere));

    assertEquals("Could not open the lock " + nowhere + " (errno 2).", refused.getMessage());
  }

  @Test
  void aProgramTheSystemWillNotRunLeavesThisProcessAndSaysWhy() {
    var absent = dir.resolve("absent").toString();

    var refused = InPlace.become(List.of(absent), Map.of(), Set.of());

    assertEquals("The system would not run " + absent + " (errno 2).", refused.getMessage());
  }

  /**
   * The process stays, its program changes: the same process id, the environment it was given, the
   * one descriptor it was told to keep still open and still holding its lock, the other closed and
   * its lock free.
   */
  @Test
  void aProcessBecomesAnotherProgramKeepingItsIdTheDescriptorsNamedAndTheirLock() throws Exception {
    var kept = dir.resolve("kept.lock");
    var dropped = dir.resolve("dropped.lock");
    var probe =
        new ProcessBuilder(
                Path.of(System.getProperty("java.home"), "bin", "java").toString(),
                "--enable-native-access=ALL-UNNAMED",
                "-cp",
                System.getProperty("java.class.path"),
                InPlaceProbe.class.getName(),
                kept.toString(),
                dropped.toString())
            .redirectErrorStream(true)
            .start();
    var said = new LinkedBlockingQueue<String>();
    var reader = Child.drain(probe, said);
    try {
      assertEquals("kept", said.poll(STEP.toMillis(), TimeUnit.MILLISECONDS));
      assertEquals("dropped", said.poll(STEP.toMillis(), TimeUnit.MILLISECONDS));
      assertEquals("the-shell " + probe.pid(), said.poll(STEP.toMillis(), TimeUnit.MILLISECONDS));
      assertTrue(InPlace.claim(kept).isEmpty(), "the lock rode across on its descriptor");
      Pty.closeFd(InPlace.claim(dropped).orElseThrow());

      probe.getOutputStream().close();

      assertTrue(probe.waitFor(STEP.toMillis(), TimeUnit.MILLISECONDS), "the shell ended");
      assertEquals(0, probe.exitValue());
      Pty.closeFd(InPlace.claim(kept).orElseThrow());
    } finally {
      Child.end(probe);
      reader.join();
    }
  }
}
