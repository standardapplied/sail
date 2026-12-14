/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.api.ComputerMaker;
import ai.singlr.sail.api.SessionYield;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.engine.FileMutex;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.pty.PtySessionHost;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * The production {@link SessionYield}: the box's own sail process speaks to its pty session host as
 * the host's dispatch authority — the credential the host minted at start, owner-only beside the
 * socket — and yields the named sessions one by one, whichever FDE opened them. No socket means no
 * host and therefore no sessions: nothing to end, not an error. A socket with no credential beside
 * it is a host too old to be told — that is an error, reported. Every name is attempted before any
 * failure is raised, so one refusal never leaves a later displaced session alive. The claim lock
 * lives beside the control-plane database, the one place every sail process on the box already
 * reaches.
 */
final class PtyHostYield implements SessionYield {

  private final Path socket;
  private final Path lockDir;

  PtyHostYield() {
    this(SailPaths.ptySocketPath());
  }

  PtyHostYield(Path socket) {
    this(socket, SailPaths.locksDir());
  }

  PtyHostYield(Path socket, Path lockDir) {
    this.socket = socket;
    this.lockDir = lockDir;
  }

  @Override
  public Hold lock(String project) throws IOException {
    return FileMutex.acquire(lockDir.resolve(project + ".lock"))::close;
  }

  @Override
  public void end(List<String> sessions, Ending ending) throws IOException {
    if (!Files.exists(socket)) {
      return;
    }
    var failures = Remedy.NONE;
    try (var client = SessionClient.connect(socket, dispatchCredential(socket))) {
      for (var name : sessions) {
        try {
          client.yieldSession(name, ending);
        } catch (IOException refused) {
          failures =
              failures.then(failures.isEmpty() ? "" : "; ", name + ": ", Remedied.whole(refused));
        }
      }
    }
    if (!failures.isEmpty()) {
      throw Remedied.io("", failures);
    }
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
  public boolean live(String session) throws IOException {
    if (!Files.exists(socket)) {
      return false;
    }
    try (var client = SessionClient.connect(socket, dispatchCredential(socket))) {
      return client.list().stream().anyMatch(info -> info.live() && session.equals(info.name()));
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
