/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertInstanceOf;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Remedy;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.channels.Channels;
import java.nio.channels.Pipe;
import java.nio.channels.ReadableByteChannel;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

class PtyWireTest {

  private final List<Pipe> pipes = new ArrayList<>();

  @AfterEach
  void closePipes() throws IOException {
    for (var pipe : pipes) {
      pipe.source().close();
      pipe.sink().close();
    }
  }

  /** A pipe both of whose ends close once the test has run. */
  private Pipe pipe() throws IOException {
    var pipe = Pipe.open();
    pipes.add(pipe);
    return pipe;
  }

  private static PtyMessage roundTrip(PtyMessage message) throws IOException {
    var bytes = new java.io.ByteArrayOutputStream();
    PtyWire.write(java.nio.channels.Channels.newChannel(bytes), message);
    return PtyWire.read(
        java.nio.channels.Channels.newChannel(
            new java.io.ByteArrayInputStream(bytes.toByteArray())));
  }

  @Test
  void aRefusalKeepsItsReasonApartFromItsRemedyAndItsCommandsAsData() throws Exception {
    var refusal =
        new PtyMessage.Err(
            "This box has no FDE identity.",
            Remedy.of(
                "Set one with '",
                Remedy.sail("host config set sync-handle", "<handle>"),
                "' or run '",
                Remedy.program("ssh-keygen", "-R", "main"),
                "'."));
    var bytes = new java.io.ByteArrayOutputStream();
    PtyWire.write(java.nio.channels.Channels.newChannel(bytes), refusal);

    assertEquals(
        refusal,
        PtyWire.read(
            java.nio.channels.Channels.newChannel(
                new java.io.ByteArrayInputStream(bytes.toByteArray()))));
    var frame = ByteBuffer.wrap(bytes.toByteArray(), 5, bytes.size() - 5);
    var reason = new byte[frame.getInt()];
    frame.get(reason);
    assertEquals(
        "This box has no FDE identity.",
        new String(reason, StandardCharsets.UTF_8),
        "the reason names no command; the remedy follows as data");
    assertEquals(
        "This box has no FDE identity. Set one with 'sail host config set sync-handle <handle>'"
            + " or run 'ssh-keygen -R main'.",
        refusal.message());
  }

  @Test
  void aRefusalWithoutItsRemedyIsTruncatedNotReadAsWords() {
    assertThrows(PtyWire.Corrupt.class, () -> readPayload(err("No live session.")));
  }

  /**
   * Every frame type the wire knows, cut short at every length up to 64 bytes and filled with zero
   * or with every bit set, is read as a frame or refused as {@link PtyWire.Corrupt}: no decoder
   * lets an unchecked exception past the reader, whose callers end what they serve on an {@code
   * IOException} alone.
   */
  @Test
  void everyFrameCutShortOrFilledWithGarbageIsReadOrRefusedAsCorrupt() {
    for (var type = 0; type < 128; type++) {
      for (var length = 0; length <= 64; length++) {
        for (var fill : new byte[] {0, -1}) {
          var payload = ByteBuffer.allocate(1 + length).put((byte) type);
          while (payload.hasRemaining()) {
            payload.put(fill);
          }
          var described = "type " + type + ", " + length + " bytes of " + fill;
          try {
            readPayload(payload);
          } catch (PtyWire.Corrupt corrupt) {
            assertNotNull(corrupt.getMessage(), described);
          } catch (Exception other) {
            throw new AssertionError(described + " escaped the reader as " + other, other);
          }
        }
      }
    }
  }

  @Test
  void everyFrameOfASavesBytesSurvivesTheWireWithItsEdgeValues() throws Exception {
    var chunk = new byte[64 << 10];
    chunk[chunk.length - 1] = (byte) 255;
    var sha = new byte[32];
    sha[0] = 1;
    var sent = (PtyMessage.PutChunk) roundTrip(new PtyMessage.PutChunk(-1, Long.MAX_VALUE, chunk));
    assertEquals(-1, sent.id());
    assertEquals(Long.MAX_VALUE, sent.offset());
    assertArrayEquals(chunk, sent.bytes());
    var end = (PtyMessage.PutEnd) roundTrip(new PtyMessage.PutEnd(Integer.MAX_VALUE, sha));
    assertEquals(Integer.MAX_VALUE, end.id());
    assertArrayEquals(sha, end.sha256());
    assertEquals(new PtyMessage.PutCancel(3), roundTrip(new PtyMessage.PutCancel(3)));
    assertEquals(new PtyMessage.PutAck(3, 65536), roundTrip(new PtyMessage.PutAck(3, 65536)));
  }

  /**
   * The in-band terminal upload's own frames (begin 12, stored 36, refused 37) are no frames of the
   * wire: their numbers name nothing, whatever follows them.
   */
  @Test
  void theTerminalUploadsFramesAreNoLongerFramesOfTheWire() {
    for (var type : new byte[] {12, 36, 37}) {
      var frame = ByteBuffer.allocate(64).put(type).putInt(7).putInt(0).putLong(0);
      var refused = assertThrows(PtyWire.Corrupt.class, () -> readPayload(frame));
      assertTrue(refused.getMessage().contains(Byte.toString(type)), refused.getMessage());
    }
  }

  @Test
  void everyFilesFrameSurvivesTheWireWithItsEdgeValues() throws Exception {
    var path = "/home/dev/workspace/a\tb\nc é";
    assertEquals(new PtyMessage.FilesList(-1, path), roundTrip(new PtyMessage.FilesList(-1, path)));
    assertEquals(
        new PtyMessage.FilesStat(Integer.MAX_VALUE, path),
        roundTrip(new PtyMessage.FilesStat(Integer.MAX_VALUE, path)));
    assertEquals(
        new PtyMessage.FilesRead(3, path, Long.MAX_VALUE, 20L << 20),
        roundTrip(new PtyMessage.FilesRead(3, path, Long.MAX_VALUE, 20L << 20)));
    assertEquals(new PtyMessage.FilesCancel(3), roundTrip(new PtyMessage.FilesCancel(3)));
    var watch =
        new PtyMessage.FilesWatch(
            List.of(
                new PtyMessage.Watched("/home/dev/workspace", "51:9:4096:1.5:1.5"),
                new PtyMessage.Watched(path, "")));
    assertEquals(watch, roundTrip(watch));
    assertEquals(
        new PtyMessage.FilesWatch(List.of()), roundTrip(new PtyMessage.FilesWatch(List.of())));
    var entries = new java.util.ArrayList<PtyMessage.FileEntry>();
    for (var kind : PtyMessage.FileKind.values()) {
      entries.add(
          new PtyMessage.FileEntry(
              "n-" + kind, PtyMessage.FileKind.LINK, kind, Long.MAX_VALUE, -1_500_000_000L, 0777));
    }
    var listing = new PtyMessage.FilesListing(4, "51:9:4096:1.5:1.5", entries, true, false);
    assertEquals(listing, roundTrip(listing));
    var last = new PtyMessage.FilesListing(4, "v", List.of(), false, true);
    assertEquals(last, roundTrip(last));
    var entry =
        new PtyMessage.FilesEntry(
            5,
            new PtyMessage.FileEntry(
                "dev", PtyMessage.FileKind.FOLDER, PtyMessage.FileKind.NONE, 0, 0, 0755),
            "v");
    assertEquals(entry, roundTrip(entry));
    var bytes = new byte[PtyMessage.FILE_CHUNK];
    bytes[bytes.length - 1] = (byte) 255;
    var digest = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08";
    var data =
        (PtyMessage.FilesData)
            roundTrip(new PtyMessage.FilesData(6, "v", bytes, true, true, digest));
    assertTrue(data.whole(), "the last frame says the read was whole");
    assertEquals(digest, data.digest(), "the last frame carries the read's content digest");
    assertEquals(6, data.id());
    assertEquals("v", data.version());
    assertArrayEquals(bytes, data.bytes());
    assertTrue(data.eof());
    assertEquals(
        new PtyMessage.FilesChanged(List.of(path, "/home/dev")),
        roundTrip(new PtyMessage.FilesChanged(List.of(path, "/home/dev"))));
    assertInstanceOf(PtyMessage.FilesTick.class, roundTrip(new PtyMessage.FilesTick()));
    for (var kind : PtyMessage.FilesRefusal.values()) {
      assertEquals(
          new PtyMessage.FilesRefused(7, kind, "No file at x."),
          roundTrip(new PtyMessage.FilesRefused(7, kind, "No file at x.")));
    }
    assertEquals(
        new PtyMessage.YieldWorkspace("acme", "dock", "is being stopped", "was stopped"),
        roundTrip(
            new PtyMessage.YieldWorkspace("acme", "dock", "is being stopped", "was stopped")));
    assertEquals(
        new PtyMessage.IssueTicket(PtyMessage.TicketAction.FILES, "acme", "sail_x", "dock"),
        roundTrip(
            new PtyMessage.IssueTicket(PtyMessage.TicketAction.FILES, "acme", "sail_x", "dock")));
    var stopped =
        new PtyMessage.TicketRefused(PtyMessage.TicketRefusal.STOPPED, "dock is stopped.");
    assertEquals(stopped, roundTrip(stopped));
  }

