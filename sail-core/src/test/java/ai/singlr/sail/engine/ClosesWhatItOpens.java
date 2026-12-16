/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import com.sun.management.HotSpotDiagnosticMXBean;
import java.io.IOException;
import java.lang.management.ManagementFactory;
import java.nio.file.FileSystemException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Predicate;
import org.junit.jupiter.api.extension.AfterAllCallback;
import org.junit.jupiter.api.extension.BeforeAllCallback;
import org.junit.jupiter.api.extension.ExtensionContext;

/**
 * Fails a test class that leaves open a descriptor it opened: an HTTP client's selector, a server's
 * socket, a store's database files. What a class leaves open is closed when it is collected, at a
 * moment no one chooses and inside whichever class runs then, or not before the fork ends.
 * Registered for every class of every module through JUnit's extension auto-detection, as {@link
 * OwnSailGuard} is (this module's test resources name it, and its test-jar carries them to the
 * others), it checks once the class's own {@code @AfterAll} has run. Linux only, where {@code
 * /proc/self/fd} names what each descriptor is open on; elsewhere it does nothing.
 */
public final class ClosesWhatItOpens implements BeforeAllCallback, AfterAllCallback {

  private static final Path PROC_FD = Path.of("/proc/self/fd");

  private static final ExtensionContext.Namespace NAMESPACE =
      ExtensionContext.Namespace.create(ClosesWhatItOpens.class);

  /**
   * The class path's jars, which the JVM's class loader opens as the first class needing each loads
   * and keeps open for the fork's life.
   */
  private static final Predicate<String> CLASS_PATH_JAR = target -> target.endsWith(".jar");

  /**
   * The kernel's random sources, which the JDK's {@code SecureRandom} opens on its first use (a
   * temporary file's name, a token) and keeps open for the fork's life.
   */
  private static final Predicate<String> RANDOM_SOURCE =
      target -> target.equals("/dev/random") || target.equals("/dev/urandom");

  /**
   * The cgroup's files, which the JVM reads from its own threads while it runs in a container: a
   * compiler thread asks the cgroup's {@code memory.current} how much memory is free each time it
   * adds a compiler thread ({@code -Xlog:os+container=trace} and {@code -Xlog:jit+thread=debug}
   * show both), opening and closing it inside whichever class is running then.
   */
  private static final Predicate<String> CGROUP_READ =
      target -> target.startsWith("/sys/fs/cgroup/");

  /**
   * The kernel's CPU topology files under {@code /sys/devices/system/cpu/}, which HotSpot and
   * glibc's {@code sysconf(_SC_NPROCESSORS_CONF)} / {@code sysconf(_SC_NPROCESSORS_ONLN)} open
   * transiently from the JVM's own threads (such as compiler thread scaling and processor-count
   * queries reading {@code possible}, {@code online}, or {@code offline}), opening and closing them
   * inside whichever class is running then.
   */
  private static final Predicate<String> CPU_TOPOLOGY_READ =
      target -> target.startsWith("/sys/devices/system/cpu/");

  /** What the fork itself opens, for its life or for a read of its own, whichever class runs. */
  private static final List<Predicate<String>> THE_FORKS =
      List.of(CLASS_PATH_JAR, RANDOM_SOURCE, CGROUP_READ, CPU_TOPOLOGY_READ);

  /**
   * The JDK's classes whose first use opens descriptors for the fork's life that no target tells
   * apart from a class's own, used before every class's baseline: NIO's dispatcher keeps a socket
   * to put in place of one closed while a thread blocks on it, and the pollers of virtual threads'
   * blocking I/O hold an epoll each.
   */
  private static final List<String> THE_JDKS =
      List.of("sun.nio.ch.UnixDispatcher", "sun.nio.ch.Poller");

  private record Before(Map<String, Object> open) {}

  /**
   * Who started a process whose pipes with the fork are open on each target, by {@link #started}.
   */
  private static final Map<String, String> STARTED = new ConcurrentHashMap<>();

  /** The class whose tests run in the fork now. */
  private static volatile String running = "no class";

  /**
   * Starts {@code builder}'s process, saying {@code what} it runs, each pipe it opened with the
   * fork recorded by what it is open on, so a pipe left open names its process: its pid, {@code
   * what}, the thread that started it and the class running then. Starts are recorded one at a
   * time; a pipe another thread opens meanwhile may be named for it, so a name is a lead.
   */
  public static synchronized Process started(ProcessBuilder builder, String what)
      throws IOException {
    var before = pipes();
    var process = builder.start();
    var by =
        process.pid()
            + " "
            + what
            + " (thread "
            + Thread.currentThread().getName()
            + " in "
            + running
            + ")";
    pipes().stream().filter(pipe -> !before.contains(pipe)).forEach(pipe -> STARTED.put(pipe, by));
    return process;
  }

