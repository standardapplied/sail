/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.api.ComputerMaker;
import ai.singlr.sail.api.SessionYield;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.pty.PtySessionHost;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.util.HashMap;
import java.util.Map;

/**
 * The production {@link SessionYield}: the box's own sail process speaks to its pty session host as
 * the host's dispatch authority — the credential the host minted at start, owner-only beside the
 * socket. No socket means no host and therefore no sessions: nothing to end, not an error.
 */
final class PtyHostYield implements SessionYield {

  private final Path socket;

  PtyHostYield() {
    this(SailPaths.ptySocketPath());
  }

  PtyHostYield(Path socket) {
    this.socket = socket;
  }

  @Override
  public void endIn(String project, String workspace, Ending ending) throws IOException {
    if (!Files.exists(socket)) {
      return;
    }
    try (var client = SessionClient.connect(socket, dispatchCredential(socket))) {
      client.yieldWorkspace(project, workspace, ending);
    }
  }

  @Override
  public Map<ComputerMaker.Place, Attendance> attendance() throws IOException {
    if (!Files.exists(socket)) {
      return Map.of();
    }
    try (var client = SessionClient.connect(socket, dispatchCredential(socket))) {
      var attendance = new HashMap<ComputerMaker.Place, Attendance>();
      for (var info : client.list()) {
        if (info.live()) {
          attendance.merge(
              new ComputerMaker.Place(info.project(), info.workspace()),
              new Attendance(1, info.attached()),
              (was, more) ->
                  new Attendance(was.live() + more.live(), was.attached() + more.attached()));
        }
      }
      return Map.copyOf(attendance);
    }
  }

  /**
   * The dispatch credential of the session host at {@code socket}, which admits it to every
   * session.
   */
  static String dispatchCredential(Path socket) throws IOException {
    var path = PtySessionHost.dispatchCredentialOf(socket);
    try {
      return Files.readString(path).strip();
    } catch (NoSuchFileException missing) {
      throw new IOException(
          "The session host at "
              + socket
              + " minted no dispatch credential ("
              + path
              + "); restart the sail-pty-host service on this sail version.",
          missing);
    }
  }
}