  /** A repository's changes, and a diff, cross the wire with every state and their edge values. */
  @Test
  void theChangesAndADiffSurviveTheWire() throws Exception {
    var path = "/home/dev/workspace/a\tb\nc é";
    assertEquals(
        new PtyMessage.FilesChanges(Integer.MAX_VALUE),
        roundTrip(new PtyMessage.FilesChanges(Integer.MAX_VALUE)));
    var changes = new java.util.ArrayList<PtyMessage.Change>();
    for (var state : PtyMessage.ChangeState.values()) {
      changes.add(
          new PtyMessage.Change(
              path + state, state, state == PtyMessage.ChangeState.RENAMED ? path : ""));
    }
    var list =
        new PtyMessage.FilesChangeList(
            3,
            Long.MAX_VALUE,
            "/home/dev/workspace",
            "(detached)",
            "",
            changes,
            List.of("/home/dev/workspace/node_modules", path),
            true,
            true);
    assertEquals(list, roundTrip(list));
    var empty =
        new PtyMessage.FilesChangeList(
            4,
            0,
            "/home/dev/workspace/api",
            "main",
            "git could not read /home/dev/workspace/api: fatal: bad index",
            List.of(),
            List.of(),
            false,
            false);
    assertEquals(empty, roundTrip(empty));
    assertEquals(new PtyMessage.FilesDiff(5, path), roundTrip(new PtyMessage.FilesDiff(5, path)));
    var bytes = new byte[PtyMessage.FILE_CHUNK];
    bytes[0] = (byte) 0xff;
    var diff = (PtyMessage.FilesDiffData) roundTrip(new PtyMessage.FilesDiffData(6, bytes, true));
    assertEquals(6, diff.id());
    assertArrayEquals(bytes, diff.bytes());
    assertTrue(diff.eof());
    assertThrows(IOException.class, () -> PtyMessage.ChangeState.of("staged"));
    assertEquals(PtyMessage.ChangeState.UNTRACKED, PtyMessage.ChangeState.of("untracked"));
  }

  @Test
  void everyDropFrameRoundTripsWithItsFieldsInOrder() throws Exception {
    var begin =
        new PtyMessage.DropBegin(
            "/home/dev/workspace",
            "",
            3,
            12,
            List.of("report.pdf", FileNames.decode(new byte[] {'d', (byte) 0xff})));
    assertEquals(begin, roundTrip(begin));
    assertEquals(
        new PtyMessage.DropReady("ab12", 99), roundTrip(new PtyMessage.DropReady("ab12", 99)));
    var entry = new PtyMessage.DropEntry("docs/a b.txt", false, true, 1_700_000_000L, 12);
    assertEquals(entry, roundTrip(entry));
    var chunk = new byte[PtyMessage.DROP_CHUNK];
    chunk[chunk.length - 1] = 7;
    var bytes = (PtyMessage.DropBytes) roundTrip(new PtyMessage.DropBytes(true, chunk));
    assertTrue(bytes.deflated());
    assertArrayEquals(chunk, bytes.bytes());
    var digest = new byte[32];
    digest[0] = 1;
    assertArrayEquals(
        digest, ((PtyMessage.DropFileEnd) roundTrip(new PtyMessage.DropFileEnd(digest))).sha256());
    assertEquals(
        new PtyMessage.DropProgress(2, 1L << 33),
        roundTrip(new PtyMessage.DropProgress(2, 1L << 33)));
    assertEquals(new PtyMessage.DropEnd(), roundTrip(new PtyMessage.DropEnd()));
    assertEquals(
        new PtyMessage.DropLanded(List.of("report 2.pdf", "d")),
        roundTrip(new PtyMessage.DropLanded(List.of("report 2.pdf", "d"))));
    assertEquals(new PtyMessage.DropCancel(), roundTrip(new PtyMessage.DropCancel()));
    assertEquals(new PtyMessage.DropResume("ab12"), roundTrip(new PtyMessage.DropResume("ab12")));
    var inPlace =
        new PtyMessage.DropInPlace(
            PtyMessage.FilesRefusal.PARTLY, 3, List.of("a b.txt", "d 2"), "Only part of it.");
    assertEquals(inPlace, roundTrip(inPlace));
    var unflushed =
        new PtyMessage.DropInPlace(PtyMessage.FilesRefusal.UNFLUSHED, 1, List.of("a"), "Unsaved.");
    assertEquals(unflushed, roundTrip(unflushed));
    var unsure =
        new PtyMessage.DropInPlace(PtyMessage.FilesRefusal.UNSURE, 0, List.of(), "None known.");
    assertEquals(unsure, roundTrip(unsure));
    var most = Collections.nCopies(PtyMessage.DROP_NAMES, "n");
    var full = new PtyMessage.DropInPlace(PtyMessage.FilesRefusal.PARTLY, 5_000, most, "m");
    assertEquals(full, roundTrip(full));
    for (var corrupt :
        List.of(
            new PtyMessage.DropInPlace(PtyMessage.FilesRefusal.FAILED, 1, List.of("a"), "m"),
            new PtyMessage.DropInPlace(PtyMessage.FilesRefusal.PARTLY, 1, List.of("a", "b"), "m"),
            new PtyMessage.DropInPlace(
                PtyMessage.FilesRefusal.PARTLY,
                PtyMessage.DROP_NAMES + 1L,
                Collections.nCopies(PtyMessage.DROP_NAMES + 1, "n"),
                "m"))) {
      assertThrows(IOException.class, () -> roundTrip(corrupt), corrupt.toString());
    }
  }