  private static Set<String> pipes() throws IOException {
    var pipes = new HashSet<String>();
    if (!Files.isDirectory(PROC_FD)) {
      return pipes;
    }
    try (var fds = Files.list(PROC_FD)) {
      for (var fd : fds.toList()) {
        try {
          var target = Files.readSymbolicLink(fd).toString();
          if (target.startsWith("pipe:")) {
            pipes.add(target);
          }
        } catch (FileSystemException closedMeanwhile) {
          var unused = closedMeanwhile;
        }
      }
    }
    return pipes;
  }

  @Override
  public void beforeAll(ExtensionContext context) throws IOException, ClassNotFoundException {
    running = context.getRequiredTestClass().getName();
    if (Files.isDirectory(PROC_FD)) {
      context.getStore(NAMESPACE).put(Before.class, new Before(baseline()));
    }
  }

  /**
   * What is open before a stretch of work that {@link #assertClosed} then checks, once the JDK has
   * opened {@link #THE_JDKS what it keeps for the fork's life} where that is checked.
   */
  public static Map<String, Object> baseline() throws IOException, ClassNotFoundException {
    if (Files.isDirectory(PROC_FD)) {
      for (var name : THE_JDKS) {
        Class.forName(name);
      }
    }
    return OpenDescriptors.list();
  }

  @Override
  public void afterAll(ExtensionContext context) throws IOException {
    var before = Optional.ofNullable(context.getStore(NAMESPACE).get(Before.class, Before.class));
    if (before.isPresent()) {
      assertClosed(context.getRequiredTestClass().getName(), before.get().open());
    }
  }

  /**
   * Fails, naming each with its number and what it is open on, if a descriptor not open on the same
   * thing {@code before} is open now and is not {@link #THE_FORKS the fork's own}; does nothing
   * where no {@code /proc/self/fd} names targets.
   */
  public static void assertClosed(String owner, Map<String, Object> before) throws IOException {
    if (!Files.isDirectory(PROC_FD)) {
      return;
    }
    var left = new ArrayList<String>();
    var targets = new ArrayList<String>();
    for (var number : OpenDescriptors.opened(before, OpenDescriptors.list()).keySet()) {
      try {
        var target = Files.readSymbolicLink(PROC_FD.resolve(number)).toString();
        if (THE_FORKS.stream().noneMatch(kind -> kind.test(target))) {
          left.add(
              number
                  + " "
                  + target
                  + Optional.ofNullable(STARTED.get(target))
                      .map(by -> " started by " + by)
                      .orElse(""));
          targets.add(target);
        }
      } catch (FileSystemException closedMeanwhile) {
        var unused = closedMeanwhile;
      }
    }
    if (!left.isEmpty()) {
      throw new AssertionError(
          owner + " left these open: " + String.join(", ", left) + "; " + holders(targets));
    }
  }

  /**
   * Who may hold {@code targets} open with the fork: each process it started that still runs, by
   * its pid and command line and which of them it holds too (a pipe's other end), and every thread
   * of the fork with its stack, virtual ones among them, so a leftover names the class that started
   * it and the thread that holds it.
   */
  private static String holders(List<String> targets) {
    var processes =
        ProcessHandle.current()
            .descendants()
            .map(
                child ->
                    child.pid()
                        + " "
                        + child.info().commandLine().map(String::strip).orElse("(no command line)")
                        + " holding "
                        + targets.stream().filter(target -> holds(child.pid(), target)).toList())
            .toList();
    return "processes still running: "
        + (processes.isEmpty() ? "none" : String.join("; ", processes))
        + "; threads: "
        + threads();
  }

  /**
   * Every thread of the fork with its stack, as the JDK dumps them in JSON: virtual threads too,
   * which {@link Thread#getAllStackTraces} leaves out, though every worker of the host's is one.
   */
  private static String threads() {
    try {
      var dump = Files.createTempDirectory("closes-what-it-opens").resolve("threads.json");
      try {
        ManagementFactory.getPlatformMXBean(HotSpotDiagnosticMXBean.class)
            .dumpThreads(dump.toString(), HotSpotDiagnosticMXBean.ThreadDumpFormat.JSON);
        return Files.readString(dump);
      } finally {
        Files.deleteIfExists(dump);
        Files.deleteIfExists(dump.getParent());
      }
    } catch (IOException unwritten) {
      return "(no thread dump: " + unwritten.getMessage() + ")";
    }
  }

  private static boolean holds(long pid, String target) {
    try (var fds = Files.list(Path.of("/proc", Long.toString(pid), "fd"))) {
      return fds.anyMatch(
          fd -> {
            try {
              return Files.readSymbolicLink(fd).toString().equals(target);
            } catch (IOException gone) {
              return false;
            }
          });
    } catch (IOException gone) {
      return false;
    }
  }
}
