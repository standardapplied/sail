/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.pty.Account;
import ai.singlr.sail.pty.InPlace;
import java.io.IOException;
import java.net.StandardProtocolFamily;
import java.net.UnixDomainSocketAddress;
import java.nio.ByteBuffer;
import java.nio.channels.ServerSocketChannel;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.InvalidPathException;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFileAttributes;
import java.nio.file.attribute.PosixFilePermission;
import java.nio.file.attribute.PosixFilePermissions;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.locks.LockSupport;
import java.util.stream.Collectors;

/**
 * How the terminal host of a person's machine is asked to become another {@code sail} binary, and
 * what crosses that change ({@link LocalPtyHost} makes it).
 *
 * <p>The asking is one line each way on a socket of its own beside the host's ({@link
 * LocalPtyHost#ASKING}, {@link Door}), spoken only between a binary's own command and its own host,
 * so it is no part of the terminal's wire and a client never needs to know it: the binary's path,
 * answered {@link #REFUSED} and why when nothing changed, or {@link #HANDING} once the host has let
 * go of its sessions and is about to become that binary. The connection then ends as the host
 * becomes it, or says {@link #FAILED} and why when the system would not run the binary and the host
 * started itself again.
 */
final class LocalPtyHandover {

  static final String HANDING = "handing";
  static final String REFUSED = "refused ";
  static final String FAILED = "failed ";

  /** How long a binary has to answer {@code --version} before a handover to it is refused. */
  static final Duration LOADS = Duration.ofSeconds(10);

  private static final Duration ACCEPT_PAUSE = Duration.ofSeconds(1);

  /** The longest line either side reads: a path of 4096 bytes, the most a system takes, fits. */
  static final int MAX_LINE = 8192;

  private LocalPtyHandover() {}

  /**
   * What a host that became this binary was handed, by the host it was: the descriptor that holds
   * the directory's lock, and each live session's pty master by its name.
   */
  record Handed(int lock, Map<String, Integer> masters) {

    Handed {
      masters = Map.copyOf(masters);
    }

    /**
     * What {@code value}, read from {@link InPlace#HANDED}, hands process {@code pid}: nothing when
     * it is absent or addressed to another process, as an environment a child inherited is.
     */
    static Optional<Handed> of(String value, long pid) {
      var fields = value == null ? new String[0] : value.split(",");
      if (fields.length < 2 || !fields[0].equals(Long.toString(pid))) {
        return Optional.empty();
      }
      var masters = new LinkedHashMap<String, Integer>();
      for (var field : List.of(fields).subList(2, fields.length)) {
        var named = field.split("=");
        masters.put(named[0], Integer.parseInt(named[1]));
      }
      return Optional.of(new Handed(Integer.parseInt(fields[1]), masters));
    }

    /** This, addressed to process {@code pid}, as {@link #of} reads it. */
    String to(long pid) {
      return pid
          + ","
          + lock
          + masters.entrySet().stream()
              .map(master -> "," + master.getKey() + "=" + master.getValue())
              .sorted()
              .collect(Collectors.joining());
    }
  }