  /**
   * Every frame that carries a request's id is classed: a request the client sends, or an answer
   * that says by its own type and flags whether it is the last, so a new frame with an id cannot be
   * added unclassed. An answer made of empty values is the last unless it is an acknowledgement or
   * a read's frame without its digest; a listing with more to come is not.
   */
  @Test
  void everyFrameWithAnIdIsARequestOrAnAnswerThatSaysWhetherItIsTheLast() throws Exception {
    var requests =
        java.util.Set.<Class<?>>of(
            PtyMessage.FilesList.class,
            PtyMessage.FilesStat.class,
            PtyMessage.FilesRead.class,
            PtyMessage.FilesCancel.class,
            PtyMessage.FilesWrite.class,
            PtyMessage.FilesCreate.class,
            PtyMessage.FilesMove.class,
            PtyMessage.FilesRemove.class,
            PtyMessage.PutChunk.class,
            PtyMessage.PutEnd.class,
            PtyMessage.PutCancel.class,
            PtyMessage.FilesChanges.class,
            PtyMessage.FilesDiff.class);
    var notLastWhenEmpty =
        java.util.Set.<Class<?>>of(
            PtyMessage.PutAck.class, PtyMessage.FilesData.class, PtyMessage.FilesDiffData.class);
    var answers = 0;
    for (var type : allFrames(PtyMessage.class)) {
      var components = type.getRecordComponents();
      var hasId = false;
      for (var component :
          components == null ? new java.lang.reflect.RecordComponent[0] : components) {
        var name = component.getName().toLowerCase(java.util.Locale.ROOT);
        var integral =
            List.<Class<?>>of(
                    int.class, long.class, short.class, byte.class, Integer.class, Long.class)
                .contains(component.getType());
        if (integral && (name.equals("id") || name.endsWith("id"))) {
          assertEquals(
              "id int",
              component.getName() + " " + component.getType().getName(),
              type.getSimpleName() + ": a request's id is always int id");
          hasId = true;
        }
      }
      if (!hasId) {
        continue;
      }
      if (!PtyMessage.Answer.class.isAssignableFrom(type)) {
        assertTrue(
            requests.contains(type), type.getSimpleName() + " is neither request nor answer");
        continue;
      }
      answers++;
      var empty = (PtyMessage.Answer) emptyOf(type);
      assertEquals(!notLastWhenEmpty.contains(type), empty.last(), type.getSimpleName());
    }
    assertEquals(10, answers, "every answer frame was walked");
    assertTrue(
        !new PtyMessage.FilesChangeList(1, 0, "/r", "b", "", List.of(), List.of(), false, true)
            .last());
    assertTrue(new PtyMessage.FilesDiffData(1, new byte[0], true).last());
    assertTrue(
        !new PtyMessage.FilesListing(1, "v", List.of(), true, false).last()
            && new PtyMessage.FilesListing(1, "v", List.of(), false, false).last());
    assertTrue(new PtyMessage.FilesData(1, "v", new byte[0], false, false, "d").last());
  }

  private static List<Class<?>> allFrames(Class<?> sealed) {
    var all = new java.util.ArrayList<Class<?>>();
    for (var type : sealed.getPermittedSubclasses()) {
      if (type.isSealed()) {
        all.addAll(allFrames(type));
      } else {
        all.add(type);
      }
    }
    return all;
  }

  /** A record of {@code type} made of empty values: zeros, falses, blanks, empty lists, nulls. */
  private static Object emptyOf(Class<?> type) throws Exception {
    var components = type.getRecordComponents();
    var types = new Class<?>[components.length];
    var values = new Object[components.length];
    for (var i = 0; i < components.length; i++) {
      var kind = components[i].getType();
      types[i] = kind;
      values[i] =
          kind == int.class
              ? 0
              : kind == long.class
                  ? 0L
                  : kind == boolean.class
                      ? false
                      : kind == String.class
                          ? ""
                          : kind == List.class
                              ? List.of()
                              : kind == byte[].class
                                  ? new byte[0]
                                  : kind.isEnum() ? kind.getEnumConstants()[0] : null;
    }
    return type.getDeclaredConstructor(types).newInstance(values);
  }

  /** m3: a name that is not UTF-8 crosses the wire as its bytes, in every files frame. */
  @Test
  void aNameThatIsNotUtf8CrossesTheWireAsItsBytes() throws Exception {
    var bad = FileNames.decode(new byte[] {'/', 'h', (byte) 0xff, 'n'});
    var entry =
        new PtyMessage.FileEntry(bad, PtyMessage.FileKind.FILE, PtyMessage.FileKind.NONE, 0, 0, 0);
    for (var message :
        List.<PtyMessage>of(
            new PtyMessage.FilesList(1, bad),
            new PtyMessage.FilesStat(1, bad),
            new PtyMessage.FilesRead(1, bad, 0, 1),
            new PtyMessage.FilesWatch(List.of(new PtyMessage.Watched(bad, "v"))),
            new PtyMessage.FilesListing(1, "v", List.of(entry), false, false),
            new PtyMessage.FilesEntry(1, entry, "v"),
            new PtyMessage.FilesChanged(List.of(bad)),
            new PtyMessage.FilesChangeList(1, 0, bad, bad, "", List.of(), List.of(), false, false),
            new PtyMessage.FilesChangeList(
                1,
                0,
                "/r",
                "b",
                "",
                List.of(new PtyMessage.Change(bad, PtyMessage.ChangeState.MODIFIED, "")),
                List.of(),
                false,
                false),
            new PtyMessage.FilesChangeList(
                1,
                0,
                "/r",
                "b",
                "",
                List.of(new PtyMessage.Change("/r/n", PtyMessage.ChangeState.RENAMED, bad)),
                List.of(),
                false,
                false),
            new PtyMessage.FilesChangeList(
                1, 0, "/r", "b", "", List.of(), List.of(bad), false, false),
            new PtyMessage.FilesDiff(1, bad))) {
      assertEquals(message, roundTrip(message), message.getClass().getSimpleName());
      var bytes = new java.io.ByteArrayOutputStream();
      PtyWire.write(Channels.newChannel(bytes), message);
      var wire = bytes.toByteArray();
      var found = false;
      for (var i = 0; i + 3 < wire.length; i++) {
        found |= wire[i] == '/' && wire[i + 1] == 'h' && wire[i + 2] == (byte) 0xff;
      }
      assertTrue(found, "the raw byte 0xff on the wire: " + message.getClass().getSimpleName());
    }
  }

  @Test
  void aFileKindAndAFilesRefusalAreOnesTheWireNamesOrRefused() {
    var kind = ByteBuffer.allocate(64);
    kind.putInt(1 + 4 + 4 + 1 + 4 + 4)
        .put((byte) 51)
        .putInt(1)
        .putInt(1)
        .put((byte) 'n')
        .putInt(4)
        .put("rude".getBytes(StandardCharsets.UTF_8))
        .flip();
    var refusedKind = assertThrows(IOException.class, () -> PtyWire.read(channelOf(kind)));
    assertEquals("Corrupt pty frame: a file of kind 'rude'.", refusedKind.getMessage());

    var refusal = ByteBuffer.allocate(64);
    refusal
        .putInt(1 + 4 + 4 + 4 + 4)
        .put((byte) 55)
        .putInt(3)
        .putInt(4)
        .put("rude".getBytes(StandardCharsets.UTF_8))
        .putInt(0)
        .flip();
    var refused = assertThrows(IOException.class, () -> PtyWire.read(channelOf(refusal)));
    assertEquals("Corrupt pty frame: a files refusal of kind 'rude'.", refused.getMessage());
    assertEquals("not_a_folder", PtyMessage.FilesRefusal.NOT_A_FOLDER.wire());
    assertEquals("", PtyMessage.FileKind.NONE.wire());
  }

