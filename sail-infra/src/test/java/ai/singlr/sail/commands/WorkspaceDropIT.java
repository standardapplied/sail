/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.api.OperationsFactory;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.engine.AbstractIncusIT;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerManager;
import ai.singlr.sail.engine.IncusStorage;
import ai.singlr.sail.engine.PoolSource;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyEvents;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtySessionHost;
import ai.singlr.sail.pty.PtyWire;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.StandardProtocolFamily;
import java.net.UnixDomainSocketAddress;
import java.nio.channels.SocketChannel;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.time.Instant;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.regex.Pattern;
import java.util.stream.IntStream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Drops into a real Incus workspace on a ZFS pool through the terminal door, admitted as production
 * admits them: a drop lands whole, byte for byte; a drop into a terminal session lands in that
 * session's drops folder as the dev user, and the folder goes when the session ends; what a person
 * attaches to an open chat of their own lands in the chat's drops folder, which the sweep keeps; a
 * drop whose disk fills while it streams is refused as having no room and leaves nothing, the
 * disk's room given back; a workspace stopped mid-drop adds nothing, and what its stop left on disk
 * is gone once its files are next opened. Each ends with no stage in the folder and no files script
 * left. Self-cleaning: the instance and its pool are removed.
 */
class WorkspaceDropIT extends AbstractIncusIT {

  private static final String PROJECT = "sail-it-drops";
  private static final String WORKSPACE = "w";
  private static final String INSTANCE = PROJECT + "-" + WORKSPACE;
  private static final String POOL = "sail-it-drops";
  private static final String FOLDER = "/home/dev/workspace";
  private static final int CHUNK = PtyMessage.DROP_CHUNK;
  private static final String SESSION = "drops";
  private static final String CHAT = "0192f0c0-0000-7000-8000-00000000000a";
  private static final String ENDED_CHAT = "0192f0c0-0000-7000-8000-00000000000b";
  private static final String BENS_CHAT = "0192f0c0-0000-7000-8000-00000000000c";
  private static final String DROPS = "/home/dev/.sail/drops/";

  @TempDir Path dir;

  private final SecureRandom random = new SecureRandom();

  private final PtyIdentity.Person ana =
      new PtyIdentity.Person(new Actor("ana", Role.MEMBER, Actor.Lane.API));

  private PtySessionHost startHost(Path dbPath) throws IOException {
    var host =
        new PtySessionHost(
            dir.resolve("h.sock"),
            dir.resolve("s"),
            64 * 1024,
            token -> ana,
            new PtyHostAccess(() -> OperationsFactory.open(dbPath)),
            PtyEvents.NONE,
            "0.0.0-test",
            PtySessionHost.Handoff.NONE,
            PtySessionHost.Network.on(
                new InetSocketAddress(InetAddress.getLoopbackAddress(), 0),
                hash -> {
                  if (!Secrets.hash("tok-ana").equals(hash)) {
                    throw new IOException("The credential is not valid.");
                  }
                  return ana;
                }));
    host.start();
    return host;
  }

  private SocketChannel open(PtySessionHost host) throws IOException {
    var ticket =
        assertInstanceOf(
            PtyMessage.Ticket.class,
            SessionClient.ticket(
                dir.resolve("h.sock"),
                "tok-ana",
                PtyMessage.TicketAction.FILES,
                PROJECT,
                WORKSPACE));
    var channel = SocketChannel.open(host.tcpAddress().orElseThrow());
    PtyWire.handshake(channel, channel);
    PtyWire.write(channel, new PtyMessage.Hello(ticket.ticket()));
    assertInstanceOf(PtyMessage.Welcome.class, PtyWire.read(channel));
    return channel;
  }

  /** The drop's next answer that is neither a tick nor its progress. */
  private static PtyMessage answer(SocketChannel channel) throws IOException {
    while (true) {
      var message = PtyWire.read(channel);
      if (!(message instanceof PtyMessage.FilesTick)
          && !(message instanceof PtyMessage.DropProgress)) {
        return message;
      }
    }
  }

  /** Begins a drop of one file {@code name} of {@code size} bytes into the folder: its transfer. */
  private static String begin(SocketChannel channel, String name, long size) throws IOException {
    PtyWire.write(channel, new PtyMessage.DropBegin(FOLDER, "", 1, size, List.of(name)));
    var ready = PtyWire.read(channel);
    return assertInstanceOf(PtyMessage.DropReady.class, ready, () -> "" + ready).transfer();
  }

