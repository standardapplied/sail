/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.pty.Account;
import ai.singlr.sail.pty.InPlace;
import ai.singlr.sail.pty.Pty;
import ai.singlr.sail.pty.PtyEvents;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtySessionHost;
import ai.singlr.sail.pty.SdNotify;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.time.Duration;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.OptionalInt;
import java.util.OptionalLong;
import java.util.function.Function;

/**
 * The terminal host on a person's own machine ({@code sail _pty-host --local}): the server's {@link
 * PtySessionHost}, wired with {@link LocalPtyAccess} for its one person and their folders, events
 * that go nowhere, no descriptor store to outlive it, no TCP door, and the binary's own {@code
 * _pty-child} as every session's shim. It opens no database, runs no {@code incus} and binds no
 * port.
 *
 * <p>It serves {@code ~/.sail/local} in the home the account database names, a directory that is
 * the person's alone ({@link LocalPtyDirectory}).
 *
 * <p>The host holds a lock in its directory ({@link #LOCK}) for as long as it runs, which the
 * system lets go of when it dies: a second host for the same person finds it held and leaves the
 * first alone, and a host that finds it free replaces the socket a dead one left. The lock is taken
 * before the socket is touched and let go only after the socket and the sessions' files are gone,
 * so a successor never loses its socket to the host it replaced.
 *
 * <p>Asked on its second socket ({@link #ASKING}, {@link LocalPtyHandover.Door}), the host becomes
 * another {@code sail} binary in place: it hands its sessions off as the server's host does on a
 * restart ({@link PtySessionHost#handoff}) and runs the binary as itself ({@link InPlace#become}),
 * the same process with the lock and every live session's master still open, which the binary
 * adopts as a server's successor adopts what the descriptor store kept. A host with no live session
 * and no connection for {@link Run#idle} stops by itself.
 */
final class LocalPtyHost implements AutoCloseable {

  /**
   * The longest socket path the host binds on every system it runs on: macOS's {@code sun_path}
   * holds 104 bytes, of which the JDK keeps two.
   */
  static final int MAX_SOCKET_PATH_BYTES = 102;

  static final String LOCK = "pty.lock";

  /** The socket the host is asked on to become another binary; no longer a name than its own. */
  static final String ASKING = "new.sock";

  /** How long a host stays with no live session and no connection. */
  static final Duration IDLE = Duration.ofMinutes(5);

  static final String STOPPING = "This terminal host is stopping, so it is not handed over.";

  static final String IN_USE =
      "A client is attached to a terminal of this host, so it is not handed over: close that"
          + " client first.";

  /** What a ticket request hears: this host has no network door, and tickets are a server's. */
  static final PtyMessage.Err NO_DOOR =
      new PtyMessage.Err(
          "This terminal host is this machine's own and listens on no network: a ticket to a"
              + " terminal comes from a server's terminal host.");

  /**
   * How this host runs: the shim its sessions are spawned under, the binary it is, the command line
   * that runs a binary as this host, how long it stays with nothing to serve, and what it was
   * handed by the host it was before it became this binary in place, if it did.
   */
  record Run(
      Function<Path, List<String>> shim,
      Path binary,
      Function<Path, List<String>> command,
      Duration idle,
      Optional<LocalPtyHandover.Handed> handed) {

    /** What this process's environment hands it ({@link InPlace#HANDED}). */
    static Optional<LocalPtyHandover.Handed> handedHere() {
      return LocalPtyHandover.Handed.of(
          System.getenv(InPlace.HANDED), ProcessHandle.current().pid());
    }
  }

  private final LocalPtyAccess access;
  private final Run run;
  private final Path dir;
  private final int claim;
  private final PtySessionHost host;
  private final LocalPtyHandover.Door asking;
  private OptionalLong idleSince = OptionalLong.empty();

  private LocalPtyHost(LocalPtyAccess access, Run run, int claim) throws IOException {
    this.access = access;
    this.run = run;
    this.dir = dirOf(access.account());
    this.claim = claim;
    this.host =
        PtyHostCommand.startHost(
            socketOf(access.account()),
            dir.resolve("sessions"),
            access,
            access,
            PtyEvents.NONE,
            new PtySessionHost.Handoff(
                SdNotify.NONE,
                run.handed().map(LocalPtyHandover.Handed::masters).orElse(Map.of()),
                run.shim()),
            PtySessionHost.Network.closed(NO_DOOR));
    try {
      this.asking = LocalPtyHandover.Door.open(dir.resolve(ASKING), access, this::handOver);
    } catch (IOException | RuntimeException failed) {
      host.stop(PtyHostCommand.STOPPED_REASON);
      throw failed;
    }
  }

  /** Where the local host of {@code account} keeps its socket and sessions. */
  static Path dirOf(Account account) {
    return account.home().resolve(".sail").resolve("local");
  }

  /** The socket the local host of {@code account} listens on. */
  static Path socketOf(Account account) {
    return dirOf(account).resolve("pty.sock");
  }