  @Test
  void aRefusalWhoseRemedyIsCorruptIsRefusedLoudly() {
    var unknownKind = err("m").putInt(1).put((byte) 7);
    var unknownRunner =
        err("m")
            .putInt(1)
            .put((byte) 1)
            .putInt(1)
            .put((byte) 'X')
            .putInt(1)
            .put((byte) 'v')
            .putInt(0);

    for (var payload : List.of(unknownKind, unknownRunner)) {
      var refused = assertThrows(IOException.class, () -> readPayload(payload));
      assertTrue(
          refused.getMessage().startsWith("Corrupt pty frame: a refusal"), refused.getMessage());
    }
  }

  private static ByteBuffer err(String message) {
    var text = message.getBytes(StandardCharsets.UTF_8);
    return ByteBuffer.allocate(64).put((byte) 31).putInt(text.length).put(text);
  }

  private static PtyMessage readPayload(ByteBuffer payload) throws IOException {
    var body = new byte[payload.flip().remaining()];
    payload.get(body);
    var frame = ByteBuffer.allocate(4 + body.length).putInt(body.length).put(body).array();
    return PtyWire.read(
        java.nio.channels.Channels.newChannel(new java.io.ByteArrayInputStream(frame)));
  }

  /**
   * A create names the harness the host starts, its mode, whether it signs in inside and whether it
   * is the harness's own sign-in; a listed session the harness it runs, alone and in a page; a
   * shell's is none.
   */
  @Test
  void theHarnessASessionRunsSurvivesTheWire() throws Exception {
    var agent = new PtyMessage.Agent("claude-code", "bypassPermissions", true, false);
    var create = new PtyMessage.Create("s", List.of(), "/", "acme", "", 80, 24, "dock", agent);
    assertEquals(create, roundTrip(create));
    var signIn =
        new PtyMessage.Create(
            "s", List.of(), "/", "acme", "", 80, 24, "dock", PtyMessage.Agent.signIn("codex"));
    assertEquals(signIn, roundTrip(signIn));
    assertEquals(
        new PtyMessage.Agent("codex", "", true, true),
        ((PtyMessage.Create) roundTrip(signIn)).agent());
    var shell = new PtyMessage.Create("s", List.of("bash"), "/", "acme", "", 80, 24, "dock");
    assertEquals(PtyMessage.Agent.NONE, ((PtyMessage.Create) roundTrip(shell)).agent());
    var info =
        new PtyMessage.SessionInfo("s", "i", true, 1, "uday", "", List.of("claude"))
            .placed("acme", "dock", "uday")
            .lived(7, "")
            .running(new PtyMessage.Agent("codex", "full-access", false, false));
    var plain = new PtyMessage.SessionInfo("t", "j", false, 0, "", "", List.of("bash", "-l"));
    assertEquals(info, roundTrip(info));
    assertEquals(
        new PtyMessage.Sessions(List.of(info, plain), ""),
        roundTrip(new PtyMessage.Sessions(List.of(info, plain), "")));
    var coded =
        new PtyMessage.Err(
            "No Codex CLI login stored for ana.",
            Remedy.of("Store one: ", Remedy.sail("agent login", "codex"), "."),
            "login_not_stored");
    assertEquals(coded, roundTrip(coded), "a refusal's code survives the wire");
  }

  @Test
  void everyMessageShapeSurvivesTheWire() throws Exception {
    var create =
        (PtyMessage.Create)
            roundTrip(
                new PtyMessage.Create(
                    "lounge", List.of("bash", "-l"), "/home/dev", "chorus", "design", 132, 43));
    assertEquals("lounge", create.session());
    assertEquals(List.of("bash", "-l"), create.command());
    assertEquals("chorus", create.project());
    assertEquals("design", create.room());
    assertEquals(132, create.cols());
    assertEquals(43, create.rows());

    var unbound =
        (PtyMessage.Create)
            roundTrip(new PtyMessage.Create("s", List.of(), "/tmp", "", null, 80, 24));
    assertEquals("", unbound.room(), "an absent room reads back blank, never null");

    var input =
        (PtyMessage.Input)
            roundTrip(new PtyMessage.Input(42, "ls\u00e9\n".getBytes(StandardCharsets.UTF_8)));
    assertEquals(42, input.seq());
    assertArrayEquals("ls\u00e9\n".getBytes(StandardCharsets.UTF_8), input.bytes());

    var output =
        (PtyMessage.Output) roundTrip(new PtyMessage.Output(42, new byte[] {0, 1, 27, (byte) 255}));
    assertEquals(42, output.lastInputSeq(), "the prediction enabler rides every output frame");
    assertArrayEquals(new byte[] {0, 1, 27, (byte) 255}, output.bytes());

    var sessions =
        (PtyMessage.Sessions)
            roundTrip(
                new PtyMessage.Sessions(
                    List.of(
                        new PtyMessage.SessionInfo(
                            "a",
                            "inst-a",
                            true,
                            2,
                            "uday",
                            "design",
                            List.of("claude", "--resume")),
                        new PtyMessage.SessionInfo(
                            "b", "inst-b", false, 0, "", "", List.of("bash", "-l"))),
                    "b"));
    assertEquals(2, sessions.sessions().size());
    assertEquals(
        "inst-a",
        sessions.sessions().getFirst().instanceId(),
        "the incarnation id rides the listing beside the reusable name");
    assertEquals("inst-b", sessions.sessions().getLast().instanceId());
    assertEquals("b", sessions.next(), "the page cursor rides the listing");
    assertEquals("uday", sessions.sessions().getFirst().writerFde());
    assertEquals("design", sessions.sessions().getFirst().room());
    assertEquals(List.of("claude", "--resume"), sessions.sessions().getFirst().command());
    assertEquals("", sessions.sessions().getLast().room());
    assertEquals(List.of("bash", "-l"), sessions.sessions().getLast().command());

    var listing = (PtyMessage.ListSessions) roundTrip(new PtyMessage.ListSessions("after-me", 7));
    assertEquals("after-me", listing.after());
    assertEquals(7, listing.limit());
    assertEquals(
        "", ((PtyMessage.Sessions) roundTrip(new PtyMessage.Sessions(List.of(), ""))).next());
    assertEquals("tok", ((PtyMessage.Hello) roundTrip(new PtyMessage.Hello("tok"))).token());
    assertEquals(
        "boot-7",
        ((PtyMessage.Welcome) roundTrip(new PtyMessage.Welcome("boot-7"))).hostBootId(),
        "the host's boot id rides the Hello reply");
    assertEquals(
        new PtyMessage.Yield("resume-1", "yielded to dispatch 2", "Dispatch 2 took it over."),
        roundTrip(
            new PtyMessage.Yield("resume-1", "yielded to dispatch 2", "Dispatch 2 took it over.")),
        "a yield's record crosses the wire apart from its line");
    assertEquals(
        new PtyMessage.Attach("lounge", true, "pane-7f", false),
        roundTrip(new PtyMessage.Attach("lounge", true, "pane-7f", false)),
        "an attach names its client and whether it takes the keyboard now");
    assertEquals(
        new PtyMessage.Attach("lounge", false, "", true),
        roundTrip(new PtyMessage.Attach("lounge", false)));
    assertEquals(
        new PtyMessage.WriterChanged("uday", true),
        roundTrip(new PtyMessage.WriterChanged("uday", true)),
        "a writer change says whether the keyboard is the receiving connection's");
    assertEquals(
        new PtyMessage.WriterChanged("", false),
        roundTrip(new PtyMessage.WriterChanged("", false)));
    assertInstanceOf(PtyMessage.TakeWrite.class, roundTrip(new PtyMessage.TakeWrite()));
    assertInstanceOf(PtyMessage.ReplayEnd.class, roundTrip(new PtyMessage.ReplayEnd()));
    assertEquals(
        "gone",
        ((PtyMessage.SessionEnded) roundTrip(new PtyMessage.SessionEnded("gone"))).reason());
    assertEquals("boom", ((PtyMessage.Err) roundTrip(new PtyMessage.Err("boom"))).message());
    assertEquals(
        new PtyMessage.IssueTicket(PtyMessage.TicketAction.ATTACH, "lounge", "sail_secret"),
        roundTrip(
            new PtyMessage.IssueTicket(PtyMessage.TicketAction.ATTACH, "lounge", "sail_secret")));
    assertEquals(new PtyMessage.Ticket("tkt_1"), roundTrip(new PtyMessage.Ticket("tkt_1")));
    var refusal =
        new PtyMessage.TicketRefused(
            PtyMessage.TicketRefusal.LIMITED,
            "Too many tickets are waiting.",
            Remedy.of("Wait, then run '", Remedy.sail("session ls"), "'."));
    assertEquals(refusal, roundTrip(refusal));
    assertEquals(
        "IssueTicket[action=ATTACH, target=lounge]",
        new PtyMessage.IssueTicket(PtyMessage.TicketAction.ATTACH, "lounge", "sail_secret")
            .toString(),
        "a credential in flight is never in a frame's words");
    assertEquals("Ticket[]", new PtyMessage.Ticket("tkt_1").toString());
  }

