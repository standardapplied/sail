/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.pty.Account;
import ai.singlr.sail.pty.Locales;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtyWire;
import java.io.IOException;
import java.net.UnixDomainSocketAddress;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.Comparator;
import java.util.List;

/**
 * The self-test's check of the local host becoming another binary in place ({@code sail session
 * handover}), which replaces the process that runs it, so it is the self-test's last and has two
 * halves. {@link #ask}: a host with two sessions, every thread of a running host beside it, is
 * asked on its own socket to become a copy of this binary. {@link #adopted}: the copy, run as the
 * same process, finds what it was handed, adopts both sessions, reads back what each printed
 * before, has one evaluate a line, ends the other with exit 7 and reads that status, finds its shim
 * collected, and finds no stopping signal blocked. That {@code execve} keeps the pty masters and
 * the lock open across, in the native image and under the hardened runtime the app ships it with,
 * is what only this run shows.
 */
final class PtySelfTestHandover {

  private PtySelfTestHandover() {}

  private static boolean nativeImage() {
    return System.getProperty("org.graalvm.nativeimage.imagecode") != null;
  }

  static LocalPtyAccess accessIn(Path home) throws IOException {
    var account = Account.current();
    return new LocalPtyAccess(
        new Account(account.name(), home, account.shell()),
        System.getenv(),
        Locales::installed,
        LocalPtyAccess::peer);
  }

  /** How the probes' local host runs in {@code home}: handed over, it goes on as this check. */
  private static LocalPtyHost.Run runIn(Path home, Path binary) {
    return new LocalPtyHost.Run(
        PtyHostCommand::shimCommand,
        binary,
        successor -> List.of(successor.toString(), "_pty-selftest", home.toString()),
        LocalPtyHost.IDLE,
        LocalPtyHost.Run.handedHere());
  }

  /**
   * What the probe's host is asked to become: a copy of this binary, as the app's copy of a new
   * release is one; or, run from a class path, a launcher of this class path's {@code sail}.
   */
  private static Path successorIn(Path home) throws IOException {
    var successor = home.resolve("sail");
    if (nativeImage()) {
      Files.copy(SailPaths.binaryPath(), successor);
    } else {
      Files.writeString(
          successor,
          "#!/bin/sh\nexec '"
              + Path.of(System.getProperty("java.home"), "bin", "java")
              + "' --enable-native-access=ALL-UNNAMED '-Duser.home="
              + System.getProperty("user.home")
              + "' -cp '"
              + System.getProperty("java.class.path")
              + "' ai.singlr.sail.Main \"$@\"\n");
    }
    Files.setPosixFilePermissions(successor, PosixFilePermissions.fromString("rwx------"));
    return successor;
  }

  /**
   * Starts a local host in a temporary home with two sessions, one the login shell and one that
   * exits 7 at its next line, each having printed a line, detaches from both and asks the host to
   * become {@link #successorIn}. Returns only when it did not: {@link #adopted} goes on.
   */
  static void ask() throws Exception {
    var home = Files.createTempDirectory("sail-h");
    try {
      var successor = successorIn(home);
      try (var host = LocalPtyHost.start(accessIn(home), runIn(home, successor))) {
        try (var client = SocketChannel.open(UnixDomainSocketAddress.of(host.socket()))) {
          PtySelfTestCommand.converse(
              client,
              () -> {
                PtySelfTestCommand.hello(client);
                open(client, "one", home, List.of());
                say(client, "echo first-$((6*7))\n", "first-42");
                detach(client);
                open(
                    client,
                    "two",
                    home,
                    List.of("sh", "-c", "echo second-$((6*7)); read x; exit 7"));
                PtySelfTestCommand.outputUntil(client, "second-42");
                detach(client);
              });
        }
        System.out.println(
            "handover-selftest: pid "
                + ProcessHandle.current().pid()
                + " asks its host to become "
                + successor);
        System.out.flush();
        LocalPtyHandover.ask(
            host.socket().resolveSibling(LocalPtyHost.ASKING), successor.toString());
      }
    } finally {
      deleteTree(home);
    }
  }

  private static void deleteTree(Path dir) throws IOException {
    try (var left = Files.walk(dir)) {
      for (var path : left.sorted(Comparator.reverseOrder()).toList()) {
        Files.deleteIfExists(path);
      }
    }
  }

  private static void detach(SocketChannel channel) throws IOException {
    PtyWire.write(channel, new PtyMessage.Detach());
    PtySelfTestCommand.readTo(channel, PtyMessage.Ok.class);
  }