  /**
   * Starts the host for {@code access}'s person, run as {@code run} says. Refused before anything
   * is made when the socket's path is too long for every system or the account's login shell cannot
   * be run; refused before anything is made in a directory that is not the person's alone; refused
   * when another host holds the directory. A host that became this binary in place ({@link
   * Run#handed}) keeps the lock it was handed and adopts the sessions it was handed.
   */
  static LocalPtyHost start(LocalPtyAccess access, Run run) throws IOException {
    var account = access.account();
    var dir = dirOf(account);
    var socket = socketOf(account);
    var bytes = socket.toString().getBytes(StandardCharsets.UTF_8).length;
    if (bytes > MAX_SOCKET_PATH_BYTES) {
      throw new IOException(
          "This machine's terminal host cannot listen at "
              + socket
              + ": the path is "
              + bytes
              + " bytes, and a unix socket's path may be at most "
              + MAX_SOCKET_PATH_BYTES
              + " bytes on every system the host runs on. Run it as an account whose home"
              + " directory is shorter.");
    }
    if (!Files.isRegularFile(account.shell()) || !Files.isExecutable(account.shell())) {
      throw new IOException(
          account.name()
              + "'s login shell, "
              + account.shell()
              + " as the account database names it, is not a program that can be run, so this"
              + " machine's terminal host has nothing to open a session with. Set one with 'chsh"
              + " -s <shell>'.");
    }
    LocalPtyDirectory.require(account, dir);
    var claim = claim(dir, run.handed());
    if (claim.isEmpty()) {
      throw new IOException(
          "A terminal host already serves "
              + account.name()
              + " on this machine, at "
              + socket
              + ": connect to it there, or stop it before starting another.");
    }
    try {
      return new LocalPtyHost(access, run, claim.getAsInt());
    } catch (IOException | RuntimeException failed) {
      Pty.closeFd(claim.getAsInt());
      throw failed;
    }
  }

  /**
   * The lock on {@code dir}, on a descriptor held open: the one this host was {@code handed} when
   * it still holds the lock, else one taken now; empty when another host holds it.
   */
  private static OptionalInt claim(Path dir, Optional<LocalPtyHandover.Handed> handed)
      throws IOException {
    if (handed.isEmpty()) {
      return InPlace.claim(dir.resolve(LOCK));
    }
    var lock = handed.get().lock();
    return InPlace.holds(lock) ? OptionalInt.of(lock) : OptionalInt.empty();
  }

  /**
   * Becomes {@code binary}, with every live session. Past the hand-off nothing here returns: the
   * binary runs as this process, or, when the system would not run it, this host's own binary does
   * and adopts the sessions back, and a host that can run neither ends, its sessions with it.
   * Serialized with {@link #close}: a host that has stopped becomes nothing, and a stop that
   * arrives while it is becoming the binary deletes no session's files under the binary about to
   * adopt them, and is lost with the image it was sent to. A client that attaches after it was
   * found that none is attached is cut with every other connection, and attaches again. The asking
   * socket is closed first, so no connection is taken that the binary would inherit.
   */
  private synchronized void handOver(Path binary, SocketChannel asked) throws IOException {
    if (!asking.listening()) {
      throw new IOException(STOPPING);
    }
    if (host.attached() > 0) {
      throw new IOException(IN_USE);
    }
    var masters = host.handoff();
    stopAsking();
    LocalPtyHandover.tell(asked, LocalPtyHandover.HANDING);
    var refused = become(binary, masters);
    System.err.println("pty-host: not handed over to " + binary + ": " + refused.getMessage());
    LocalPtyHandover.tell(
        asked,
        LocalPtyHandover.FAILED
            + refused.getMessage()
            + " The terminal host started itself again, with its sessions.");
    var stuck = become(run.binary(), masters);
    System.err.println("pty-host: could not start itself again: " + stuck.getMessage());
    Runtime.getRuntime().halt(1);
  }

  private void stopAsking() {
    try {
      asking.close();
    } catch (IOException left) {
      System.err.println("pty-host: asking socket not removed: " + left.getMessage());
    }
  }

  /** Runs {@code binary} as this host in place, handing it the lock and {@code masters}. */
  private IOException become(Path binary, Map<String, Integer> masters) {
    var env = new HashMap<>(System.getenv());
    env.put(
        InPlace.HANDED,
        new LocalPtyHandover.Handed(claim, masters).to(ProcessHandle.current().pid()));
    var kept = new HashSet<>(masters.values());
    kept.add(claim);
    return InPlace.become(run.command().apply(binary), env, kept);
  }

  /**
   * Whether, at {@code nowNanos}, the host has held no live session and served no connection for
   * {@link Run#idle}: the time to stop by itself. Driven by the process's timer, and by tests with
   * a time of their own.
   */
  synchronized boolean idleAt(long nowNanos) {
    if (!host.idle()) {
      idleSince = OptionalLong.empty();
      return false;
    }
    if (idleSince.isEmpty()) {
      idleSince = OptionalLong.of(nowNanos);
    }
    return nowNanos - idleSince.getAsLong() >= run.idle().toNanos();
  }

  PtySessionHost host() {
    return host;
  }

  Path socket() {
    return dir.resolve("pty.sock");
  }

  /**
   * Stops for good: every session ends, the sockets go, the sessions' transcripts and sidecars are
   * deleted, and then the lock is let go.
   */
  @Override
  public synchronized void close() {
    try {
      asking.close();
      host.stop(PtyHostCommand.STOPPED_REASON);
      var sessions = dir.resolve("sessions");
      if (Files.isDirectory(sessions, LinkOption.NOFOLLOW_LINKS)) {
        try (var files = Files.walk(sessions)) {
          for (var file : files.sorted(Comparator.reverseOrder()).toList()) {
            Files.deleteIfExists(file);
          }
        }
      }
    } catch (IOException e) {
      throw new UncheckedIOException("removing the local host's sessions failed", e);
    } finally {
      try {
        Pty.closeFd(claim);
      } catch (IOException e) {
        throw new UncheckedIOException("letting go of the local host's lock failed", e);
      }
    }
  }
}
