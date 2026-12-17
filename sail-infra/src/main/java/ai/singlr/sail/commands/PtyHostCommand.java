/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.SailVersion;
import ai.singlr.sail.config.ListenConfig;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.pty.PtyAdmission;
import ai.singlr.sail.pty.PtyChildShim;
import ai.singlr.sail.pty.PtyEvents;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.pty.PtySessionHost;
import java.io.IOException;
import java.nio.file.Path;
import java.util.List;
import java.util.concurrent.Callable;
import java.util.concurrent.CountDownLatch;
import java.util.function.LongConsumer;
import picocli.CommandLine.Command;
import picocli.CommandLine.Option;

/**
 * The per-container session host process: binds the pty socket, sweeps on a timer, and runs until
 * terminated. Installed as a systemd user service; everything interesting lives in {@link
 * PtySessionHost} — this command is only its process shell.
 *
 * <p>On {@code SIGTERM} it asks systemd what is happening to it. A restart (an upgrade) hands every
 * session to the descriptor store for the next host to adopt; a stop for good — or a run outside
 * systemd, where there is no store — ends every session loudly instead.
 *
 * <p>With {@code --local} it is the host of a person's own machine instead ({@link LocalPtyHost}),
 * which has no store and no descriptor store: {@code SIGTERM} ends every session, {@code sail
 * session handover} has it become another binary with its sessions, and with nothing to serve for
 * {@link LocalPtyHost#IDLE} it exits 0 by itself.
 */
@Command(name = "_pty-host", description = "Internal pty session host.", hidden = true)
public final class PtyHostCommand implements Callable<Integer> {

  static final long JOURNAL_CAPACITY = 4L * 1024 * 1024;
  static final long SWEEP_INTERVAL_MILLIS = 30_000;
  static final long TICK_INTERVAL_MILLIS = 1_000;
  static final String STOPPED_REASON = "pty host stopped";

  @Option(
      names = "--local",
      description = "Serve this machine's own person, in folders, with no server.")
  private boolean local;

  @Override
  public Integer call() throws Exception {
    return untilTerminated(
        local ? serveThisMachine(LocalPtyAccess.here(), thisBinary()) : serveTheBox());
  }

  /** Runs until this process is terminated, then {@code stop}s and returns. */
  static int untilTerminated(Runnable stop) throws InterruptedException {
    var done = new CountDownLatch(1);
    Runtime.getRuntime()
        .addShutdownHook(
            new Thread(
                () -> {
                  try {
                    stop.run();
                  } finally {
                    done.countDown();
                  }
                }));
    done.await();
    return 0;
  }

  /** The box's host, and what its {@code SIGTERM} does: a handoff on a restart, else a stop. */
  private static Runnable serveTheBox() throws Exception {
    var access = PtyHostAccess.here();
    var network =
        ListenConfig.load()
            .terminalAddress()
            .map(address -> PtySessionHost.Network.on(address, access))
            .orElse(PtySessionHost.Network.NONE);
    var handoff = PtySessionHost.Handoff.fromEnvironment(PtyHostCommand::shimCommand);
    var host =
        startHost(
            SailPaths.ptySocketPath(),
            SailPaths.sessionsDir(),
            access,
            access,
            access,
            handoff,
            network);
    return () -> {
      try {
        if (handoff.store().enabled() && !SystemdStop.stoppingForGood(new ShellExecutor(false))) {
          var handed = host.handoff();
          System.err.println("pty-host: handed off " + handed.size() + " session(s) to the store");
        } else {
          host.stop(STOPPED_REASON);
        }
      } finally {
        access.close();
      }
    };
  }

  /** How {@code sail _pty-host --local} runs: as this binary, which a successor is run as too. */
  static LocalPtyHost.Run thisBinary() {
    return new LocalPtyHost.Run(
        PtyHostCommand::shimCommand,
        SailPaths.binaryPath(),
        binary -> List.of(binary.toString(), "_pty-host", "--local"),
        LocalPtyHost.IDLE,
        LocalPtyHost.Run.handedHere());
  }

  /**
   * The host of {@code access}'s person on this machine, which its {@code SIGTERM} stops, and which
   * stops this process itself, with exit 0, once it has had nothing to serve for {@code run}'s idle
   * time.
   */
  static Runnable serveThisMachine(LocalPtyAccess access, LocalPtyHost.Run run) throws IOException {
    var host = LocalPtyHost.start(access, run);
    System.err.println("pty-host: serving " + access.account().name() + " at " + host.socket());
    every(
        TICK_INTERVAL_MILLIS,
        now -> {
          if (host.idleAt(now)) {
            System.err.println(
                "pty-host: stopping, with no session and no client for "
                    + run.idle().toSeconds()
                    + " s");
            System.exit(0);
          }
        });
    return host::close;
  }

  /**
   * How a session's child is wrapped: the installed binary's {@code _pty-child} in the native
   * image, or the same shim run from this class path when the host is a plain JVM (development, the
   * integration lanes) — the running executable is {@code java} there, not {@code sail}.
   */
  static List<String> shimCommand(Path exitFile) {
    if (System.getProperty("org.graalvm.nativeimage.imagecode") != null) {
      return List.of(
          SailPaths.binaryPath().toString(), "_pty-child", "--exit", exitFile.toString(), "--");
    }
    return PtyChildShim.onClassPath(exitFile);
  }

  /** Starts a host with no store — the seam the CLI verb tests use. */
  static PtySessionHost startHost(
      java.nio.file.Path socket,
      java.nio.file.Path sessions,
      PtyIdentity.Resolver identity,
      PtyAdmission admission,
      PtyEvents events)
      throws java.io.IOException {
    return startHost(
        socket,
        sessions,
        identity,
        admission,
        events,
        PtySessionHost.Handoff.NONE,
        PtySessionHost.Network.NONE);
  }

  /**
   * Starts the host and its timers: the sweep, and the TCP door's tick, which binds its address
   * once it can and closes connections that present no ticket — the process shell around it is
   * {@link #call()}.
   */
  static PtySessionHost startHost(
      java.nio.file.Path socket,
      java.nio.file.Path sessions,
      PtyIdentity.Resolver identity,
      PtyAdmission admission,
      PtyEvents events,
      PtySessionHost.Handoff handoff,
      PtySessionHost.Network network)
      throws java.io.IOException {
    var host =
        new PtySessionHost(
            socket,
            sessions,
            JOURNAL_CAPACITY,
            identity,
            admission,
            events,
            SailVersion.version(),
            handoff,
            network);
    host.start();
    every(SWEEP_INTERVAL_MILLIS, host::sweep);
    every(TICK_INTERVAL_MILLIS, host::tick);
    return host;
  }

  /** Calls {@code tick} with the time every {@code millis}, for as long as the process lives. */
  private static void every(long millis, LongConsumer tick) {
    Thread.ofVirtual()
        .start(
            () -> {
              try {
                while (true) {
                  Thread.sleep(millis);
                  tick.accept(System.nanoTime());
                }
              } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
              }
            });
  }
}