  private static ReadableByteChannel channelOf(ByteBuffer bytes) {
    return Channels.newChannel(new ByteArrayInputStream(bytes.array(), 0, bytes.limit()));
  }

  @Test
  void aTicketRefusalKindIsOneTheWireNamesOrRefused() {
    var unknown = ByteBuffer.allocate(64);
    unknown
        .putInt(1 + 4 + 4 + 4)
        .put((byte) 34)
        .putInt(4)
        .put("rude".getBytes(StandardCharsets.UTF_8));
    unknown.putInt(0).flip();
    assertEquals(
        "Corrupt pty frame: a ticket refusal of kind 'rude'.",
        assertThrows(IOException.class, () -> PtyWire.read(channelOf(unknown))).getMessage());
  }

  @Test
  void aTicketActionIsOneTheWireNamesOrRefused() {
    var unknown = ByteBuffer.allocate(64);
    unknown
        .putInt(1 + 4 + 5 + 4)
        .put((byte) 11)
        .putInt(5)
        .put("shell".getBytes(StandardCharsets.UTF_8));
    unknown.putInt(0).flip();
    assertEquals(
        "A ticket opens, attaches or reads files; 'shell' is none of them.",
        assertThrows(IOException.class, () -> PtyWire.read(channelOf(unknown))).getMessage());
  }

  @Test
  void aFrameLongerThanTheCapTheReaderSetsIsRefusedBeforeItsPayloadIsRead() throws Exception {
    var pipe = pipe();
    pipe.sink().write(ByteBuffer.allocate(4).putInt(257).flip());

    assertEquals(
        "Refusing pty frame of 257 bytes; the cap is 256 bytes.",
        assertThrows(IOException.class, () -> PtyWire.read(pipe.source(), 256)).getMessage());
  }

  @Test
  void wireSizeCountsThePrefixesSoAFullPageOfCappedCommandsFitsOneFrame() throws Exception {
    var confetti = new java.util.ArrayList<>(List.of("/bin/true"));
    for (var i = 0; i < 20_000; i++) {
      confetti.add("x");
    }
    assertTrue(
        PtyWire.wireSize(confetti) > PtyMessage.MAX_COMMAND_BYTES,
        "20,000 one-byte arguments cost 100 KiB on the wire, not 20 KiB");

    var densest = new java.util.ArrayList<String>();
    while (PtyWire.wireSize(densest) + 5 <= PtyMessage.MAX_COMMAND_BYTES) {
      densest.add("x");
    }
    var name = "n".repeat(255);
    var page = new java.util.ArrayList<PtyMessage.SessionInfo>();
    for (var i = 0; i < PtyMessage.PAGE_LIMIT; i++) {
      page.add(new PtyMessage.SessionInfo(name + i, name, true, 3, name, name, densest));
    }

    var listed = (PtyMessage.Sessions) roundTrip(new PtyMessage.Sessions(page, name));
    assertEquals(PtyMessage.PAGE_LIMIT, listed.sessions().size());
    assertEquals(densest, listed.sessions().getLast().command());
  }

  @Test
  void aFixedWidthFieldLandingOnTheBufferBoundaryStillEncodes() throws Exception {
    // The writer starts at 512 bytes and doubles; a session listing whose live flag and attach
    // count straddle a boundary overflowed and refused the whole listing, for that node, forever.
    for (var pad = 0; pad < 1_200; pad++) {
      var info = new PtyMessage.SessionInfo("s".repeat(pad), "i", true, 7, "uday", "", List.of());
      var listed = (PtyMessage.Sessions) roundTrip(new PtyMessage.Sessions(List.of(info), ""));
      assertEquals(7, listed.sessions().getFirst().attached(), "pad " + pad);
      var created =
          (PtyMessage.Create)
              roundTrip(new PtyMessage.Create("n", List.of("x".repeat(pad)), "", "", "", 80, 24));
      assertEquals(24, created.rows(), "pad " + pad);
    }
  }

  @Test
  void handshakeAcceptsItselfAndRefusesStrangers() throws Exception {
    var aToB = pipe();
    var bToA = pipe();
    var serverDone = new java.util.concurrent.CompletableFuture<Void>();
    Thread.ofVirtual()
        .start(
            () -> {
              try {
                PtyWire.handshake(aToB.source(), bToA.sink());
                serverDone.complete(null);
              } catch (IOException e) {
                serverDone.completeExceptionally(e);
              }
            });
    PtyWire.handshake(bToA.source(), aToB.sink());
    serverDone.join();

    var evil = pipe();
    var reply = pipe();
    evil.sink().write(ByteBuffer.wrap("NOTSAIL1".getBytes(StandardCharsets.US_ASCII)));
    assertThrows(IOException.class, () -> PtyWire.handshake(evil.source(), reply.sink()));

    var v2 = pipe();
    var v2Reply = pipe();
    v2.sink().write(ByteBuffer.wrap("SAILPTY9".getBytes(StandardCharsets.US_ASCII)));
    var skew =
        assertThrows(IOException.class, () -> PtyWire.handshake(v2.source(), v2Reply.sink()));
    assertEquals(
        "Peer is not speaking sail pty protocol v10; refusing the connection.",
        skew.getMessage(),
        "a v9 peer, which still sends the terminal upload's frames, is refused by name");
  }

  @Test
  void oversizedAndUnknownFramesAreRefusedLoudly() throws Exception {
    var pipe = pipe();
    pipe.sink().write(ByteBuffer.allocate(4).putInt(PtyWire.MAX_FRAME + 1).flip());
    assertThrows(IOException.class, () -> PtyWire.read(pipe.source()));

    var unknown = pipe();
    unknown.sink().write(ByteBuffer.allocate(5).putInt(1).put((byte) 99).flip());
    var error = assertThrows(IOException.class, () -> PtyWire.read(unknown.source()));
    org.junit.jupiter.api.Assertions.assertTrue(error.getMessage().contains("99"));
  }