  /** Sends {@code bytes} as file {@code name}, from its entry to its digest. */
  private static void send(SocketChannel channel, String name, byte[] bytes) throws Exception {
    PtyWire.write(channel, new PtyMessage.DropEntry(name, false, false, 0, bytes.length));
    for (var at = 0; at < bytes.length; at += CHUNK) {
      var piece = Arrays.copyOfRange(bytes, at, Math.min(bytes.length, at + CHUNK));
      PtyWire.write(channel, new PtyMessage.DropBytes(false, piece));
    }
    PtyWire.write(
        channel, new PtyMessage.DropFileEnd(MessageDigest.getInstance("SHA-256").digest(bytes)));
  }

  private byte[] randomBytes(int size) {
    var bytes = new byte[size];
    random.nextBytes(bytes);
    return bytes;
  }

  private String inInstance(String script) throws Exception {
    var ran =
        shell.exec(
            List.of(
                "incus",
                "exec",
                INSTANCE,
                "--user",
                "1000",
                "--group",
                "1000",
                "--cwd",
                "/",
                "--env",
                "HOME=/home/dev",
                "--",
                "bash",
                "-c",
                script));
    assertTrue(ran.ok(), script + " failed: " + ran.stderr());
    return ran.stdout().strip();
  }

  /** The drops' stages in the folder, by name. */
  private List<String> stages() throws Exception {
    var listed =
        inInstance(
            "ls -A " + FOLDER + " | grep -E '^\\.sail-save-[A-Za-z0-9]{10}\\.part$' || true");
    return listed.isEmpty() ? List.of() : List.of(listed.split("\n"));
  }

  private boolean landedHere(String name) throws Exception {
    return inInstance("[ -e " + FOLDER + "/" + name + " ] && echo yes || echo no").equals("yes");
  }

  /** Whether a process of the dev user's runs in the instance: a files script, nothing else. */
  private boolean scriptRuns() throws Exception {
    var ran =
        exec(
            INSTANCE,
            List.of(
                "sh",
                "-c",
                "for p in /proc/[0-9]*; do [ \"$(stat -c %u $p 2>/dev/null)\" = 1000 ] && echo"
                    + " $p; done"));
    return !ran.stdout().isBlank();
  }

  private void awaitNoScripts() throws Exception {
    var deadline = System.nanoTime() + 10_000_000_000L;
    while (scriptRuns()) {
      assertTrue(System.nanoTime() < deadline, "a files script outlived its drop by 10 s");
    }
  }

  @Test
  void aDropIntoARealWorkspaceLandsWholeOrLeavesNothing() throws Exception {
    ensureIncusOrSkip();
    var dbPath = dir.resolve("sail.db");
    String anaId;
    try (var db = Sqlite.open(dbPath)) {
      new SchemaManager(db).migrate();
      HeldProjects.hold(db, PROJECT);
      anaId = new FdeStore(db).add("ana", "Ana", "ana@example.com", "member").id();
      var benId = new FdeStore(db).add("ben", "Ben", "ben@example.com", "member").id();
      var chats = new ChatStore(db);
      chats.open(chat(CHAT, anaId));
      chats.open(chat(ENDED_CHAT, anaId));
      chats.ended(ENDED_CHAT, Instant.now());
      chats.open(chat(BENS_CHAT, benId));
    }
    try {
      shell.exec(List.of("incus", "storage", "delete", POOL));
      var made = new IncusStorage(shell).create(POOL, new PoolSource.File(2048));
      assertTrue(made.ok(), "Incus could not make a file-backed zfs pool: " + made.stderr());
      launch(
          INSTANCE,
          "--storage",
          POOL,
          "-c",
          BoxInstances.PROJECT_KEY + "=" + PROJECT,
          "-c",
          BoxInstances.WORKSPACE_KEY + "=" + WORKSPACE,
          "-c",
          BoxInstances.OWNER_KEY + "=ana",
          "-c",
          BoxInstances.OWNER_ID_KEY + "=" + anaId,
          "-c",
          BoxInstances.READY_KEY + "=1762941601000");
      var prepared =
          exec(
              INSTANCE,
              List.of("bash", "-c", "mkdir -p " + FOLDER + " && chown -R 1000:1000 /home/dev"));
      assertTrue(prepared.ok(), prepared.stderr());
      try (var host = startHost(dbPath)) {
        landsWhole(host);
        manyLongNamesLand(host);
        aSessionsDropLandsInItsFolderAndGoesWithIt(host);
        aChatsAttachmentLandsInItsFolder(host);
        aFullDiskLeavesNothing(host);
        inInstance("mkdir " + DROPS + "dead");
        aStoppedWorkspaceLeavesNothing(host);
        assertEquals(
            CHAT,
            inInstance("ls " + DROPS),
            "the sweep kept the open chat's folder and removed the one nothing names");
      }
    } finally {
      deleteContainerQuietly(INSTANCE);
      try {
        shell.exec(List.of("incus", "storage", "delete", POOL));
      } catch (Exception ignored) {
      }
    }
  }

