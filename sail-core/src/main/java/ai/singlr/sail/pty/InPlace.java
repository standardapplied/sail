/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.io.IOException;
import java.lang.foreign.Arena;
import java.lang.foreign.FunctionDescriptor;
import java.lang.foreign.Linker;
import java.lang.foreign.MemorySegment;
import java.lang.foreign.ValueLayout;
import java.lang.invoke.MethodHandle;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.OptionalInt;
import java.util.Set;

/**
 * What lets a host become another binary without ending: {@code execve} in place, which keeps the
 * process, its children and the descriptors it names and replaces everything else, and a lock held
 * on a descriptor of this layer's own, which rides across. The JDK's file lock would not: it is the
 * process's, on a descriptor the JDK closes at {@code exec}.
 */
public final class InPlace {

  /**
   * The variable a host that became this binary reads what it was handed in. Never passed on to a
   * session's command ({@link Pty#spawn}).
   */
  public static final String HANDED = "SAIL_PTY_HANDED";

  private static final int LOCK_EX = 2;
  private static final int LOCK_NB = 4;
  private static final int F_SETFD = 2;
  private static final int FD_CLOEXEC = 1;
  private static final int OWNER_READ_WRITE = 0600;
  private static final int FIRST_OWN = 3;

  private static final MethodHandle FLOCK =
      Native.downcall(
          "flock",
          FunctionDescriptor.of(ValueLayout.JAVA_INT, ValueLayout.JAVA_INT, ValueLayout.JAVA_INT),
          Native.CAPTURE_ERRNO);
  private static final MethodHandle FCNTL =
      Native.downcall(
          "fcntl",
          FunctionDescriptor.of(
              ValueLayout.JAVA_INT,
              ValueLayout.JAVA_INT,
              ValueLayout.JAVA_INT,
              ValueLayout.JAVA_INT),
          Linker.Option.firstVariadicArg(2));
  private static final MethodHandle EXECVE =
      Native.downcall(
          "execve",
          FunctionDescriptor.of(
              ValueLayout.JAVA_INT, ValueLayout.ADDRESS, ValueLayout.ADDRESS, ValueLayout.ADDRESS),
          Native.CAPTURE_ERRNO);

  private InPlace() {}

  /**
   * Takes the lock on {@code file}, made when absent, on a descriptor that stays open until it is
   * closed ({@link Pty#closeFd}) or the process ends: the descriptor, or empty when another holder
   * has the lock, in this process or any other.
   */
  public static OptionalInt claim(Path file) throws IOException {
    var fd =
        Native.open(
            file.toString(),
            Native.O_RDWR | Native.PLATFORM.oCreat(),
            OWNER_READ_WRITE,
            "the lock " + file);
    var errno = lock(fd);
    if (errno == 0) {
      return OptionalInt.of(fd);
    }
    Pty.closeFd(fd);
    if (errno == Native.PLATFORM.eWouldBlock()) {
      return OptionalInt.empty();
    }
    throw new IOException("Could not lock " + file + " (errno " + errno + ").");
  }

  /** Whether {@code fd}, a descriptor this process was handed, holds the lock it was taken on. */
  public static boolean holds(int fd) {
    return lock(fd) == 0;
  }

  /** {@code flock(fd, LOCK_EX | LOCK_NB)}: 0 once held, else the call's errno. */
  private static int lock(int fd) {
    try (var arena = Arena.ofConfined()) {
      var errno = arena.allocate(Native.ERRNO_STATE);
      return (int) FLOCK.invokeExact(errno, fd, LOCK_EX | LOCK_NB) == 0 ? 0 : Native.errno(errno);
    } catch (Throwable t) {
      throw new IllegalStateException("flock failed", t);
    }
  }

  /**
   * Replaces this process's image with {@code argv}, run in {@code env}: the process, its children
   * and its standard streams stay, and of every other descriptor exactly {@code kept} stay open.
   * Returns only when the system refused, with why; nothing was replaced then, though every
   * descriptor not kept is now marked to close at the next {@code exec}.
   */
  public static IOException become(List<String> argv, Map<String, String> env, Set<Integer> kept) {
    try (var arena = Arena.ofConfined()) {
      var program = arena.allocateFrom(argv.getFirst());
      var arguments = strings(arena, argv);
      var environment =
          strings(
              arena,
              env.entrySet().stream().map(e -> e.getKey() + "=" + e.getValue()).sorted().toList());
      var errno = arena.allocate(Native.ERRNO_STATE);
      keepOnly(kept);
      var unused = (int) EXECVE.invokeExact(errno, program, arguments, environment);
      return new IOException(
          "The system would not run " + argv.getFirst() + " (errno " + Native.errno(errno) + ").");
    } catch (Throwable t) {
      return new IOException("Running " + argv.getFirst() + " in place failed.", t);
    }
  }

  /** A null-terminated array of C strings. */
  private static MemorySegment strings(Arena arena, List<String> values) {
    var array = arena.allocate(ValueLayout.ADDRESS, values.size() + 1L);
    for (var i = 0; i < values.size(); i++) {
      array.setAtIndex(ValueLayout.ADDRESS, i, arena.allocateFrom(values.get(i)));
    }
    array.setAtIndex(ValueLayout.ADDRESS, values.size(), MemorySegment.NULL);
    return array;
  }

  /**
   * Marks every open descriptor past the standard streams to close at {@code exec}, but {@code
   * kept}, which are marked to stay. A descriptor closed since it was listed is passed over.
   */
  private static void keepOnly(Set<Integer> kept) throws Throwable {
    List<Integer> open;
    try (var listed = Files.list(Path.of("/dev/fd"))) {
      open = listed.map(fd -> Integer.parseInt(fd.getFileName().toString())).toList();
    }
    for (var fd : open) {
      if (fd >= FIRST_OWN) {
        var unused = (int) FCNTL.invokeExact((int) fd, F_SETFD, kept.contains(fd) ? 0 : FD_CLOEXEC);
      }
    }
  }
}