  /**
   * As the binary the probe's host became: adopts what it was handed in {@code home}, finds both
   * sessions' earlier lines in their replays, has the shell evaluate another, ends the other with
   * exit 7 and reads that status with its shim collected, and finds no stopping signal blocked.
   * Returns what it found, for the log.
   */
  static String adopted(Path home) throws Exception {
    var me = ProcessHandle.current();
    var successor = home.resolve("sail");
    var running = me.info().command().orElse("");
    if (nativeImage() && !Files.isSameFile(Path.of(running), successor)) {
      throw new IllegalStateException(
          "this process runs " + running + ", not the copy " + successor);
    }
    try (var host = LocalPtyHost.start(accessIn(home), runIn(home, successor));
        var client = SocketChannel.open(UnixDomainSocketAddress.of(host.socket()))) {
      var ended = new String[1];
      PtySelfTestCommand.converse(
          client,
          () -> {
            PtySelfTestCommand.hello(client);
            PtyWire.write(client, new PtyMessage.Attach("one", true));
            PtySelfTestCommand.expect(PtyMessage.Ok.class, PtyWire.read(client));
            PtySelfTestCommand.outputUntil(client, "first-42");
            say(client, "echo again-$((6*7))\n", "again-42");
            detach(client);
            PtyWire.write(client, new PtyMessage.Attach("two", true));
            PtySelfTestCommand.expect(PtyMessage.Ok.class, PtyWire.read(client));
            PtyWire.write(client, new PtyMessage.Input(2, "\n".getBytes(StandardCharsets.UTF_8)));
            ended[0] = endingAfter(client, "second-42");
          });
      if (!"exited(7)".equals(ended[0])) {
        throw new IllegalStateException("the second session ended as " + ended[0]);
      }
      var children = me.children().count();
      if (children != 1) {
        throw new IllegalStateException(
            children + " children are left, not the one shell's shim alone");
      }
      return "pid "
          + me.pid()
          + " became "
          + running
          + ", adopted both sessions with what they printed, kept exit 7, signal mask "
          + blocked(me.pid());
    } finally {
      deleteTree(home);
    }
  }

  /**
   * The signals {@code pid} blocks, as {@code ps} prints them: a host that became another binary
   * keeps the mask of the thread that asked, and one that blocked a hangup, an interrupt or a
   * termination could not be stopped. A {@code ps} that prints no mask is said so, not judged.
   */
  private static String blocked(long pid) throws Exception {
    var ps = new ProcessBuilder("ps", "-o", "sigmask=", "-p", Long.toString(pid)).start();
    String mask;
    try (var said = ps.getInputStream()) {
      mask = new String(said.readAllBytes(), StandardCharsets.UTF_8).strip();
    }
    if (PtySelfTestCommand.exitOf(ps) != 0 || !mask.matches("[0-9a-fA-F]{1,16}")) {
      return "unread";
    }
    var blocked = Long.parseUnsignedLong(mask, 16);
    for (var signal : List.of(1, 2, 15)) {
      if ((blocked & 1L << signal - 1) != 0) {
        throw new IllegalStateException("signal " + signal + " is blocked: mask " + mask);
      }
    }
    return mask;
  }

  private static void open(SocketChannel channel, String name, Path folder, List<String> command)
      throws IOException {
    PtyWire.write(channel, new PtyMessage.Create(name, command, folder.toString(), "", "", 80, 24));
    PtySelfTestCommand.expect(PtyMessage.Ok.class, PtyWire.read(channel));
    PtyWire.write(channel, new PtyMessage.Attach(name, true));
    PtySelfTestCommand.expect(PtyMessage.Ok.class, PtyWire.read(channel));
  }

  /** Types {@code line} into the attached session and reads its output until {@code marker}. */
  private static void say(SocketChannel channel, String line, String marker) throws IOException {
    PtyWire.write(channel, new PtyMessage.Input(1, line.getBytes(StandardCharsets.UTF_8)));
    PtySelfTestCommand.outputUntil(channel, marker);
  }

  /** How the attached session ended, once it has said {@code marker} and ends. */
  private static String endingAfter(SocketChannel channel, String marker) throws IOException {
    var said = new StringBuilder();
    while (true) {
      switch (PtyWire.read(channel)) {
        case PtyMessage.Output(var seq, var bytes) ->
            said.append(new String(bytes, StandardCharsets.UTF_8));
        case PtyMessage.SessionEnded(var reason) -> {
          if (!said.toString().contains(marker)) {
            throw new IllegalStateException("the replay lacks '" + marker + "': " + said);
          }
          return reason;
        }
        default -> {}
      }
    }
  }
}