  @Test
  void aClosedChannelMidFrameIsEofNotGarbage() throws Exception {
    var pipe = pipe();
    pipe.sink().write(ByteBuffer.allocate(4).putInt(100).flip());
    pipe.sink().close();
    assertThrows(java.io.EOFException.class, () -> PtyWire.read(pipe.source()));
  }

  @Test
  void aLyingInnerLengthIsRefusedNotAllocated() throws Exception {
    assertThrows(
        IOException.class,
        () ->
            readFramed(ByteBuffer.allocate(13).put((byte) 3).putLong(7).putInt(Integer.MAX_VALUE)),
        "a tiny Input frame claiming 2 GiB of bytes must fail loud, never allocate");

    assertThrows(
        IOException.class,
        () -> readFramed(ByteBuffer.allocate(5).put((byte) 29).putInt(Integer.MAX_VALUE)),
        "a tiny Sessions frame claiming 2 billion entries must fail loud, never pre-size a list");

    assertThrows(
        IOException.class,
        () -> readFramed(ByteBuffer.allocate(13).put((byte) 3).putLong(7).putInt(-1)),
        "a negative inner length must fail loud, never throw NegativeArraySizeException");
  }

  private void readFramed(ByteBuffer payload) throws IOException {
    payload.flip();
    var frame = ByteBuffer.allocate(4 + payload.remaining());
    frame.putInt(payload.remaining()).put(payload).flip();
    var pipe = pipe();
    pipe.sink().write(frame);
    pipe.sink().close();
    PtyWire.read(pipe.source());
  }

  /**
   * R16's wire: a create, a ticket request and a listed session carry the workspace (and the
   * listing its opener); the default workspace {@code main} is the project's own container, and a
   * frame a peer sent before the field existed reads as none.
   */
  @Test
  void theWorkspaceRidesTheCreateTheTicketAndTheListingAndMainIsTheContainer() throws IOException {
    var create =
        (PtyMessage.Create)
            roundTrip(new PtyMessage.Create("s", List.of(), "/tmp", "acme", "", 80, 24, "try"));
    var ticket =
        (PtyMessage.IssueTicket)
            roundTrip(
                new PtyMessage.IssueTicket(PtyMessage.TicketAction.OPEN, "acme", "tok", "try"));
    var info =
        (PtyMessage.SessionInfo)
            roundTrip(
                new PtyMessage.SessionInfo("s", "i", true, 1, "ada", "", List.of("bash"))
                    .placed("acme", "try", "ada")
                    .lived(1_763_460_000_000L, ""));

    assertEquals("try", create.workspace());
    assertEquals("try", ticket.workspace());
    assertEquals(
        List.of("acme", "try", "ada"), List.of(info.project(), info.workspace(), info.opener()));
    assertEquals(1_763_460_000_000L, info.createdAtMillis());
    assertEquals(
        "", new PtyMessage.Create("s", List.of(), "/tmp", "acme", "", 80, 24, "main").workspace());
    assertEquals("", new PtyMessage.Create("s", List.of(), "/tmp", "acme", "", 80, 24).workspace());
  }

  /** A session's fields before its place, which a page writes after its cursor. */
  private static ByteBuffer unplacedSession(ByteBuffer out, String name) {
    put(out, name);
    put(out, "i");
    out.put((byte) 1).putInt(0);
    put(out, "");
    put(out, "");
    return out.putInt(0);
  }

  private static void put(ByteBuffer out, String text) {
    var bytes = text.getBytes(StandardCharsets.UTF_8);
    out.putInt(bytes.length).put(bytes);
  }

  /**
   * A page's places follow its cursor, one for each of its sessions; a page placing other than its
   * sessions is refused, never misread.
   */
  @Test
  void aPagePlacesEachOfItsSessionsAfterItsCursorAndNoOtherCount() throws IOException {
    var misplaced = ByteBuffer.allocate(256).put((byte) 29).putInt(1);
    unplacedSession(misplaced, "a");
    put(misplaced, "");
    misplaced.putInt(2);

    assertEquals(
        "Corrupt pty frame: a page places 2 sessions but holds 1.",
        assertThrows(IOException.class, () -> readPayload(misplaced)).getMessage());
    assertEquals(
        List.of("acme", "try", "ada", "1763460000000", "exited(0)"),
        ((PtyMessage.Sessions)
                roundTrip(
                    new PtyMessage.Sessions(
                        List.of(
                            new PtyMessage.SessionInfo("s", "i", false, 0, "", "", List.of())
                                .placed("acme", "try", "ada")
                                .lived(1_763_460_000_000L, "exited(0)")),
                        "")))
            .sessions().stream()
                .flatMap(
                    placed ->
                        Stream.of(
                            placed.project(),
                            placed.workspace(),
                            placed.opener(),
                            String.valueOf(placed.createdAtMillis()),
                            placed.endedReason()))
                .toList());
  }

