/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assumptions.assumeFalse;

import ai.singlr.sail.commands.LocalPtyHandover.Handed;
import ai.singlr.sail.pty.Account;
import java.io.IOException;
import java.net.StandardProtocolFamily;
import java.net.UnixDomainSocketAddress;
import java.nio.channels.ServerSocketChannel;
import java.nio.channels.SocketChannel;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Duration;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * What crosses a host's change of binary, and which binary may take a host over: each refusal in
 * its own words, on real files and a real {@code --version} run. The change itself is {@code
 * LocalPtyHostProcessTest}'s, on real processes.
 */
class LocalPtyHandoverTest {

  private static final Duration LOADS = Duration.ofSeconds(30);

  @TempDir Path dir;

  private Account account() throws IOException {
    return Account.current();
  }

  private Path binary(String name, String script, String mode) throws IOException {
    var binary = Files.writeString(dir.resolve(name), script);
    Files.setPosixFilePermissions(binary, PosixFilePermissions.fromString(mode));
    return binary;
  }

  private String refusal(Path binary, Duration loads) {
    return assertThrows(
            IOException.class, () -> LocalPtyHandover.checked(binary.toString(), account(), loads))
        .getMessage();
  }

  @Test
  void whatAHostIsHandedIsReadBackByTheProcessItIsAddressedTo() {
    var handed = new Handed(7, Map.of("build", 12, "notes.v2", 9));

    assertEquals("41,7,build=12,notes.v2=9", handed.to(41));
    assertEquals(Optional.of(handed), Handed.of(handed.to(41), 41));
    assertEquals(Optional.of(new Handed(7, Map.of())), Handed.of("41,7", 41));
  }

  @Test
  void whatIsAddressedToAnotherProcessOrToNoneHandsNothing() {
    assertEquals(Optional.empty(), Handed.of(new Handed(7, Map.of("build", 12)).to(41), 42));
    assertEquals(Optional.empty(), Handed.of(null, 41));
    assertEquals(Optional.empty(), Handed.of("", 41));
  }

  @Test
  void aBinaryOfThePersonsOwnThatAnswersItsVersionMayTakeTheHostOver() throws IOException {
    var binary = binary("sail", "#!/bin/sh\n[ \"$1\" = --version ]\n", "rwx------");

    assertEquals(binary, LocalPtyHandover.checked(binary.toString(), account(), LOADS));
  }

  @Test
  void aBinaryNotNamedByItsAbsolutePathIsRefused() {
    assertEquals(
        "A terminal host is handed over to a sail binary named by its absolute path, not"
            + " 'bin/sail'.",
        refusal(Path.of("bin/sail"), LOADS));
  }

  /** What an asker sends is refused in words whatever it is: a NUL names no path at all. */
  @Test
  void whatNamesNoPathAtAllIsRefusedInTheSameWords() {
    var refused =
        assertThrows(
            IOException.class, () -> LocalPtyHandover.checked("/opt/\u0000sail", account(), LOADS));

    assertEquals(
        "A terminal host is handed over to a sail binary named by its absolute path, not"
            + " '/opt/\u0000sail'.",
        refused.getMessage());
  }

  @Test
  void aBinaryThatIsNotThereIsRefused() {
    var absent = dir.resolve("absent");

    assertEquals(
        "There is no file '" + absent + "' to hand the terminal host over to.",
        refusal(absent, LOADS));
  }

  @Test
  void aBinaryOthersMayWriteIsRefusedNamingItsOwnerAndMode() throws IOException {
    var me = account().name();
    for (var mode : new String[] {"rwxrwx---", "rwx---rwx"}) {
      var binary = binary("sail", "#!/bin/sh\nexit 0\n", mode);

      assertEquals(
          "The terminal host is handed over only to a file that "
              + me
              + " owns and no one else may write, and '"
              + binary
              + "' is a file owned by "
              + me
              + " with mode "
              + mode
              + ".",
          refusal(binary, LOADS));
    }
  }

  @Test
  void aLinkToABinaryIsRefusedAsNoFile() throws IOException {
    var me = account().name();
    var link =
        Files.createSymbolicLink(
            dir.resolve("link"), binary("sail", "#!/bin/sh\nexit 0\n", "rwx------"));

    assertEquals(
        "The terminal host is handed over only to a file that "
            + me
            + " owns and no one else may write, and '"
            + link
            + "' is no file owned by "
            + me
            + " with mode "
            + PosixFilePermissions.toString(
                Files.getPosixFilePermissions(link, LinkOption.NOFOLLOW_LINKS))
            + ".",
        refusal(link, LOADS));
  }