  private void landsWhole(PtySessionHost host) throws Exception {
    var bytes = randomBytes(3 * CHUNK + 7);
    try (var drop = open(host)) {
      begin(drop, "whole.bin", bytes.length);
      send(drop, "whole.bin", bytes);
      PtyWire.write(drop, new PtyMessage.DropEnd());
      assertEquals(new PtyMessage.DropLanded(List.of("whole.bin")), answer(drop));
    }
    assertEquals(
        HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes)),
        inInstance("sha256sum " + FOLDER + "/whole.bin | cut -d ' ' -f 1"),
        "it landed byte for byte");
    assertEquals(List.of(), stages());
    awaitNoScripts();
  }

  /**
   * A drop of 3,000 top-level files whose names are 750 KB together, most of what one begin frame
   * holds, lands every one through {@code incus exec}: the landing reads all its names before it
   * says any, so however much of them the exec's own pipes and sockets hold, Sail is never still
   * writing names to a landing that waits for someone to read what it said.
   */
  private void manyLongNamesLand(PtySessionHost host) throws Exception {
    var names = IntStream.range(0, 3000).mapToObj(at -> "n".repeat(246) + (1000 + at)).toList();
    try (var drop = open(host)) {
      PtyWire.write(drop, new PtyMessage.DropBegin(FOLDER, "", names.size(), 0, names));
      var ready = PtyWire.read(drop);
      assertInstanceOf(PtyMessage.DropReady.class, ready, () -> "" + ready);
      for (var name : names) {
        send(drop, name, new byte[0]);
      }
      PtyWire.write(drop, new PtyMessage.DropEnd());
      assertEquals(new PtyMessage.DropLanded(names), answer(drop));
    }
    assertEquals(
        "3000",
        inInstance("find " + FOLDER + " -maxdepth 1 -name 'n*' -type f -print -delete | wc -l"));
    assertEquals(List.of(), stages());
    awaitNoScripts();
  }

  /**
   * A drop into a live terminal session of the person's own lands in that session's drops folder,
   * the dev user's, byte for byte; one into a session that is not live is refused and makes
   * nothing; and once the session ends, its folder is gone.
   */
  private void aSessionsDropLandsInItsFolderAndGoesWithIt(PtySessionHost host) throws Exception {
    var folder = "/home/dev/.sail/drops/" + SESSION;
    var bytes = randomBytes(CHUNK + 7);
    try (var terminal = SocketChannel.open(StandardProtocolFamily.UNIX)) {
      terminal.connect(UnixDomainSocketAddress.of(dir.resolve("h.sock")));
      PtyWire.handshake(terminal, terminal);
      PtyWire.write(terminal, new PtyMessage.Hello(""));
      assertInstanceOf(PtyMessage.Welcome.class, PtyWire.read(terminal));
      PtyWire.write(
          terminal,
          new PtyMessage.Create(
              SESSION, List.of("sh", "-c", "read line"), "/tmp", PROJECT, "", 80, 24, WORKSPACE));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(terminal), "the session opened");
      PtyWire.write(terminal, new PtyMessage.Attach(SESSION, true));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(terminal), "the session attached");

      try (var drop = open(host)) {
        PtyWire.write(
            drop, new PtyMessage.DropBegin("", "no-such-session", 1, 1, List.of("1-shot.png")));
        var refused = assertInstanceOf(PtyMessage.FilesRefused.class, PtyWire.read(drop));
        assertEquals(PtyMessage.FilesRefusal.NOT_PERMITTED, refused.kind());
      }
      try (var drop = open(host)) {
        PtyWire.write(
            drop, new PtyMessage.DropBegin("", SESSION, 1, bytes.length, List.of("1-shot.png")));
        var ready = PtyWire.read(drop);
        assertInstanceOf(PtyMessage.DropReady.class, ready, () -> "" + ready);
        send(drop, "1-shot.png", bytes);
        PtyWire.write(drop, new PtyMessage.DropEnd());
        assertEquals(new PtyMessage.DropLanded(List.of("1-shot.png")), answer(drop));
      }
      assertEquals(
          "1000 1000 " + bytes.length,
          inInstance("stat -c '%u %g %s' " + folder + "/1-shot.png"),
          "it landed as the dev user");
      assertEquals(
          HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes)),
          inInstance("sha256sum " + folder + "/1-shot.png | cut -d ' ' -f 1"),
          "it landed byte for byte");
      assertEquals(SESSION, inInstance("ls /home/dev/.sail/drops"), "and nowhere else");

      PtyWire.write(terminal, new PtyMessage.Input(1, new byte[] {'\n'}));
      PtyMessage frame;
      while (!((frame = PtyWire.read(terminal)) instanceof PtyMessage.SessionEnded)) {
        continue;
      }
    }
    var deadline = System.nanoTime() + 30_000_000_000L;
    while (!inInstance("[ -e " + folder + " ] && echo kept || echo gone").equals("gone")) {
      assertTrue(
          System.nanoTime() < deadline, "the ended session's drops folder was never removed");
    }
    awaitNoScripts();
  }

  private static ChatStore.Chat chat(String id, String opener) {
    return new ChatStore.Chat(
        id,
        opener,
        PROJECT,
        WORKSPACE,
        "claude-code",
        "default",
        false,
        null,
        false,
        false,
        0,
        Instant.now(),
        null,
        null);
  }

  /**
   * What a person attaches to an open chat of their own lands in the chat's drops folder, which the
   * drop makes its person's alone before any launch, as the dev user and byte for byte; a chat that
   * ended and another person's chat in the same workspace take nothing and get no folder.
   */
  private void aChatsAttachmentLandsInItsFolder(PtySessionHost host) throws Exception {
    var bytes = randomBytes(CHUNK + 7);
    for (var refused : List.of(ENDED_CHAT, BENS_CHAT)) {
      try (var drop = open(host)) {
        PtyWire.write(drop, new PtyMessage.DropBegin("", refused, 1, 1, List.of("1-shot.png")));
        var answer = assertInstanceOf(PtyMessage.FilesRefused.class, PtyWire.read(drop));
        assertEquals(PtyMessage.FilesRefusal.NOT_PERMITTED, answer.kind());
      }
    }
    try (var drop = open(host)) {
      PtyWire.write(
          drop, new PtyMessage.DropBegin("", CHAT, 1, bytes.length, List.of("1-shot.png")));
      var ready = PtyWire.read(drop);
      assertInstanceOf(PtyMessage.DropReady.class, ready, () -> "" + ready);
      send(drop, "1-shot.png", bytes);
      PtyWire.write(drop, new PtyMessage.DropEnd());
      assertEquals(new PtyMessage.DropLanded(List.of("1-shot.png")), answer(drop));
    }
    assertEquals(
        "1000 1000 " + bytes.length,
        inInstance("stat -c '%u %g %s' " + DROPS + CHAT + "/1-shot.png"),
        "it landed as the dev user");
    assertEquals(
        HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes)),
        inInstance("sha256sum " + DROPS + CHAT + "/1-shot.png | cut -d ' ' -f 1"),
        "it landed byte for byte");
    assertEquals(
        "700", inInstance("stat -c %a " + DROPS + CHAT), "the folder is its person's alone");
    assertEquals(CHAT, inInstance("ls " + DROPS), "and nowhere else");
    awaitNoScripts();
  }

  /**
   * A disk filled by the workspace itself while the drop streams: the drop is refused as having no
   * room, with the bytes free, and nothing of it is left, so the room it took is given back.
   */
  private void aFullDiskLeavesNothing(PtySessionHost host) throws Exception {
    new ContainerManager(shell).setDiskQuota(INSTANCE, ((rootUsage() >> 20) + 48) + "MiB");
    var bytes = randomBytes(24 << 20);
    try (var drop = open(host)) {
      begin(drop, "full.bin", bytes.length);
      inInstance("head -c 128M /dev/urandom > " + FOLDER + "/filler 2>/dev/null; sync; true");
      var sending =
          CompletableFuture.runAsync(
              () -> {
                try {
                  send(drop, "full.bin", bytes);
                } catch (Exception cut) {
                  var unused = cut;
                }
              });
      var refused = assertInstanceOf(PtyMessage.FilesRefused.class, answer(drop));
      System.out.println("a drop into a disk that filled while it streamed: " + refused);
      assertEquals(PtyMessage.FilesRefusal.NO_SPACE, refused.kind(), refused.message());
      assertTrue(
          Pattern.compile("has no room for this drop: [0-9]+ bytes are free")
              .matcher(refused.message())
              .find(),
          refused.message());
      sending.join();
    }
    assertTrue(!landedHere("full.bin"), "nothing of it landed");
    assertEquals(List.of(), stages(), "no stage on a full disk");
    awaitNoScripts();
    inInstance("rm -f " + FOLDER + "/filler");
    var unset = shell.exec(List.of("incus", "config", "device", "unset", INSTANCE, "root", "size"));
    assertTrue(unset.ok(), "the quota is lifted: " + unset.stderr());
  }

  /**
   * A workspace stopped outside Sail mid-drop: the drop is refused in the runner's own words on its
   * own connection, nothing is added, and the stage the stop left on disk (its run killed, its
   * removal unreachable) is swept, however young, once the workspace is started and its files
   * opened, at the host's tick a few seconds later: a recorded stage no process works in.
   */
  private void aStoppedWorkspaceLeavesNothing(PtySessionHost host) throws Exception {
    var bytes = randomBytes(64 << 20);
    try (var drop = open(host)) {
      begin(drop, "stopped.bin", bytes.length);
      PtyWire.write(drop, new PtyMessage.DropEntry("stopped.bin", false, false, 0, bytes.length));
      for (var at = 0; at < 16 << 20; at += CHUNK) {
        PtyWire.write(
            drop, new PtyMessage.DropBytes(false, Arrays.copyOfRange(bytes, at, at + CHUNK)));
      }
      var held = 0L;
      while (held == 0) {
        var heard = PtyWire.read(drop);
        if (!(heard instanceof PtyMessage.FilesTick)) {
          held =
              assertInstanceOf(PtyMessage.DropProgress.class, heard, () -> "" + heard).received();
        }
      }
      assertTrue(!stages().isEmpty(), "the drop's stage, mid-drop");
      assertTrue(shell.exec(List.of("incus", "stop", "--force", INSTANCE)).ok());
      var cut = answer(drop);
      System.out.println("a drop cut by a stop outside Sail is answered " + cut);
      assertEquals(
          new PtyMessage.FilesRefused(
              0,
              PtyMessage.FilesRefusal.FAILED,
              "The workspace did not take the drop; nothing was added."),
          cut);
    }
    assertTrue(shell.exec(List.of("incus", "start", INSTANCE)).ok());
    System.out.println("a stop mid-drop left these stages on disk: " + stages());
    var deadline = System.nanoTime() + 60_000_000_000L;
    while (!stages().isEmpty()) {
      assertTrue(System.nanoTime() < deadline, "the stop's stage was never swept: " + stages());
      try (var next = open(host)) {
        PtyWire.write(next, new PtyMessage.FilesStat(1, FOLDER));
        assertInstanceOf(PtyMessage.FilesEntry.class, answer(next));
      }
      host.tick(System.nanoTime());
    }
    assertTrue(!landedHere("stopped.bin"), "nothing of it landed");
    awaitNoScripts();
  }

  /** The bytes the instance's root disk holds, as Incus reports them in its state. */
  private long rootUsage() throws Exception {
    var state =
        shell.exec(List.of("incus", "query", "/1.0/instances/" + INSTANCE + "/state")).stdout();
    var usage = Pattern.compile("\"root\":\\s*\\{[^}]*\"usage\":\\s*([0-9]+)").matcher(state);
    assertTrue(usage.find(), "Incus's state names no root disk usage: " + state);
    return Long.parseLong(usage.group(1));
  }
}