  @Test
  void presenceAndDeltaResumeFramesRoundTripAndDecodeLegacyPeers() throws Exception {
    assertEquals(new PtyMessage.Presence(true), roundTrip(new PtyMessage.Presence(true)));
    assertEquals(new PtyMessage.Presence(false), roundTrip(new PtyMessage.Presence(false)));

    var parkedResume = new PtyMessage.Attach("lounge", true, "pane-1", false, false, 123_456L);
    assertEquals(parkedResume, roundTrip(parkedResume));
    var legacyDefault = new PtyMessage.Attach("lounge", false, "pane-2", true);
    assertEquals(legacyDefault, roundTrip(legacyDefault));
    assertTrue(legacyDefault.shown());
    assertEquals(PtyMessage.Attach.NO_RESUME, legacyDefault.resumeFrom());

    // Legacy 4-field Attach (without shown or resumeFrom) decodes with defaults.
    var oldAttach = ByteBuffer.allocate(64).put((byte) 2);
    put(oldAttach, "lounge");
    oldAttach.put((byte) 1);
    put(oldAttach, "old-client");
    oldAttach.put((byte) 0);
    assertEquals(
        new PtyMessage.Attach(
            "lounge", true, "old-client", false, true, PtyMessage.Attach.NO_RESUME),
        readPayload(oldAttach));

    // Attach carrying shown alone (absent resumeFrom) decodes shown and defaults resumeFrom.
    for (var shown : new boolean[] {false, true}) {
      var shownOnlyAttach = ByteBuffer.allocate(64).put((byte) 2);
      put(shownOnlyAttach, "lounge");
      shownOnlyAttach.put((byte) 1);
      put(shownOnlyAttach, "mid-client");
      shownOnlyAttach.put((byte) 0);
      shownOnlyAttach.put((byte) (shown ? 1 : 0));
      assertEquals(
          new PtyMessage.Attach(
              "lounge", true, "mid-client", false, shown, PtyMessage.Attach.NO_RESUME),
          readPayload(shownOnlyAttach));
    }

    var replay = new PtyMessage.ReplayBegin(true, true, Long.MAX_VALUE);
    assertEquals(replay, roundTrip(replay));
    var coldReplay = new PtyMessage.ReplayBegin(false, false, 0L);
    assertEquals(coldReplay, roundTrip(coldReplay));
    assertThrows(
        IllegalArgumentException.class, () -> new PtyMessage.ReplayBegin(true, false, -2L));

    // Legacy 1-byte ReplayBegin decodes cleanly with resumed=false, offset=NO_RESUME.
    var oldReplay = ByteBuffer.allocate(8).put((byte) 21).put((byte) 1);
    assertEquals(
        new PtyMessage.ReplayBegin(true, false, PtyMessage.Attach.NO_RESUME),
        readPayload(oldReplay));

    // ReplayBegin carrying an offset below NO_RESUME (-1) is refused as corrupt.
    var bogusOffset =
        ByteBuffer.allocate(16).put((byte) 21).put((byte) 1).put((byte) 0).putLong(-2L);
    assertThrows(PtyWire.Corrupt.class, () -> readPayload(bogusOffset));

    // ReplayBegin carrying resumed alone (absent offset) decodes resumed and defaults offset.
    var resumedOnlyReplay = ByteBuffer.allocate(8).put((byte) 21).put((byte) 1).put((byte) 1);
    assertEquals(
        new PtyMessage.ReplayBegin(true, true, PtyMessage.Attach.NO_RESUME),
        readPayload(resumedOnlyReplay));

    // Unknown trailing bytes appended by a newer peer are ignored without disturbing the next
    // frame on the channel.
    var stream = ByteBuffer.allocate(64);
    stream.putInt(15).put((byte) 21).put((byte) 1).put((byte) 1).putLong(4096L).putInt(0x12345678);
    stream.putInt(1).put((byte) 22);
    stream.flip();
    var channel = channelOf(stream);
    assertEquals(new PtyMessage.ReplayBegin(true, true, 4096L), PtyWire.read(channel));
    assertInstanceOf(PtyMessage.ReplayEnd.class, PtyWire.read(channel));

    var cwd = new PtyMessage.Cwd("/home/dev/workspace/app");
    assertEquals(cwd, roundTrip(cwd));
    var unicodeCwd = new PtyMessage.Cwd("/home/dev/café/sub dir");
    assertEquals(unicodeCwd, roundTrip(unicodeCwd));
    var emptyCwd = new PtyMessage.Cwd("");
    assertEquals(emptyCwd, roundTrip(emptyCwd));
    assertEquals("", new PtyMessage.Cwd(null).path());

    // Attach.reads round-trips, normalizes null -> List.of(), and absent reads decodes to [].
    var withReads =
        new PtyMessage.Attach(
            "lounge",
            true,
            "pane-1",
            false,
            true,
            4096L,
            List.of(PtyMessage.Attach.READ_CWD, "future-frame"));
    var decodedWithReads = (PtyMessage.Attach) roundTrip(withReads);
    assertEquals(withReads, decodedWithReads);
    assertTrue(decodedWithReads.reads(PtyMessage.Attach.READ_CWD));
    assertTrue(decodedWithReads.reads("future-frame"));
    assertFalse(decodedWithReads.reads("other"));
    var nullReads = new PtyMessage.Attach("lounge", true, "pane-1", false, true, 0L, null);
    assertEquals(List.of(), nullReads.reads());
    assertFalse(nullReads.reads(PtyMessage.Attach.READ_CWD));

    // Legacy 6-field Attach (carrying shown and resumeFrom, absent reads) decodes reads=[].
    var preReadsAttach = ByteBuffer.allocate(64).put((byte) 2);
    put(preReadsAttach, "lounge");
    preReadsAttach.put((byte) 1);
    put(preReadsAttach, "pre-reads");
    preReadsAttach.put((byte) 0);
    preReadsAttach.put((byte) 0);
    preReadsAttach.putLong(4096L);
    assertEquals(
        new PtyMessage.Attach("lounge", true, "pre-reads", false, false, 4096L, List.of()),
        readPayload(preReadsAttach));

    // Resize geometry validation bounds (1..1000 cols by 1..500 rows).
    assertTrue(PtyMessage.Resize.isValid(1, 1));
    assertTrue(PtyMessage.Resize.isValid(1000, 500));
    PtyMessage.Resize.requireValid(1, 1);
    PtyMessage.Resize.requireValid(1000, 500);
    for (var bad :
        List.of(
            new int[] {0, 0},
            new int[] {-1, 24},
            new int[] {80, 0},
            new int[] {1001, 24},
            new int[] {80, 501})) {
      assertFalse(PtyMessage.Resize.isValid(bad[0], bad[1]));
      var thrown =
          assertThrows(
              IllegalArgumentException.class, () -> PtyMessage.Resize.requireValid(bad[0], bad[1]));
      assertEquals(PtyMessage.Resize.invalidMessage(bad[0], bad[1]), thrown.getMessage());
    }
  }

  @Test
  void programFramesAndSessionInfoProgramRoundTripAndRejectMismatchedPageCount() throws Exception {
    assertEquals(
        new PtyMessage.Program("node", "codex"),
        roundTrip(new PtyMessage.Program("node", "codex")));
    assertEquals(PtyMessage.Program.NONE, roundTrip(PtyMessage.Program.NONE));
    assertEquals(PtyMessage.Program.NONE, new PtyMessage.Program(null, null));

    var attachBoth =
        new PtyMessage.Attach(
            "lounge",
            true,
            "pane-1",
            false,
            true,
            12L,
            List.of(PtyMessage.Attach.READ_CWD, PtyMessage.Attach.READ_PROGRAM));
    var decodedAttach = (PtyMessage.Attach) roundTrip(attachBoth);
    assertEquals(attachBoth, decodedAttach);
    assertTrue(decodedAttach.reads(PtyMessage.Attach.READ_PROGRAM));

    var withProg =
        new PtyMessage.SessionInfo("s1", "i1", true, 1, "uday", "", List.of("bash", "-l"))
            .placed("acme", "ws", "uday")
            .lived(1_700_000_000_000L, "")
            .inFront(new PtyMessage.Program("node", "codex"));
    var plain =
        new PtyMessage.SessionInfo("s2", "i2", true, 0, "", "", List.of("bash", "-l"))
            .placed("acme", "ws", "uday")
            .lived(1_700_000_000_000L, "");
    assertEquals(withProg, roundTrip(withProg));
    var page = new PtyMessage.Sessions(List.of(withProg, plain), "s2");
    assertEquals(page, roundTrip(page));

    // Corrupt trailing programs count in Sessions frame must be rejected cleanly.
    var raw = new java.io.ByteArrayOutputStream();
    PtyWire.write(Channels.newChannel(raw), page);
    var wire = raw.toByteArray();
    var programsBytes = 4 + (4 + 4) + (4 + 5) + (4 + 0) + (4 + 0);
    var countOffset = wire.length - programsBytes;
    ByteBuffer.wrap(wire, countOffset, 4).putInt(99);
    var refused =
        assertThrows(
            IOException.class,
            () -> PtyWire.read(Channels.newChannel(new java.io.ByteArrayInputStream(wire))));
    assertTrue(refused.getMessage().contains("99 programs"), refused.getMessage());
  }