  /**
   * The binary {@code named} once it may take the host of {@code account} over: named by its
   * absolute path, a file of the account's own that no one else may write, read without following a
   * link, since whoever could write it would run as this person; and one that answers {@code
   * --version} with exit 0 within {@code loads}, which shows that this machine runs it. The wait is
   * for a binary that starts and never answers: a host must refuse it, not wait on it for good. The
   * file alone is read: the directories above it are its asker's to keep, who is this person.
   */
  static Path checked(String named, Account account, Duration loads) throws IOException {
    var binary = pathOf(named);
    if (!Files.exists(binary, LinkOption.NOFOLLOW_LINKS)) {
      throw new IOException("There is no file '" + binary + "' to hand the terminal host over to.");
    }
    var found = Files.readAttributes(binary, PosixFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
    var others =
        found.permissions().contains(PosixFilePermission.GROUP_WRITE)
            || found.permissions().contains(PosixFilePermission.OTHERS_WRITE);
    if (!found.isRegularFile() || !found.owner().getName().equals(account.name()) || others) {
      throw new IOException(
          "The terminal host is handed over only to a file that "
              + account.name()
              + " owns and no one else may write, and '"
              + binary
              + "' is "
              + (found.isRegularFile() ? "a file" : "no file")
              + " owned by "
              + found.owner().getName()
              + " with mode "
              + PosixFilePermissions.toString(found.permissions())
              + ".");
    }
    requireRuns(binary, loads);
    return binary;
  }

  /** The absolute path {@code named} is, or a refusal of what is none. */
  private static Path pathOf(String named) throws IOException {
    try {
      var path = Path.of(named);
      if (path.isAbsolute()) {
        return path;
      }
    } catch (InvalidPathException none) {
      var unused = none;
    }
    throw new IOException(
        "A terminal host is handed over to a sail binary named by its absolute path, not '"
            + named
            + "'.");
  }

  private static void requireRuns(Path binary, Duration loads) throws IOException {
    var asked = new ProcessBuilder(binary.toString(), "--version");
    asked.redirectInput(ProcessBuilder.Redirect.from(Path.of("/dev/null").toFile()));
    asked.redirectOutput(ProcessBuilder.Redirect.DISCARD);
    asked.redirectError(ProcessBuilder.Redirect.DISCARD);
    Process answering;
    try {
      answering = asked.start();
    } catch (IOException notRun) {
      throw new IOException(
          "This machine could not run '" + binary + " --version', so the terminal host stays.",
          notRun);
    }
    try {
      if (!answering.waitFor(loads.toMillis(), TimeUnit.MILLISECONDS)) {
        answering.destroyForcibly();
        throw new IOException(
            "'"
                + binary
                + " --version' did not answer within "
                + loads.toSeconds()
                + " s, so the terminal host stays.");
      }
    } catch (InterruptedException interrupted) {
      answering.destroyForcibly();
      Thread.currentThread().interrupt();
      throw new IOException("Interrupted asking '" + binary + " --version'.", interrupted);
    }
    if (answering.exitValue() != 0) {
      throw new IOException(
          "'"
              + binary
              + " --version' ended with exit "
              + answering.exitValue()
              + ", so the terminal host stays.");
    }
  }

  /**
   * Asks the host listening at {@code asking} to become {@code binary}, and returns once it has let
   * go of its sessions and the system has started the binary as that process, which is serving a
   * moment later, when its socket answers; throws what the host refused or failed with, in its
   * words, or that no host answered there.
   */
  static void ask(Path asking, String binary) throws IOException {
    try (var connection = SocketChannel.open(StandardProtocolFamily.UNIX)) {
      try {
        connection.connect(UnixDomainSocketAddress.of(asking));
      } catch (IOException none) {
        throw new IOException("No terminal host of this machine is listening at " + asking + ".");
      }
      exchange(connection, asking, binary);
    }
  }

  /**
   * The asker's side on {@code connection}, made to the host at {@code asking}. A host that refuses
   * who asks answers and hangs up without reading the request, so the request may find the
   * connection already closed: that it could not be written is no answer, and what the host said is
   * still there to read.
   */
  static void exchange(SocketChannel connection, Path asking, String binary) throws IOException {
    try {
      say(connection, binary);
    } catch (IOException unread) {
      var unused = unread;
    }
    var answer = line(connection);
    if (answer.startsWith(REFUSED)) {
      throw new IOException(answer.substring(REFUSED.length()));
    }
    if (!answer.equals(HANDING)) {
      throw new IOException("The terminal host at " + asking + " went away without an answer.");
    }
    var after = line(connection);
    if (after.startsWith(FAILED)) {
      throw new IOException(after.substring(FAILED.length()));
    }
  }

  /** Writes {@code line} and its end. */
  static void say(SocketChannel connection, String line) throws IOException {
    var bytes = ByteBuffer.wrap((line + "\n").getBytes(StandardCharsets.UTF_8));
    while (bytes.hasRemaining()) {
      connection.write(bytes);
    }
  }

  /**
   * The next line {@code connection} says, without its end: empty at the connection's end, and as
   * much as was read of one cut short or longer than {@link #MAX_LINE}.
   */
  static String line(SocketChannel connection) throws IOException {
    var read = ByteBuffer.allocate(MAX_LINE);
    var one = ByteBuffer.allocate(1);
    while (read.hasRemaining() && connection.read(one.clear()) == 1 && one.get(0) != '\n') {
      read.put(one.get(0));
    }
    return new String(read.array(), 0, read.position(), StandardCharsets.UTF_8);
  }

  /** Says {@code line} to whoever asked; one who has gone hears nothing, and nothing waits. */
  static void tell(SocketChannel asked, String line) {
    try {
      say(asked, line);
    } catch (IOException gone) {
      var unused = gone;
    }
  }

  /** What a host does once a request names a binary that may take it over. */
  @FunctionalInterface
  interface HandingOver {
    void to(Path binary, SocketChannel asked) throws IOException;
  }

  /**
   * The host's side of the asking: the socket it listens on, owner-only, each request answered on a
   * thread of its own. A request is refused in words when another account made it or when the
   * binary it names may not take the host over ({@link #checked}); otherwise the host is handed
   * over, and whatever that refuses is said in its words too.
   */
  static final class Door implements AutoCloseable {

    private final Path socket;
    private final ServerSocketChannel listener;
    private final LocalPtyAccess access;
    private final HandingOver handingOver;

    private Door(
        Path socket, ServerSocketChannel listener, LocalPtyAccess access, HandingOver handingOver) {
      this.socket = socket;
      this.listener = listener;
      this.access = access;
      this.handingOver = handingOver;
    }

    /** Listens at {@code socket}, replacing what a host that is gone left there. */
    static Door open(Path socket, LocalPtyAccess access, HandingOver handingOver)
        throws IOException {
      Files.deleteIfExists(socket);
      var listener = ServerSocketChannel.open(StandardProtocolFamily.UNIX);
      try {
        listener.bind(UnixDomainSocketAddress.of(socket));
        Files.setPosixFilePermissions(socket, LocalPtyDirectory.OWNER_ONLY);
      } catch (IOException | RuntimeException failed) {
        listener.close();
        throw failed;
      }
      var door = new Door(socket, listener, access, handingOver);
      Thread.ofVirtual().name("pty-host-asking").start(door::accept);
      return door;
    }

    /**
     * Takes requests until closed. An accept that fails while it is open is logged and passed over
     * after a pause, as the host's own is.
     */
    private void accept() {
      while (listener.isOpen()) {
        try {
          var connection = listener.accept();
          Thread.ofVirtual().name("pty-host-asked").start(() -> answer(connection));
        } catch (IOException failed) {
          if (listener.isOpen()) {
            System.err.println("pty-host: asking-accept-failed reason=" + failed.getMessage());
            LockSupport.parkNanos(ACCEPT_PAUSE.toNanos());
          }
        }
      }
    }

    private void answer(SocketChannel connection) {
      try (connection) {
        try {
          access.admit(connection);
          handingOver.to(checked(line(connection), access.account(), LOADS), connection);
        } catch (IOException refused) {
          tell(connection, REFUSED + refused.getMessage());
        }
      } catch (IOException gone) {
        var unused = gone;
      }
    }

    /** Whether it still takes requests: not once closed. */
    boolean listening() {
      return listener.isOpen();
    }

    /** Stops listening and takes the socket away. */
    @Override
    public void close() throws IOException {
      listener.close();
      Files.deleteIfExists(socket);
    }
  }
}