  @Test
  void aFolderIsRefusedAsNoFile() throws IOException {
    var me = account().name();
    var folder = Files.createDirectory(dir.resolve("sail"));
    Files.setPosixFilePermissions(folder, PosixFilePermissions.fromString("rwx------"));

    assertEquals(
        "The terminal host is handed over only to a file that "
            + me
            + " owns and no one else may write, and '"
            + folder
            + "' is no file owned by "
            + me
            + " with mode rwx------.",
        refusal(folder, LOADS));
  }

  /** {@code /bin/sh} is root's on every system the host runs on. */
  @Test
  void aBinaryAnotherAccountOwnsIsRefused() throws IOException {
    var me = account().name();
    assumeFalse(me.equals("root"), "root owns /bin/sh");
    var theirs = Path.of("/bin/sh").toRealPath();

    assertEquals(
        "The terminal host is handed over only to a file that "
            + me
            + " owns and no one else may write, and '"
            + theirs
            + "' is a file owned by root with mode "
            + PosixFilePermissions.toString(Files.getPosixFilePermissions(theirs))
            + ".",
        refusal(theirs, LOADS));
  }

  @Test
  void aBinaryThatDoesNotAnswerItsVersionWithExitZeroIsRefused() throws IOException {
    var failing = binary("sail", "#!/bin/sh\nexit 3\n", "rwx------");

    assertEquals(
        "'" + failing + " --version' ended with exit 3, so the terminal host stays.",
        refusal(failing, LOADS));
  }

  @Test
  void aBinaryThatCannotBeRunIsRefused() throws IOException {
    var data = binary("sail", "not a program\n", "rw-------");

    assertEquals(
        "This machine could not run '" + data + " --version', so the terminal host stays.",
        refusal(data, LOADS));
  }

  /**
   * A binary that starts and never answers is refused once its time is up, and is ended, which the
   * suite's check of what a class leaves running holds.
   */
  @Test
  void aBinaryThatNeverAnswersItsVersionIsRefusedAfterItsTime() throws IOException {
    var silent = binary("sail", "#!/bin/sh\nexec sleep 600\n", "rwx------");

    assertEquals(
        "'" + silent + " --version' did not answer within 0 s, so the terminal host stays.",
        refusal(silent, Duration.ofMillis(50)));
  }

  /**
   * A host that refuses who asks answers and hangs up before it reads the request. Here it has done
   * both before the asker writes, so the write finds the connection closed: the asker still reads
   * the refusal, in the host's words.
   */
  @Test
  void aRefusalTheHostGaveBeforeTheRequestWasWrittenIsStillRead() throws IOException {
    var socket = dir.resolve("new.sock");
    try (var host = ServerSocketChannel.open(StandardProtocolFamily.UNIX);
        var asker = SocketChannel.open(StandardProtocolFamily.UNIX)) {
      host.bind(UnixDomainSocketAddress.of(socket));
      asker.connect(UnixDomainSocketAddress.of(socket));
      try (var asked = host.accept()) {
        LocalPtyHandover.say(asked, LocalPtyHandover.REFUSED + "This host serves another alone.");
      }

      var refused =
          assertThrows(
              IOException.class, () -> LocalPtyHandover.exchange(asker, socket, "/usr/bin/sail"));

      assertEquals("This host serves another alone.", refused.getMessage());
    }
  }

  /** A host that hangs up having said nothing went away, whether or not the request was written. */
  @Test
  void aHostThatHangsUpBeforeTheRequestWasWrittenWentAwayWithoutAnAnswer() throws IOException {
    var socket = dir.resolve("new.sock");
    try (var host = ServerSocketChannel.open(StandardProtocolFamily.UNIX);
        var asker = SocketChannel.open(StandardProtocolFamily.UNIX)) {
      host.bind(UnixDomainSocketAddress.of(socket));
      asker.connect(UnixDomainSocketAddress.of(socket));
      host.accept().close();

      var refused =
          assertThrows(
              IOException.class, () -> LocalPtyHandover.exchange(asker, socket, "/usr/bin/sail"));

      assertEquals(
          "The terminal host at " + socket + " went away without an answer.", refused.getMessage());
    }
  }

  @Test
  void askingWhereNoHostListensSaysSo() {
    var nowhere = dir.resolve("new.sock");

    var refused =
        assertThrows(IOException.class, () -> LocalPtyHandover.ask(nowhere, "/usr/bin/sail"));

    assertEquals(
        "No terminal host of this machine is listening at " + nowhere + ".", refused.getMessage());
  }
}