  @Test
  void sessionAttentionRoundTripsOmitsBytesWhenNoneAndRejectsMismatchedPageCount()
      throws Exception {
    var blocked =
        new PtyMessage.Attention("blocked", "permission", "", "trust this folder", 1_700_000_001L);
    var notif =
        new PtyMessage.Attention("notification", "", "Codex", "Approval requested", 1_700_000_002L);
    assertEquals(PtyMessage.Attention.NONE, new PtyMessage.Attention(null, null, null, null, 0L));
    assertTrue(PtyMessage.Attention.NONE.isEmpty());
    assertFalse(blocked.isEmpty());

    var withAttn =
        new PtyMessage.SessionInfo("s1", "i1", true, 0, "", "", List.of("claude"))
            .placed("acme", "ws", "uday")
            .lived(1_700_000_000_000L, "")
            .alerting(blocked);
    var withNotif =
        new PtyMessage.SessionInfo("s2", "i2", true, 0, "", "", List.of("bash", "-l"))
            .placed("acme", "ws", "uday")
            .lived(1_700_000_000_000L, "")
            .inFront(new PtyMessage.Program("node", "codex"))
            .alerting(notif);
    var plain =
        new PtyMessage.SessionInfo("s3", "i3", true, 1, "uday", "", List.of("bash", "-l"))
            .placed("acme", "ws", "uday")
            .lived(1_700_000_000_000L, "");

    assertEquals(withAttn, roundTrip(withAttn));
    assertEquals(plain, roundTrip(plain));

    var pageWithAttn = new PtyMessage.Sessions(List.of(withAttn, plain, withNotif), "s3");
    assertEquals(pageWithAttn, roundTrip(pageWithAttn));

    // Corrupt trailing attentions count in Sessions frame must be rejected cleanly.
    var raw = new java.io.ByteArrayOutputStream();
    PtyWire.write(Channels.newChannel(raw), new PtyMessage.Sessions(List.of(withAttn), ""));
    var wire = raw.toByteArray();
    var attnBytes =
        4
            + (4 + "blocked".length())
            + (4 + "permission".length())
            + (4 + 0)
            + (4 + "trust this folder".length())
            + 8;
    var countOffset = wire.length - attnBytes;
    ByteBuffer.wrap(wire, countOffset, 4).putInt(7);
    var refused =
        assertThrows(
            IOException.class,
            () -> PtyWire.read(Channels.newChannel(new java.io.ByteArrayInputStream(wire))));
    assertTrue(refused.getMessage().contains("7 sessions"), refused.getMessage());
  }

  @Test
  void welcomeReadsRoundTripsOmitsBytesWhenEmptyAndDecodesLegacyPeers() throws Exception {
    var legacy = new PtyMessage.Welcome("boot-7");
    assertEquals(List.of(), legacy.reads());
    assertFalse(legacy.reads(PtyMessage.Welcome.READ_PRESENCE));
    assertEquals(legacy, roundTrip(legacy));

    // Legacy Welcome carries only hostBootId (no trailing stringList).
    var legacyRaw = new java.io.ByteArrayOutputStream();
    PtyWire.write(Channels.newChannel(legacyRaw), legacy);
    assertEquals(4 + 1 + 4 + "boot-7".length(), legacyRaw.size());

    // Host Welcome with HOST_READS round-trips cleanly and advertises all capabilities.
    var modern = new PtyMessage.Welcome("boot-7", PtyMessage.Welcome.HOST_READS);
    var decoded = (PtyMessage.Welcome) roundTrip(modern);
    assertEquals(modern, decoded);
    assertTrue(decoded.reads(PtyMessage.Welcome.READ_PRESENCE));
    assertTrue(decoded.reads(PtyMessage.Welcome.READ_RESUME));
    assertTrue(decoded.reads(PtyMessage.Welcome.READ_ATTACH_READS));
    assertTrue(decoded.reads(PtyMessage.Welcome.READ_RESIZE_MARK));
    assertTrue(decoded.reads(PtyMessage.Welcome.READ_IGNORE_UNKNOWN));

    // Explicit empty stringList trailing Welcome decodes cleanly to empty reads.
    var explicitEmpty = ByteBuffer.allocate(32).put((byte) 32);
    put(explicitEmpty, "boot-7");
    explicitEmpty.putInt(0);
    assertEquals(legacy, readPayload(explicitEmpty));

    // Null hostBootId / reads normalize safely.
    assertEquals(new PtyMessage.Welcome("", List.of()), new PtyMessage.Welcome(null, null));

    // Unknown trailing bytes appended past Welcome.reads are ignored without disturbing next frame.
    var withTrailing = new java.io.ByteArrayOutputStream();
    PtyWire.write(Channels.newChannel(withTrailing), modern);
    var rawBytes = withTrailing.toByteArray();
    var payloadLen = rawBytes.length - 4;
    var stream = ByteBuffer.allocate(rawBytes.length + 4 + 5);
    stream.putInt(payloadLen + 4).put(rawBytes, 4, payloadLen).putInt(0xCAFEBABE);
    stream.putInt(1).put((byte) 30);
    stream.flip();
    var ch = channelOf(stream);
    assertEquals(modern, PtyWire.read(ch));
    assertEquals(new PtyMessage.Ok(), PtyWire.read(ch));
  }

  @Test
  void readKnownSkipsUnknownFrameTypesWhileStillRejectingCorruptAndOversizedFrames()
      throws Exception {
    // Strict read throws Corrupt with isUnknownType() and unsigned type byte (including >= 128 and
    // 255, verifying no collision with the -1 sentinel).
    var highType = ByteBuffer.allocate(16).putInt(3).put((byte) 200).putShort((short) 0x1234);
    highType.flip();
    var err = assertThrows(PtyWire.Corrupt.class, () -> PtyWire.read(channelOf(highType)));
    assertTrue(err.isUnknownType());
    assertEquals(200, err.unknownType());
    assertTrue(err.getMessage().contains("200"));

    var maxType = ByteBuffer.allocate(8).putInt(1).put((byte) 255);
    maxType.flip();
    var err255 = assertThrows(PtyWire.Corrupt.class, () -> PtyWire.read(channelOf(maxType)));
    assertTrue(err255.isUnknownType());
    assertEquals(255, err255.unknownType());

    // Truncated trailing Welcome.reads is rejected as Corrupt (not UnknownType).
    var truncWelcome = ByteBuffer.allocate(32).put((byte) 32);
    put(truncWelcome, "boot-7");
    truncWelcome.putShort((short) 0); // truncated 4-byte list count
    var truncErr = assertThrows(PtyWire.Corrupt.class, () -> readPayload(truncWelcome));
    assertFalse(truncErr.isUnknownType());

    // readKnown skips unknown frames (both < 128, >= 128, and 255) and keeps stream aligned.
    var stream = ByteBuffer.allocate(128);
    stream.putInt(1).put((byte) 99);
    stream.putInt(5).put((byte) 200).putInt(0xDEADBEEF);
    stream.putInt(1).put((byte) 255);
    stream.putInt(2).put((byte) 17).put((byte) 0); // Presence(false)
    stream.putInt(3).put((byte) 254).putShort((short) 0xABCD);
    stream.putInt(1).put((byte) 6); // Detach
    stream.flip();
    var ch = channelOf(stream);
    assertEquals(new PtyMessage.Presence(false), PtyWire.readKnown(ch));
    assertEquals(new PtyMessage.Detach(), PtyWire.readKnown(ch));
    assertThrows(java.io.EOFException.class, () -> PtyWire.readKnown(ch));

    // Oversized unknown frame is still refused as Corrupt (never skipped past cap).
    var oversized = ByteBuffer.allocate(8).putInt(257).put((byte) 99);
    oversized.flip();
    assertThrows(PtyWire.Corrupt.class, () -> PtyWire.readKnown(channelOf(oversized), 256));

    // Zero-length frame is still refused as Corrupt.
    var zero = ByteBuffer.allocate(4).putInt(0);
    zero.flip();
    assertThrows(PtyWire.Corrupt.class, () -> PtyWire.readKnown(channelOf(zero)));

    // Malformed known frame (truncated Input) after an unknown frame still fails with Corrupt.
    var badKnown = ByteBuffer.allocate(32);
    badKnown.putInt(1).put((byte) 99);
    badKnown.putInt(1).put((byte) 3); // Input missing seq + bytes
    badKnown.flip();
    assertThrows(PtyWire.Corrupt.class, () -> PtyWire.readKnown(channelOf(badKnown)));
  }
}
