/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.engine.OperatorCommand;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtyWire;
import ai.singlr.sail.pty.TermModes;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.channels.ByteChannel;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.atomic.AtomicLong;

/**
 * The interactive half of {@code sail session attach}, free of terminal-mode side effects so it is
 * testable with plain streams: pumps stdin to {@code Input} frames (detaching on Ctrl-]), renders
 * {@code Output} bytes to stdout, narrates flow control, the write token's holder, a replay that
 * starts mid-sequence, and the host's refusals inline (a rejected keystroke is never silently
 * lost). Returns the ending reason, or null when the operator detached and the session lives on.
 *
 * <p>The person's own terminal is shown the program's modes as it sets them (bracketed paste, its
 * Kitty keyboard flags, the mouse, the alternate screen), and a replay restores them from a fresh
 * terminal's ({@link TermModes}): before each replay, and on the way out however the loop ends, it
 * is sent the bytes that take them off again, so an attach never stacks Kitty flags on an earlier
 * one and the shell it returns to types as it did before.
 */
public final class AttachLoop {

  public static final int DETACH_KEY = 0x1D;

  /**
   * A source of terminal-size changes to forward to the remote pty. {@link #next()} blocks until
   * the next size, returning {@code {cols, rows}}, or {@code null} once there are no more — so the
   * loop's resize thread ends cleanly. {@link #NONE} never resizes, for callers with no live
   * terminal.
   */
  @FunctionalInterface
  public interface Resizes {
    int[] next() throws InterruptedException;

    Resizes NONE = () -> null;
  }

  private AttachLoop() {}

  /**
   * {@link #run(ByteChannel, InputStream, OutputStream, Resizes, OperatorCommand)} for a caller
   * with no terminal to resize, whose refusals read plain.
   */
  public static String run(ByteChannel channel, InputStream stdin, OutputStream stdout)
      throws IOException {
    return run(channel, stdin, stdout, Resizes.NONE, OperatorCommand.PLAIN);
  }

  /**
   * Attaches until detach or the session's end; each host refusal is narrated as {@code reader}
   * reads it.
   */
  public static String run(
      ByteChannel channel,
      InputStream stdin,
      OutputStream stdout,
      Resizes resizes,
      OperatorCommand reader)
      throws IOException {
    var seq = new AtomicLong();
    var writeLock = new Object();
    var pump =
        Thread.ofVirtual()
            .start(
                () -> {
                  var buf = new byte[4096];
                  try {
                    while (true) {
                      var n = stdin.read(buf);
                      if (n < 0) {
                        return;
                      }
                      for (var i = 0; i < n; i++) {
                        if ((buf[i] & 0xFF) == DETACH_KEY) {
                          synchronized (writeLock) {
                            PtyWire.write(channel, new PtyMessage.Detach());
                          }
                          return;
                        }
                      }
                      var chunk = new byte[n];
                      System.arraycopy(buf, 0, chunk, 0, n);
                      synchronized (writeLock) {
                        PtyWire.write(channel, new PtyMessage.Input(seq.incrementAndGet(), chunk));
                      }
                    }
                  } catch (IOException ignored) {
                    var unused = ignored;
                  }
                });
    var resizer =
        Thread.ofVirtual()
            .start(
                () -> {
                  try {
                    int[] size;
                    while ((size = resizes.next()) != null) {
                      synchronized (writeLock) {
                        PtyWire.write(channel, new PtyMessage.Resize(size[0], size[1]));
                      }
                    }
                  } catch (InterruptedException | IOException ignored) {
                    var unused = ignored;
                  }
                });
    var shown = new TermModes(0);
    var fed = 0L;
    try {
      while (true) {
        var message = PtyWire.readKnown(channel);
        switch (message) {
          case PtyMessage.Output(var inputSeq, var bytes) -> {
            stdout.write(bytes);
            stdout.flush();
            shown.feed(fed, bytes, bytes.length);
            fed += bytes.length;
          }
          case PtyMessage.SessionEnded(var reason) -> {
            return reason;
          }
          case PtyMessage.Ok ok -> {
            return null;
          }
          case PtyMessage.Paused paused -> narrate(stdout, "output paused — falling behind");
          case PtyMessage.Continued resumed -> narrate(stdout, "output resumed");
          case PtyMessage.WriterChanged(var fde, var yours) ->
              narrate(
                  stdout,
                  yours
                      ? "you hold the write token"
                      : fde.isBlank()
                          ? "nobody holds the write token"
                          : fde + " holds the write token");
          case PtyMessage.ReplayBegin(var safe, var resumed, _) -> {
            if (!resumed) {
              stdout.write(shown.leave());
              stdout.flush();
              shown = new TermModes(0);
              fed = 0;
            }
            if (!safe) {
              narrate(
                  stdout, "history resumes mid-sequence; the screen settles on the next redraw");
            }
          }
          case PtyMessage.Err(var reason, var remedy, _) ->
              narrate(stdout, Remedied.joined(reason, reader.render(remedy)));
          case PtyMessage.Cwd _ -> {}
          case PtyMessage.Program _ -> {}
          default -> {}
        }
      }
    } catch (java.io.EOFException ended) {
      return "connection closed";
    } finally {
      pump.interrupt();
      resizer.interrupt();
      stdout.write(shown.leave());
      stdout.flush();
    }
  }

  private static void narrate(OutputStream stdout, String line) throws IOException {
    stdout.write(("\r\n[sail: " + line + "]\r\n").getBytes(StandardCharsets.UTF_8));
    stdout.flush();
  }
}
