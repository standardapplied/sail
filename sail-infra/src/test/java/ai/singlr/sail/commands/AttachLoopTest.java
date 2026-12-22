/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyAdmissions;
import ai.singlr.sail.pty.PtyEvents;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtySessionHost;
import ai.singlr.sail.pty.PtyWire;
import java.io.ByteArrayOutputStream;
import java.io.PipedInputStream;
import java.io.PipedOutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

@EnabledOnOs(OS.LINUX)
@Timeout(value = 120, unit = TimeUnit.SECONDS, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
class AttachLoopTest {

  @TempDir Path dir;

  @Test
  void conversesRendersOutputAndReportsTheEnding() throws Exception {
    try (var host =
        new PtySessionHost(
            dir.resolve("h.sock"),
            dir.resolve("s"),
            64 * 1024,
            token -> new PtyIdentity.Person(new Actor("uday", Role.ADMIN, Actor.Lane.API)),
            PtyAdmissions.NONE,
            PtyEvents.NONE,
            "0.0.0-test")) {
      host.start();
      try (var client = SessionClient.connect(dir.resolve("h.sock"))) {
        client.create(
            "s1", List.of("sh", "-c", "read a; echo pty-says:$a; exit 0"), "/tmp", "", "", 80, 24);
        var channel = client.attach("s1", true);

        var stdinFeed = new PipedOutputStream();
        var stdin = new PipedInputStream(stdinFeed);
        var stdout = new ByteArrayOutputStream();
        stdinFeed.write("hello\n".getBytes(StandardCharsets.UTF_8));
        stdinFeed.flush();

        var reason = AttachLoop.run(channel, stdin, stdout);

        assertEquals("exited(0)", reason);
        var rendered = stdout.toString(StandardCharsets.UTF_8);
        assertTrue(rendered.contains("pty-says:hello"));
        assertTrue(
            rendered.contains("[sail: you hold the write token]"),
            "the host's answer to the attach says the keyboard is this client's: " + rendered);
      }
    }
  }

  @Test
  void anObserverAndAMidSequenceReplayAreNarratedNotDropped() throws Exception {
    var frames = new ByteArrayOutputStream();
    var sink = java.nio.channels.Channels.newChannel(frames);
    PtyWire.write(sink, new PtyMessage.ReplayBegin(false, false, 0L));
    PtyWire.write(sink, new PtyMessage.Cwd("/home/dev/workspace/app"));
    PtyWire.write(sink, new PtyMessage.Output(-1, "old\n".getBytes(StandardCharsets.UTF_8)));
    PtyWire.write(sink, new PtyMessage.ReplayEnd());
    PtyWire.write(sink, new PtyMessage.Cwd("/home/dev/workspace/next"));
    PtyWire.write(sink, new PtyMessage.WriterChanged("mady", false));
    PtyWire.write(sink, new PtyMessage.WriterChanged("", false));
    PtyWire.write(sink, new PtyMessage.WriterChanged("uday", true));
    PtyWire.write(sink, new PtyMessage.SessionEnded("exited(0)"));
    var stdout = new ByteArrayOutputStream();

    var reason =
        AttachLoop.run(new ScriptedChannel(frames.toByteArray()), new PipedInputStream(), stdout);

    assertEquals("exited(0)", reason);
    var rendered = stdout.toString(StandardCharsets.UTF_8);
    var expectedOrder =
        List.of(
            "[sail: history resumes mid-sequence; the screen settles on the next redraw]",
            "old",
            "[sail: mady holds the write token]",
            "[sail: nobody holds the write token]",
            "[sail: you hold the write token]");
    var at = -1;
    for (var line : expectedOrder) {
      var next = rendered.indexOf(line, at + 1);
      assertTrue(next > at, "expected '" + line + "' in order in: " + rendered);
      at = next;
    }
  }

  /**
   * The person's terminal is shown the modes the program set and a replay's restore of them: each
   * replay starts by taking them off, so the Kitty flags are never pushed twice, and leaving takes
   * them off again, so the shell it returns to gets no bracketed paste and no Kitty keys.
   */
  @Test
  void aReplayAndTheWayOutTakeOffTheModesThePersonsTerminalWasShown() throws Exception {
    var modes = "\u001b[?2004h\u001b[>1u";
    var off = "\u001b[<1u\u001b[?2004l";
    var frames = new ByteArrayOutputStream();
    var sink = java.nio.channels.Channels.newChannel(frames);
    PtyWire.write(sink, new PtyMessage.ReplayBegin(true, false, 0L));
    PtyWire.write(sink, new PtyMessage.Output(-1, (modes + "a").getBytes(StandardCharsets.UTF_8)));
    PtyWire.write(sink, new PtyMessage.ReplayEnd());
    PtyWire.write(sink, new PtyMessage.ReplayBegin(true, false, 16L));
    PtyWire.write(sink, new PtyMessage.Output(-1, modes.getBytes(StandardCharsets.UTF_8)));
    PtyWire.write(sink, new PtyMessage.Output(-1, "b".getBytes(StandardCharsets.UTF_8)));
    PtyWire.write(sink, new PtyMessage.ReplayEnd());
    PtyWire.write(sink, new PtyMessage.SessionEnded("exited(0)"));
    var stdout = new ByteArrayOutputStream();

    AttachLoop.run(new ScriptedChannel(frames.toByteArray()), new PipedInputStream(), stdout);

    assertEquals(modes + "a" + off + modes + "b" + off, stdout.toString(StandardCharsets.UTF_8));
  }

  @Test
  void aHostsRefusalIsNarratedAsItsReaderTypesTheFix() throws Exception {
    var frames = new ByteArrayOutputStream();
    var sink = java.nio.channels.Channels.newChannel(frames);
    PtyWire.write(
        sink,
        new PtyMessage.Err("Room lounge is gone.", Remedy.of("Run '", Remedy.sail("sync"), "'.")));
    PtyWire.write(sink, new PtyMessage.SessionEnded("exited(0)"));
    var stdout = new ByteArrayOutputStream();

    AttachLoop.run(
        new ScriptedChannel(frames.toByteArray()),
        new PipedInputStream(),
        stdout,
        AttachLoop.Resizes.NONE,
        OperatorCommand.SUDO);

    assertTrue(
        stdout
            .toString(StandardCharsets.UTF_8)
            .contains("[sail: Room lounge is gone. Run 'sudo sail sync'.]"),
        stdout.toString(StandardCharsets.UTF_8));
  }

  /** A host that has already said everything it will: the frames, then end of stream. */
  private static final class ScriptedChannel implements java.nio.channels.ByteChannel {
    private final java.nio.ByteBuffer script;

    ScriptedChannel(byte[] frames) {
      this.script = java.nio.ByteBuffer.wrap(frames);
    }

    @Override
    public int read(java.nio.ByteBuffer dst) {
      if (!script.hasRemaining()) {
        return -1;
      }
      var n = Math.min(dst.remaining(), script.remaining());
      dst.put(script.slice(script.position(), n));
      script.position(script.position() + n);
      return n;
    }

    @Override
    public int write(java.nio.ByteBuffer src) {
      var n = src.remaining();
      src.position(src.limit());
      return n;
    }

    @Override
    public boolean isOpen() {
      return true;
    }

    @Override
    public void close() {}
  }

  @Test
  void theDetachKeyLeavesTheSessionAliveForTheNextClient() throws Exception {
    try (var host =
        new PtySessionHost(
            dir.resolve("h.sock"),
            dir.resolve("s"),
            64 * 1024,
            token -> new PtyIdentity.Person(new Actor("uday", Role.ADMIN, Actor.Lane.API)),
            PtyAdmissions.NONE,
            PtyEvents.NONE,
            "0.0.0-test")) {
      host.start();
      try (var client = SessionClient.connect(dir.resolve("h.sock"))) {
        client.create("s1", List.of("sh", "-c", "read a; echo after:$a"), "/tmp", "", "", 80, 24);
        var channel = client.attach("s1", true);

        var stdinFeed = new PipedOutputStream();
        var stdin = new PipedInputStream(stdinFeed);
        stdinFeed.write(new byte[] {AttachLoop.DETACH_KEY});
        stdinFeed.flush();

        var reason = AttachLoop.run(channel, stdin, new ByteArrayOutputStream());
        assertNull(reason, "a detach is not an ending");
      }
      try (var again = SessionClient.connect(dir.resolve("h.sock"))) {
        assertTrue(again.list().getFirst().live(), "the session outlived its client");
      }
    }
  }

  @Test
  void aTerminalResizeReachesTheRemotePty() throws Exception {
    try (var host =
        new PtySessionHost(
            dir.resolve("h.sock"),
            dir.resolve("s"),
            64 * 1024,
            token -> new PtyIdentity.Person(new Actor("uday", Role.ADMIN, Actor.Lane.API)),
            PtyAdmissions.NONE,
            PtyEvents.NONE,
            "0.0.0-test")) {
      host.start();
      try (var client = SessionClient.connect(dir.resolve("h.sock"))) {
        client.create(
            "s1",
            List.of("sh", "-c", "trap 'stty size; exit 0' WINCH; echo ready; read a"),
            "/tmp",
            "",
            "",
            80,
            24);
        var channel = client.attach("s1", true);

        var ready = new CountDownLatch(1);
        var stdout =
            new ByteArrayOutputStream() {
              @Override
              public synchronized void write(byte[] b, int off, int len) {
                super.write(b, off, len);
                if (toString(StandardCharsets.UTF_8).contains("ready")) {
                  ready.countDown();
                }
              }
            };
        var fired = new AtomicBoolean();
        AttachLoop.Resizes resizes =
            () -> {
              if (!fired.compareAndSet(false, true)) {
                return null;
              }
              ready.await();
              return new int[] {100, 40};
            };

        var stdin = new PipedInputStream(new PipedOutputStream());
        var reason = AttachLoop.run(channel, stdin, stdout, resizes, OperatorCommand.PLAIN);

        assertEquals("exited(0)", reason);
        assertTrue(
            stdout.toString(StandardCharsets.UTF_8).contains("40 100"),
            "the child's SIGWINCH trap saw the forwarded 100x40 geometry: "
                + stdout.toString(StandardCharsets.UTF_8));
      }
    }
  }

  @Test
  void aRefusedInputIsNarratedInsteadOfSilentlyDropped() throws Exception {
    try (var host =
        new PtySessionHost(
            dir.resolve("h.sock"),
            dir.resolve("s"),
            64 * 1024,
            token -> new PtyIdentity.Person(new Actor("uday", Role.ADMIN, Actor.Lane.API)),
            PtyAdmissions.NONE,
            PtyEvents.NONE,
            "0.0.0-test")) {
      host.start();
      try (var client = SessionClient.connect(dir.resolve("h.sock"))) {
        client.create("s1", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24);
        var channel = client.attach("s1", false);

        var refused = new CountDownLatch(1);
        var stdout =
            new ByteArrayOutputStream() {
              @Override
              public synchronized void write(byte[] b, int off, int len) {
                super.write(b, off, len);
                if (toString(StandardCharsets.UTF_8).contains("You do not hold the write token")) {
                  refused.countDown();
                }
              }
            };
        var stdinFeed = new PipedOutputStream();
        var stdin = new PipedInputStream(stdinFeed);
        var loop =
            Thread.ofVirtual()
                .start(
                    () -> {
                      try {
                        AttachLoop.run(channel, stdin, stdout);
                      } catch (java.io.IOException e) {
                        throw new java.io.UncheckedIOException(e);
                      }
                    });
        stdinFeed.write("x".getBytes(StandardCharsets.UTF_8));
        stdinFeed.flush();

        assertTrue(
            refused.await(10, TimeUnit.SECONDS),
            "the host's Err reaches the operator's screen: " + stdout);
        assertTrue(
            stdout.toString(StandardCharsets.UTF_8).contains("You do not hold the write token"),
            stdout.toString(StandardCharsets.UTF_8));

        stdinFeed.write(new byte[] {AttachLoop.DETACH_KEY});
        stdinFeed.flush();
        loop.join();
      }
    }
  }

  @Test
  void unknownHostFrameTypesAreIgnoredWithoutDroppingTheAttachedStream() throws Exception {
    var frames = new ByteArrayOutputStream();
    var sink = java.nio.channels.Channels.newChannel(frames);
    sink.write(java.nio.ByteBuffer.allocate(5).putInt(1).put((byte) 200).flip());
    PtyWire.write(sink, new PtyMessage.Output(-1, "hello".getBytes(StandardCharsets.UTF_8)));
    sink.write(
        java.nio.ByteBuffer.allocate(7).putInt(3).put((byte) 201).putShort((short) 42).flip());
    PtyWire.write(sink, new PtyMessage.SessionEnded("exited(0)"));
    var stdout = new ByteArrayOutputStream();

    var reason =
        AttachLoop.run(new ScriptedChannel(frames.toByteArray()), new PipedInputStream(), stdout);

    assertEquals("exited(0)", reason);
    assertTrue(stdout.toString(StandardCharsets.UTF_8).contains("hello"));
  }
}
