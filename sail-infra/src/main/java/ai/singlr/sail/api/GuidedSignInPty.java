/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtyWire;
import ai.singlr.sail.runner.RemoteTerminalRelay;
import ai.singlr.sail.runner.RunnerStreamMux;
import java.io.IOException;
import java.nio.channels.Channels;
import java.nio.channels.ReadableByteChannel;
import java.nio.channels.WritableByteChannel;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Transport seam connecting server-driven guided sign-in ({@link GuidedSignInManager}) to either
 * the local {@code sail-pty-host} Unix socket or a remote {@code cloud_incus} runner's embedded
 * {@code RunnerPtyHost} via {@link RemoteTerminalRelay}, speaking standard {@code SAILPT10} frames.
 */
@FunctionalInterface
public interface GuidedSignInPty {

  /** Authenticated raw {@code SAILPT10} byte stream positioned right before {@code Welcome}. */
  interface WireStream extends AutoCloseable {
    ReadableByteChannel in();

    WritableByteChannel out();

    @Override
    void close() throws IOException;
  }

  /** Live {@code sign_in} PTY session over {@code SAILPT10}. */
  interface Session extends AutoCloseable {
    PtyMessage read() throws IOException;

    void sendInput(long seq, byte[] data) throws IOException;

    void kill() throws IOException;

    @Override
    void close() throws IOException;
  }

  int PTY_COLS = 240;
  int PTY_ROWS = 30;

  Session open(
      ComputerDoors.SignInPlace target,
      String credential,
      String handle,
      String sessionName,
      String harness)
      throws IOException;

  /**
   * Default {@code SAILPT10} transport delegating local targets to {@link TerminalTickets} and
   * remote {@code cloud_incus} targets to {@link RemoteTerminalRelay}.
   */
  static GuidedSignInPty live(
      Optional<TerminalTickets> terminal, Optional<RemoteTerminalRelay> remoteTerminal) {
    Objects.requireNonNull(terminal, "terminal");
    Objects.requireNonNull(remoteTerminal, "remoteTerminal");
    return (target, credential, handle, sessionName, harness) -> {
      var stream = openWireStream(terminal, remoteTerminal, target, credential, handle);
      try {
        return SailPt10Session.createAndAttach(stream, target, sessionName, harness);
      } catch (IOException | RuntimeException failed) {
        stream.close();
        throw failed;
      }
    };
  }

  private static WireStream openWireStream(
      Optional<TerminalTickets> terminal,
      Optional<RemoteTerminalRelay> remoteTerminal,
      ComputerDoors.SignInPlace target,
      String credential,
      String handle)
      throws IOException {
    if (target.runnerId() != null) {
      var relay =
          remoteTerminal.orElseThrow(
              () ->
                  new IOException(
                      "This runner offers no remote terminal relay for guided sign-in."));
      var mux =
          relay.openDirectStream(
              target.runnerId(), handle, "open", target.project(), target.workspace(), "");
      return wrapMultiplexed(mux);
    }
    var door =
        terminal.orElseThrow(
            () -> new IOException("This server offers no terminal host for guided sign-in."));
    return door.openSignInStream(credential);
  }

  private static WireStream wrapMultiplexed(RunnerStreamMux.MultiplexedStream mux) {
    var in = Channels.newChannel(mux.inputStream());
    var out = Channels.newChannel(mux.outputStream());
    return new WireStream() {
      @Override
      public ReadableByteChannel in() {
        return in;
      }

      @Override
      public WritableByteChannel out() {
        return out;
      }

      @Override
      public void close() {
        mux.closeQuietly();
      }
    };
  }

  /** {@code SAILPT10} frame-level client for one server-driven {@code sign_in} session. */
  final class SailPt10Session implements Session {

    private final WireStream stream;
    private final String sessionName;
    private final Object writeLock = new Object();

    private SailPt10Session(WireStream stream, String sessionName) {
      this.stream = stream;
      this.sessionName = sessionName;
    }

    static SailPt10Session createAndAttach(
        WireStream stream, ComputerDoors.SignInPlace target, String sessionName, String harness)
        throws IOException {
      var in = stream.in();
      var out = stream.out();
      expectWelcome(PtyWire.read(in));
      PtyWire.write(
          out,
          new PtyMessage.Create(
              sessionName,
              List.of(),
              "",
              target.project(),
              "",
              PTY_COLS,
              PTY_ROWS,
              target.workspace(),
              PtyMessage.Agent.signIn(harness)));
      expectOk("create", PtyWire.read(in));
      PtyWire.write(out, new PtyMessage.Attach(sessionName, true));
      expectOk("attach", PtyWire.read(in));
      return new SailPt10Session(stream, sessionName);
    }

    private static void expectWelcome(PtyMessage reply) throws IOException {
      if (reply instanceof PtyMessage.Welcome) {
        return;
      }
      if (reply instanceof PtyMessage.Err(var reason, _, _)) {
        throw new IOException(reason);
      }
      throw new IOException(
          "Unexpected terminal host welcome: " + reply.getClass().getSimpleName());
    }

    private static void expectOk(String verb, PtyMessage reply) throws IOException {
      if (reply instanceof PtyMessage.Ok) {
        return;
      }
      if (reply instanceof PtyMessage.Err(var reason, _, _)) {
        throw new IOException(reason);
      }
      throw new IOException(
          "Unexpected terminal host reply to " + verb + ": " + reply.getClass().getSimpleName());
    }

    @Override
    public PtyMessage read() throws IOException {
      return PtyWire.readKnown(stream.in());
    }

    @Override
    public void sendInput(long seq, byte[] data) throws IOException {
      synchronized (writeLock) {
        PtyWire.write(stream.out(), new PtyMessage.Input(seq, data));
      }
    }

    @Override
    public void kill() throws IOException {
      synchronized (writeLock) {
        PtyWire.write(stream.out(), new PtyMessage.Kill(sessionName));
      }
    }

    @Override
    public void close() throws IOException {
      stream.close();
    }
  }
}
