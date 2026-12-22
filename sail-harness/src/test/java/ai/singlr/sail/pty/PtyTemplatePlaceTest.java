/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.StandardProtocolFamily;
import java.net.UnixDomainSocketAddress;
import java.nio.channels.SocketChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;
import org.junit.jupiter.api.io.TempDir;

/**
 * The template's place at the terminal host (V5 rule 27): a session in {@code -tmpl} of a project
 * is decided by the workspace door, asked with that place, at a ticket, at a create and at every
 * attach, and runs in the project's template instance. The door here admits the one person the test
 * names as the template's editor, as the runner's admits the editor of its open edit.
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS, threadMode = Timeout.ThreadMode.SEPARATE_THREAD)
class PtyTemplatePlaceTest {

  private static final String NOT_THE_EDITOR =
      "Only the person editing acme's template opens its terminal.";

  @TempDir Path dir;

  private PtySessionHost host;

  /** Each question the workspace door was asked, as {@code project/workspace person}. */
  private final List<String> asked = new CopyOnWriteArrayList<>();

  private volatile String editor = "root";

  /** Whether the door cannot say, once a session runs, whether it is its opener's still. */
  private volatile boolean doorDown;

  /** How many times the door was asked whether a session that runs is its person's still. */
  private final AtomicInteger entries = new AtomicInteger();

  /** Run once the door let a session's opener in, before the session is started. */
  private volatile Runnable afterEnter = () -> {};

  private final PtyIdentity.Resolver resolver =
      token ->
          switch (token) {
            case "", "tok-root" ->
                new PtyIdentity.Person(new Actor("root", Role.ADMIN, Actor.Lane.API));
            case "tok-erin" ->
                new PtyIdentity.Person(new Actor("erin", Role.ADMIN, Actor.Lane.API));
            default -> throw new IOException("Session token is not valid or has expired.");
          };

  private final PtyIdentity.Holders holders =
      hash -> {
        for (var token : List.of("tok-root", "tok-erin")) {
          if (Secrets.hash(token).equals(hash)) {
            return resolver.resolve(token);
          }
        }
        throw new IOException("The credential is not valid or has expired.");
      };

  private final PtyAdmission admission =
      new PtyAdmission() {
        @Override
        public void box(PtyIdentity.Person who) throws IOException {
          throw new IOException("This box is nobody's here.");
        }

        @Override
        public void project(String project, PtyIdentity.Person who) {}

        @Override
        public void room(String room, String project, PtyIdentity.Person who) throws IOException {
          throw new IOException("Room '" + room + "' was not found.");
        }

        @Override
        public void workspace(String project, String workspace, PtyIdentity.Person who)
            throws IOException {
          asked.add(project + "/" + workspace + " " + who.fde());
          if (!who.fde().equals(editor)) {
            throw Remedied.io(NOT_THE_EDITOR, Remedy.NONE);
          }
        }

        @Override
        public void enter(String project, String workspace, PtyIdentity.Person who)
            throws IOException {
          workspace(project, workspace, who);
          afterEnter.run();
        }

        @Override
        public void entered(String project, String workspace, PtyIdentity.Person who)
            throws IOException {
          entries.incrementAndGet();
          if (doorDown) {
            throw new IllegalStateException("the store is down");
          }
          if (!who.fde().equals(editor)) {
            throw Remedied.io(NOT_THE_EDITOR, Remedy.NONE);
          }
        }

        @Override
        public void typing(String project, String workspace, PtyIdentity.Person who)
            throws IOException {
          entered(project, workspace, who);
        }
      };

  @AfterEach
  void closeHost() {
    host.close();
  }

  private void startHost() throws IOException {
    host =
        new PtySessionHost(
            dir.resolve("host.sock"),
            dir.resolve("sessions"),
            64 * 1024,
            resolver,
            admission,
            PtyEvents.NONE,
            "0.0.0-test",
            new PtySessionHost.Handoff(
                SdNotify.NONE,
                Map.of(),
                exit -> PtyChildShimTest.shim(exit, "sh", "-c", "echo \"in $3\"; read a", "--")),
            PtySessionHost.Network.listening(
                new InetSocketAddress(InetAddress.getLoopbackAddress(), 0),
                System::nanoTime,
                holders));
    host.start();
  }

  @Test
  void aTicketToOpenInTheTemplateIsDecidedByTheWorkspaceDoorAskedWithTheTemplatesPlace()
      throws IOException {
    startHost();

    var editors = askTicket("tok-root", PtyMessage.TicketAction.OPEN, "acme", "-tmpl");
    var another = askTicket("tok-erin", PtyMessage.TicketAction.OPEN, "acme", "-tmpl");

    assertInstanceOf(PtyMessage.Ticket.class, editors);
    assertEquals("forbidden " + NOT_THE_EDITOR, said(another));
    assertEquals(List.of("acme/-tmpl root", "acme/-tmpl erin"), asked);
  }

  @Test
  void aCreateInTheTemplatesPlaceIsAdmittedByThatDoorAndRunsInTheTemplatesInstance()
      throws IOException {
    startHost();

    try (var root = connect("tok-root")) {
      PtyWire.write(root, create("edit", "-tmpl"));
      assertInstanceOf(PtyMessage.Ok.class, readControl(root));
      PtyWire.write(root, new PtyMessage.Attach("edit", false));

      assertEquals("in acme--tmpl", lineOf(root));
    }
    assertEquals(List.of("acme/-tmpl root", "acme/-tmpl root", "acme/-tmpl root"), asked);
    try (var erin = connect("tok-erin")) {
      PtyWire.write(erin, create("hers", "-tmpl"));
      assertEquals(NOT_THE_EDITOR, ((PtyMessage.Err) readControl(erin)).message());
    }
  }

  /**
   * A take-over: the session its first editor opened is theirs to attach no more once the door
   * admits another, by the socket and by a ticket alike.
   */
  @Test
  void anAttachByTheOneWhoOpenedItIsRefusedOnceTheDoorNoLongerAdmitsThem() throws IOException {
    startHost();
    try (var root = connect("tok-root")) {
      PtyWire.write(root, create("edit", "-tmpl"));
      assertInstanceOf(PtyMessage.Ok.class, readControl(root));
    }

    editor = "erin";

    try (var root = connect("tok-root")) {
      PtyWire.write(root, new PtyMessage.Attach("edit", false));
      assertEquals(
          "Session 'edit' is not yours to attach.", ((PtyMessage.Err) readControl(root)).message());
    }
    assertEquals(
        "not_found There is no session 'edit' on this box that you may attach.",
        said(askTicket("tok-root", PtyMessage.TicketAction.ATTACH, "edit", "")));
    assertEquals("acme/-tmpl root", asked.getLast());
  }

  /**
   * A take-over that lands between the door and the session's start: the door let root in, the edit
   * became erin's, and the session root asked for then started. Asked once more as it runs, the
   * door no longer admits root: the session is ended at once and root is refused, so nobody is left
   * with a session in an edit that is not theirs.
   */
  @Test
  void aSessionWhoseOpenerLostTheTemplateBetweenTheDoorAndItsStartIsEndedAndRefused()
      throws IOException {
    startHost();
    afterEnter = () -> editor = "erin";

    try (var root = connect("tok-root")) {
      PtyWire.write(root, create("edit", "-tmpl"));

      assertEquals(NOT_THE_EDITOR, ((PtyMessage.Err) readControl(root)).message());
    }
    assertEquals(0, host.sessionCount(), "the session it started is gone");
    assertEquals(List.of(), listedAsDispatch());
  }

  /**
   * V5 rule 27 on the sweep: a session that runs in a template is asked of the door again on each
   * sweep, as a files connection is. A door that cannot say leaves it to the next sweep; once the
   * door admits its person no more (removed from the channel, no longer an admin, the edit taken
   * over) the session ends, its attached client told why in the door's words.
   */
  @Test
  void aSessionInATemplateWhosePersonMayNoLongerTypeThereEndsAtTheNextSweep() throws IOException {
    startHost();
    try (var root = connect("tok-root")) {
      PtyWire.write(root, create("edit", "-tmpl"));
      assertInstanceOf(PtyMessage.Ok.class, readControl(root));
      PtyWire.write(root, new PtyMessage.Attach("edit", false));
      assertEquals("in acme--tmpl", lineOf(root));
      var started = entries.get();

      doorDown = true;
      DropBench.awaitSeen(
          () -> {
            host.sweep(System.nanoTime());
            return entries.get() > started;
          },
          "the door asked again on a sweep");
      doorDown = false;
      assertEquals(List.of(List.of("edit", "acme", "-tmpl", true, 1)), listedAsDispatch());

      editor = "erin";
      DropBench.awaitSeen(
          () -> {
            host.sweep(System.nanoTime());
            return !liveThere();
          },
          "the session ended");
      assertEquals("[sail: session ended \u2014 " + NOT_THE_EDITOR + "]", endingOf(root).strip());
    }
  }

  /**
   * A door that cannot say, once the session runs, whether it is its opener's still decides
   * nothing: the session it admitted a moment ago stays.
   */
  @Test
  void aSessionTheDoorCannotBeAskedOfAgainOnceItRunsIsLeft() throws IOException {
    startHost();
    doorDown = true;

    try (var root = connect("tok-root")) {
      PtyWire.write(root, create("edit", "-tmpl"));

      assertInstanceOf(PtyMessage.Ok.class, readControl(root));
    }
    assertEquals(List.of(List.of("edit", "acme", "-tmpl", true, 0)), listedAsDispatch());
  }

  /**
   * A session whose door could not say at its start is asked again by the sweep as any other is:
   * once the door says it is not its person's, it ends.
   */
  @Test
  void aSessionWhoseDoorCouldNotSayAtItsStartIsAskedAgainByTheSweep() throws IOException {
    startHost();
    doorDown = true;
    try (var root = connect("tok-root")) {
      PtyWire.write(root, create("edit", "-tmpl"));
      assertInstanceOf(PtyMessage.Ok.class, readControl(root));
    }
    doorDown = false;
    editor = "erin";

    DropBench.awaitSeen(
        () -> {
          host.sweep(System.nanoTime());
          return !liveThere();
        },
        "the session ended");
    assertEquals(List.of(List.of("edit", "acme", "-tmpl", false, 0)), listedAsDispatch());
  }

  /**
   * What an edit left alone is measured by (V5 rule 18): this box's own process, as the host's
   * dispatch authority, reads who is at the sessions in a template. A session whose client closed
   * its window runs on, live, with nobody attached to it.
   */
  @Test
  void theDispatchAuthorityReadsWhoIsAttachedToTheSessionsInATemplate() throws IOException {
    startHost();

    try (var root = connect("tok-root")) {
      PtyWire.write(root, create("edit", "-tmpl"));
      assertInstanceOf(PtyMessage.Ok.class, readControl(root));
      assertEquals(List.of(List.of("edit", "acme", "-tmpl", true, 0)), listedAsDispatch());
      PtyWire.write(root, new PtyMessage.Attach("edit", false));
      assertEquals("in acme--tmpl", lineOf(root));

      assertEquals(List.of(List.of("edit", "acme", "-tmpl", true, 1)), listedAsDispatch());
    }
    DropBench.awaitSeen(() -> host.attached() == 0, "the client's detach");

    assertEquals(
        List.of(List.of("edit", "acme", "-tmpl", true, 0)),
        listedAsDispatch(),
        "its shell runs on, and nobody is at it");
  }

  @Test
  void aFilesTicketForTheTemplatesPlaceIsRefusedAsInvalidAndTheDoorIsNotAsked() throws IOException {
    startHost();

    assertEquals(
        "invalid Invalid workspace name: '-tmpl'. Must match [a-z0-9][a-z0-9-]*, as a project name"
            + " does.",
        said(askTicket("tok-root", PtyMessage.TicketAction.FILES, "acme", "-tmpl")));
    assertEquals(List.of(), asked);
  }

  @Test
  void aPlaceThatIsNeitherAWorkspacesNameNorTheTemplatesIsStillRefused() throws IOException {
    startHost();
    var invalid =
        "Invalid workspace name: '-x'. Must match [a-z0-9][a-z0-9-]*, as a project name does.";

    assertEquals(
        "invalid " + invalid,
        said(askTicket("tok-root", PtyMessage.TicketAction.OPEN, "acme", "-x")));
    try (var root = connect("tok-root")) {
      PtyWire.write(root, create("edit", "-x"));
      assertEquals(invalid, ((PtyMessage.Err) readControl(root)).message());
    }
    assertEquals(List.of(), asked);
  }

  private static PtyMessage.Create create(String session, String place) {
    return new PtyMessage.Create(session, List.of("sh"), "/tmp", "acme", "", 80, 24, place);
  }

  private SocketChannel connect(String token) throws IOException {
    var channel = SocketChannel.open(StandardProtocolFamily.UNIX);
    try {
      channel.connect(UnixDomainSocketAddress.of(dir.resolve("host.sock")));
      PtyWire.handshake(channel, channel);
      PtyWire.write(channel, new PtyMessage.Hello(token));
      assertEquals(
          new PtyMessage.Welcome(host.bootId(), PtyMessage.Welcome.HOST_READS),
          PtyWire.read(channel));
      return channel;
    } catch (IOException | RuntimeException | AssertionError refused) {
      channel.close();
      throw refused;
    }
  }

  /** What the host answers a ticket for the holder of {@code credential}, asked as the box. */
  private PtyMessage askTicket(
      String credential, PtyMessage.TicketAction action, String target, String workspace)
      throws IOException {
    try (var channel = connect("")) {
      PtyWire.write(channel, new PtyMessage.IssueTicket(action, target, credential, workspace));
      return PtyWire.read(channel);
    }
  }

  /**
   * Every session the host holds, as its dispatch authority lists them: name, project, place,
   * whether it lives and how many clients are attached.
   */
  private List<List<Object>> listedAsDispatch() throws IOException {
    var credential =
        Files.readString(PtySessionHost.dispatchCredentialOf(dir.resolve("host.sock"))).strip();
    try (var dispatch = connect(credential)) {
      PtyWire.write(dispatch, new PtyMessage.ListSessions("", PtyMessage.PAGE_LIMIT));
      var listed = (PtyMessage.Sessions) PtyWire.read(dispatch);
      return listed.sessions().stream()
          .map(
              info ->
                  List.<Object>of(
                      info.name(), info.project(), info.workspace(), info.live(), info.attached()))
          .toList();
    }
  }

  /** Whether any session in the template lives, as the dispatch authority lists them. */
  private boolean liveThere() {
    try {
      return listedAsDispatch().stream().anyMatch(session -> session.get(3).equals(true));
    } catch (IOException unlisted) {
      throw new UncheckedIOException(unlisted);
    }
  }

  /** What the attached session printed from now until it ended. */
  private static String endingOf(SocketChannel channel) throws IOException {
    var seen = new StringBuilder();
    for (var message = PtyWire.read(channel);
        !(message instanceof PtyMessage.SessionEnded);
        message = PtyWire.read(channel)) {
      if (message instanceof PtyMessage.Output(var seq, var bytes)) {
        seen.append(new String(bytes, StandardCharsets.UTF_8));
      }
    }
    return seen.toString();
  }

  private static String said(PtyMessage answer) {
    var refused = (PtyMessage.TicketRefused) answer;
    return refused.kind().wire() + " " + Remedied.message(refused.reason(), refused.remedy());
  }

  private static PtyMessage readControl(SocketChannel channel) throws IOException {
    while (true) {
      var message = PtyWire.read(channel);
      if (message instanceof PtyMessage.Ok || message instanceof PtyMessage.Err) {
        return message;
      }
    }
  }

  /** The first line the attached session printed. */
  private static String lineOf(SocketChannel channel) throws IOException {
    var seen = new StringBuilder();
    while (seen.indexOf("\n") < 0) {
      var message = PtyWire.read(channel);
      if (message instanceof PtyMessage.Output(var seq, var bytes)) {
        seen.append(new String(bytes, StandardCharsets.UTF_8));
      }
      if (message instanceof PtyMessage.SessionEnded) {
        throw new AssertionError("the session ended before it printed a line: " + seen);
      }
    }
    return seen.substring(0, seen.indexOf("\n")).strip();
  }
}
