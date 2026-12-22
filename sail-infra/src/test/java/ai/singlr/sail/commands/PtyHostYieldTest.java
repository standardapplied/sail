/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.api.ComputerMaker;
import ai.singlr.sail.api.SessionYield;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyAdmission;
import ai.singlr.sail.pty.PtyAdmissions;
import ai.singlr.sail.pty.PtyChildShim;
import ai.singlr.sail.pty.PtyEvents;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtySessionHost;
import ai.singlr.sail.pty.PtyWire;
import ai.singlr.sail.pty.SdNotify;
import java.io.IOException;
import java.net.StandardProtocolFamily;
import java.net.UnixDomainSocketAddress;
import java.nio.channels.SocketChannel;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

@EnabledOnOs(OS.LINUX)
@Timeout(value = 120, unit = TimeUnit.SECONDS, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
class PtyHostYieldTest {

  private static final PtyIdentity.Resolver RESOLVER =
      token ->
          switch (token) {
            case "" -> new PtyIdentity.Person(new Actor("box", Role.MEMBER, Actor.Lane.API));
            case "tok-mady" ->
                new PtyIdentity.Person(new Actor("mady", Role.MEMBER, Actor.Lane.API));
            default -> throw new IOException("Session token is not valid or has expired.");
          };

  @TempDir Path dir;

  /**
   * Who is at the sessions of each place: a session nobody is attached to is live and unattended,
   * an ended one is none, a place with no live session is not listed, and a host that is not there
   * has no session at all.
   */
  @Test
  void theSessionsOfAPlaceAreCountedLiveAndAttachedWhoeverOpenedThem() throws Exception {
    assertEquals(
        Map.of(),
        new PtyHostYield(dir.resolve("absent.sock")).attendance(),
        "no socket means no host and no sessions");

    try (var host =
        PtyHostCommand.startHost(
            dir.resolve("h.sock"),
            dir.resolve("s"),
            RESOLVER,
            PtyAdmissions.NONE,
            PtyEvents.NONE)) {
      var yield = new PtyHostYield(dir.resolve("h.sock"));
      try (var mady = SessionClient.connect(dir.resolve("h.sock"), "tok-mady")) {
        mady.create("left", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24);
        mady.create("also", List.of("sh", "-c", "read a"), "/tmp", "", "", 80, 24);
      }

      assertEquals(
          Map.of(new ComputerMaker.Place("", ""), new SessionYield.Attendance(2, 0)),
          yield.attendance(),
          "two live with no client at them, in no workspace, counted together");
    }
  }

  /**
   * I17: a live session whose only connected client is parked ({@code shown=false}) reports {@code
   * attached == 0} in {@link PtyHostYield#attendance()}, so idle-stop {@code Presence} does not
   * treat it as attended; unparking ({@code Presence(true)}) marks it attended until parked again.
   */
  @Test
  void aParkedOnlyAttachmentReportsZeroAttendanceUntilShown() throws Exception {
    var socket = dir.resolve("parked.sock");
    try (var host =
        PtyHostCommand.startHost(
            socket, dir.resolve("s"), RESOLVER, PtyAdmissions.NONE, PtyEvents.NONE)) {
      var yield = new PtyHostYield(socket);
      try (var mady = SessionClient.connect(socket, "tok-mady")) {
        mady.create("warm", List.of("sh", "-c", "printf READY; read a"), "/tmp", "", "", 80, 24);
      }

      try (var channel = SocketChannel.open(UnixDomainSocketAddress.of(socket))) {
        PtyWire.handshake(channel, channel);
        PtyWire.write(channel, new PtyMessage.Hello("tok-mady"));
        assertInstanceOf(PtyMessage.Welcome.class, PtyWire.read(channel));

        // Attach parked: live == 1, attached == 0 -> eligible for 2 h idle stop!
        PtyWire.write(
            channel,
            new PtyMessage.Attach(
                "warm", true, "pane-1", true, false, PtyMessage.Attach.NO_RESUME));
        assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
        while (!(PtyWire.read(channel) instanceof PtyMessage.WriterChanged)) {
          // drain attach prologue
        }
        assertEquals(
            Map.of(new ComputerMaker.Place("", ""), new SessionYield.Attendance(1, 0)),
            yield.attendance(),
            "parked-only attachment does not count as attended");

        // Show the pane -> live == 1, attached == 1 -> holds off idle stop!
        PtyWire.write(channel, new PtyMessage.Presence(true));
        while (!(PtyWire.read(channel) instanceof PtyMessage.WriterChanged)) {
          // wait until presence processed
        }
        assertEquals(
            Map.of(new ComputerMaker.Place("", ""), new SessionYield.Attendance(1, 1)),
            yield.attendance(),
            "shown attachment counts as attended");

        // Park again -> live == 1, attached == 0 -> eligible for idle stop again!
        PtyWire.write(channel, new PtyMessage.Presence(false));
        while (!(PtyWire.read(channel) instanceof PtyMessage.WriterChanged)) {
          // wait until presence processed
        }
        assertEquals(
            Map.of(new ComputerMaker.Place("", ""), new SessionYield.Attendance(1, 0)),
            yield.attendance(),
            "re-parked attachment stops counting as attended");
      }
    }
  }

  /**
   * I17: {@link PtyHostAccess#attachmentChanged} forwards to {@link
   * ai.singlr.sail.api.HostPty#notifyTerminalSessionsChanged} with the session's project,
   * workspace, and opener handle.
   */
  @Test
  void ptyHostAccessForwardsAttachmentChangedToHostPty() {
    var notified = new java.util.ArrayList<String>();
    var pty =
        (ai.singlr.sail.api.HostPty)
            java.lang.reflect.Proxy.newProxyInstance(
                ai.singlr.sail.api.HostPty.class.getClassLoader(),
                new Class<?>[] {ai.singlr.sail.api.HostPty.class},
                (proxy, method, args) -> {
                  if ("notifyTerminalSessionsChanged".equals(method.getName())) {
                    notified.add(args[0] + "/" + args[1] + "/" + args[2]);
                    return null;
                  }
                  throw new UnsupportedOperationException(method.getName());
                });
    var events = (PtyEvents) PtyHostAccessOver.over(pty);
    var origin =
        new ai.singlr.sail.pty.PtySession.Origin(
            "warm", "inst-1", "mady", "acme", "", List.of("bash"), "try");
    events.sessionStarted(origin);
    events.sessionAttached(origin, "mady");
    events.sessionEnded(origin, "exited(0)");
    events.attachmentChanged(origin);
    events.attachmentChanged(
        new ai.singlr.sail.pty.PtySession.Origin(
            "sign-in",
            "inst-2",
            "mady",
            "acme",
            "",
            List.of("claude"),
            "try",
            PtyMessage.Agent.signIn("claude-code")));
    assertEquals(List.of("acme/try/mady", "acme/try/mady"), notified);
  }

  /**
   * {@link PtyHostAccess#sessionEnded} captures per-person subscription auth on {@code sign_in}
   * session exit in a workspace, while ignoring templates and non-subscription sessions.
   */
  @Test
  void ptyHostAccessCapturesPersonAuthOnSignInSessionExit() throws Exception {
    var captured = new java.util.concurrent.CopyOnWriteArrayList<String>();
    var done = new java.util.concurrent.CountDownLatch(1);
    var pty =
        (ai.singlr.sail.api.HostPty)
            java.lang.reflect.Proxy.newProxyInstance(
                ai.singlr.sail.api.HostPty.class.getClassLoader(),
                new Class<?>[] {ai.singlr.sail.api.HostPty.class},
                (proxy, method, args) -> {
                  if ("captureSignInAuth".equals(method.getName())) {
                    captured.add(args[0] + ":" + args[1] + ":" + args[2] + ":" + args[3]);
                    return null;
                  }
                  if ("capturePersonAuth".equals(method.getName())) {
                    captured.add("async:" + args[0]);
                    done.countDown();
                    return null;
                  }
                  if ("notifyTerminalSessionsChanged".equals(method.getName())) {
                    return null;
                  }
                  throw new UnsupportedOperationException(method.getName());
                });
    var events = (PtyEvents) PtyHostAccessOver.over(pty);
    var shellOrigin =
        new ai.singlr.sail.pty.PtySession.Origin(
            "shell", "inst-1", "mady", "acme", "", List.of("bash"), "try");
    var tmplOrigin =
        new ai.singlr.sail.pty.PtySession.Origin(
            "tmpl-signin",
            "inst-2",
            "mady",
            "acme",
            "",
            List.of("claude"),
            PtyMessage.TEMPLATE_PLACE,
            PtyMessage.Agent.signIn("claude-code"));
    var signInOrigin =
        new ai.singlr.sail.pty.PtySession.Origin(
            "signin",
            "inst-3",
            "mady",
            "acme",
            "",
            List.of("claude"),
            "try",
            PtyMessage.Agent.signIn("claude-code"));
    var insideOrigin =
        new ai.singlr.sail.pty.PtySession.Origin(
            "agent",
            "inst-4",
            "mady",
            "acme",
            "",
            List.of("claude"),
            "try",
            new PtyMessage.Agent("claude-code", "default", true, false));

    events.beforeSessionEnded(shellOrigin, "exited(0)");
    events.sessionEnded(shellOrigin, "exited(0)");
    events.beforeSessionEnded(tmplOrigin, "exited(0)");
    events.sessionEnded(tmplOrigin, "exited(0)");
    // Non-zero exit (Ctrl-C / timeout / failure) must NOT trigger durable capture or signed_in.
    events.beforeSessionEnded(signInOrigin, "exited(130)");
    events.sessionEnded(signInOrigin, "exited(130)");
    assertEquals(List.of(), captured, "cancelled sign-in must not capture");

    events.beforeSessionEnded(signInOrigin, "exited(0)");
    events.sessionEnded(signInOrigin, "exited(0)");
    assertEquals(
        List.of("acme-try:mady:claude-code:exited(0)"),
        captured,
        "sign-in captured synchronously on exit 0");

    events.beforeSessionEnded(insideOrigin, "exited(0)");
    events.sessionEnded(insideOrigin, "exited(0)");
    assertTrue(done.await(5, java.util.concurrent.TimeUnit.SECONDS), "inside exit captured async");
    assertEquals(List.of("acme-try:mady:claude-code:exited(0)", "async:acme-try"), captured);
  }

  /**
   * What a stop or a forced delete of workspace {@code try} of acme ends is the live sessions in
   * that workspace alone: not one in acme's own container, in acme's other workspace, or in another
   * project's workspace of the same name. A missing host has nothing to end.
   */
  @Test
  void aWorkspacesEndIsTheLiveSessionsInThatWorkspaceAlone() throws Exception {
    assertDoesNotThrow(
        () ->
            new PtyHostYield(dir.resolve("absent.sock"))
                .endIn("acme", "try", new SessionYield.Ending("r", "")));
    var socket = dir.resolve("h.sock");
    try (var host =
        new PtySessionHost(
            socket,
            dir.resolve("s"),
            64 * 1024,
            RESOLVER,
            new PtyAdmission() {
              @Override
              public void box(PtyIdentity.Person who) {}

              @Override
              public void project(String project, PtyIdentity.Person who) {}

              @Override
              public void workspace(String project, String workspace, PtyIdentity.Person who) {}

              @Override
              public void room(String room, String project, PtyIdentity.Person who) {}
            },
            PtyEvents.NONE,
            "0.0.0-test",
            new PtySessionHost.Handoff(
                SdNotify.NONE,
                Map.of(),
                exit ->
                    Stream.concat(
                            PtyChildShim.onClassPath(exit).stream(),
                            Stream.of("sh", "-c", "read a", "--"))
                        .toList()),
            PtySessionHost.Network.NONE)) {
      host.start();
      create(socket, "in-try", "acme", "try");
      create(socket, "in-container", "acme", "");
      create(socket, "in-spare", "acme", "spare");
      create(socket, "beta-try", "beta", "try");

      new PtyHostYield(socket)
          .endIn(
              "acme",
              "try",
              new SessionYield.Ending(
                  "Workspace try of acme is being stopped by ada, which ends this terminal.",
                  "Workspace try of acme was stopped by ada."));

      try (var client = SessionClient.connect(socket, "")) {
        assertEquals(
            List.of(
                "beta-try live",
                "in-container live",
                "in-spare live",
                "in-try Workspace try of acme was stopped by ada."),
            client.list().stream()
                .map(info -> info.name() + " " + (info.live() ? "live" : info.endedReason()))
                .sorted()
                .toList());
      }
    }
  }

  /** Opens session {@code name} in workspace {@code workspace} of {@code project}, as the box. */
  private static void create(Path socket, String name, String project, String workspace)
      throws IOException {
    try (var channel = SocketChannel.open(StandardProtocolFamily.UNIX)) {
      channel.connect(UnixDomainSocketAddress.of(socket));
      PtyWire.handshake(channel, channel);
      PtyWire.write(channel, new PtyMessage.Hello(""));
      assertInstanceOf(PtyMessage.Welcome.class, PtyWire.read(channel));
      PtyWire.write(
          channel, new PtyMessage.Create(name, List.of(), "/tmp", project, "", 80, 24, workspace));
      assertInstanceOf(PtyMessage.Ok.class, PtyWire.read(channel));
    }
  }
}
