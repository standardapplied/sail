/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.io.EOFException;
import java.io.IOException;
import java.nio.BufferUnderflowException;
import java.nio.ByteBuffer;
import java.nio.channels.ReadableByteChannel;
import java.nio.channels.WritableByteChannel;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.Set;

/**
 * The framing for {@link PtyMessage} over a byte channel: an 8-byte magic handshake carrying the
 * protocol version ({@code SAILPT10}), then length-prefixed frames ({@code int length, byte type,
 * payload}). Frames are capped at 1 MiB — anything larger is a protocol violation, refused loudly.
 *
 * <p><strong>Append-only wire rule ({@code SAILPT10}):</strong>
 *
 * <ul>
 *   <li>New fields are <em>only ever appended</em> to the end of an existing frame — never moved,
 *       reordered, retyped, or removed.
 *   <li>An absent appended field reads as its default on <em>both</em> host and client (for
 *       example, {@link PtyMessage.Attach}: {@code shown = true}, {@code resumeFrom =
 *       Attach.NO_RESUME}, {@code reads = List.of()}; {@link PtyMessage.ReplayBegin}: {@code
 *       resumed = false}, {@code offset = Attach.NO_RESUME}; {@link PtyMessage.Welcome}: {@code
 *       reads = List.of()}).
 *   <li>Unknown trailing bytes past the last field this build knows are ignored cleanly without
 *       disturbing subsequent frames.
 *   <li><strong>Host capabilities ({@link PtyMessage.Welcome#reads()}) &amp; {@code
 *       ReplayBegin.offset >= 0}:</strong> the host advertises the client-to-host frame types,
 *       appended fields, and {@link PtyMessage.Attach#reads()} behaviors it honors in {@link
 *       PtyMessage.Welcome#reads()} (absent on older hosts, which decode as empty). Every host that
 *       reads {@link PtyMessage.Presence} always writes {@link PtyMessage.ReplayBegin#offset()}
 *       {@code >= 0} on every replay (live attach, delta resync, overflow resync, and ended-session
 *       attach), so clients talking to hosts predating {@code Welcome.reads} may treat an absent or
 *       negative offset as "this host does not read {@code Presence}".
 *   <li><strong>Unknown frame types (forward compatibility):</strong> after authentication, a host
 *       ignores framed messages whose type byte it does not know ({@link #readKnown}) without
 *       sending a reply or dropping the connection, while still rejecting oversized frames and
 *       malformed frames of known types with {@link Corrupt}.
 *   <li><strong>New host-to-client frame type rule:</strong> any host-to-client frame type added
 *       after the baseline {@code SAILPT10} protocol (for example {@link PtyMessage.Cwd}, type
 *       {@code 38}, or {@link PtyMessage.Program}, type {@code 39}) <em>must</em> only be sent to a
 *       client that advertised its capability name in {@link PtyMessage.Attach#reads()} (absent
 *       {@code reads} means none, so already-released clients never receive an unknown frame type).
 *   <li>The {@code SAILPT10} magic changes <em>only</em> for a breaking change (which would strand
 *       pre-{@code 63bbb9416} hosts that have no {@code new.sock} handover and must keep serving
 *       until their sessions end).
 *   <li>Every append must preserve a pre-append golden snapshot under {@code
 *       clients/SailKit/Tests/Goldens/frames-legacy/} so both Java and Swift continuously verify
 *       backwards decoding.
 * </ul>
 *
 * <p><strong>Session geometry, attach order, and replay contract:</strong>
 *
 * <ul>
 *   <li><strong>Geometry ({@code 1..1000} &times; {@code 1..500}):</strong> a session has one PTY
 *       size. Only the write-token holder's {@link PtyMessage.Resize} applies: when the size
 *       changes, buffered pre-resize output is drained under the fanout lock, {@code TIOCSWINSZ}
 *       updates the PTY (delivering {@code SIGWINCH}), and {@link PtyMessage.Resized} is broadcast
 *       to other subscribers — and into the writer's own stream when it advertised {@link
 *       PtyMessage.Attach#READ_RESIZE_MARK} ({@code "resize_mark"}) in {@link
 *       PtyMessage.Attach#reads()}; when the writer sends the PTY's current size, the host
 *       explicitly raises {@code SIGWINCH} for the foreground process group without broadcasting a
 *       redundant {@code Resized}, so a client taking the keyboard at the PTY's own size can
 *       trigger a full-screen redraw by sending {@code Resize(cols, rows)}. A valid non-writer
 *       {@link PtyMessage.Resize} is silently ignored; an out-of-range {@link PtyMessage.Resize}
 *       replies {@link PtyMessage.Err}.
 *   <li><strong>Attach order:</strong> {@link PtyMessage.Ok}, {@link PtyMessage.Resized}, {@link
 *       PtyMessage.ReplayBegin}, zero or more {@link PtyMessage.Output} frames, optional {@link
 *       PtyMessage.Cwd} (only when {@code "cwd"} was advertised in {@link
 *       PtyMessage.Attach#reads()}), optional {@link PtyMessage.Program} (only when {@code
 *       "program"} was advertised in {@link PtyMessage.Attach#reads()}), {@link
 *       PtyMessage.ReplayEnd}, {@link PtyMessage.WriterChanged}. {@link PtyMessage.TakeWrite} sends
 *       {@code WriterChanged} only, never {@code Resized}.
 *   <li><strong>Replay semantics:</strong> replay carries the raw PTY byte stream as written (no
 *       server-side VT emulator); {@link PtyMessage.ReplayBegin#safe()} marks a clean UTF-8 and
 *       escape-sequence parser boundary ({@link TermBoundary}), not a screen snapshot at current
 *       geometry.
 * </ul>
 */
public final class PtyWire {

  static final byte[] MAGIC = "SAILPT10".getBytes(StandardCharsets.US_ASCII);
  static final int MAX_FRAME = 1 << 20;

  /** The kinds a {@link PtyMessage.DropInPlace} is said in. */
  private static final Set<PtyMessage.FilesRefusal> IN_PLACE =
      Set.of(
          PtyMessage.FilesRefusal.PARTLY,
          PtyMessage.FilesRefusal.UNSURE,
          PtyMessage.FilesRefusal.UNFLUSHED);

  private PtyWire() {}

  /**
   * A frame that is not one the wire makes: longer than its cap, of a type or kind it does not
   * name, a field longer than the frame, or cut short. Apart from a lost connection, so what reads
   * a frame can refuse its peer at once rather than wait for it to come back.
   */
  public static final class Corrupt extends IOException {
    private final int unknownType;

    Corrupt(String message) {
      this(message, -1);
    }

    private Corrupt(String message, int unknownType) {
      super(message);
      this.unknownType = unknownType;
    }

    static Corrupt unknownType(int type) {
      return new Corrupt("Unknown pty frame type " + type + ".", type);
    }

    /** Whether this frame failed solely because its type byte is unknown to this build. */
    public boolean isUnknownType() {
      return unknownType >= 0;
    }

    /**
     * The unsigned wire type byte ({@code 0..255}) when {@link #isUnknownType()}, or {@code -1} for
     * any other framing or decode error.
     */
    public int unknownType() {
      return unknownType;
    }
  }

  /** Sends the magic; the peer must echo it back. Throws on any mismatch. */
  public static void handshake(ReadableByteChannel in, WritableByteChannel out) throws IOException {
    writeFully(out, ByteBuffer.wrap(MAGIC));
    var peer = ByteBuffer.allocate(MAGIC.length);
    readFully(in, peer);
    if (!ByteBuffer.wrap(MAGIC).equals(peer.flip())) {
      throw new IOException("Peer is not speaking sail pty protocol v10; refusing the connection.");
    }
  }

  public static void write(WritableByteChannel out, PtyMessage message) throws IOException {
    var payload = encode(message);
    if (payload.length > MAX_FRAME) {
      throw new IOException(
          "Refusing to send a pty frame of " + payload.length + " bytes; the cap is 1 MiB.");
    }
    var frame = ByteBuffer.allocate(4 + payload.length);
    frame.putInt(payload.length).put(payload).flip();
    writeFully(out, frame);
  }

  /**
   * The bytes {@code strings} occupy on the wire — the count and every length prefix included, not
   * merely the characters — so a cap measured here bounds the frame that carries them.
   */
  public static int wireSize(List<String> strings) {
    var size = 4;
    for (var value : strings) {
      size += 4 + value.getBytes(StandardCharsets.UTF_8).length;
    }
    return size;
  }

  public static PtyMessage read(ReadableByteChannel in) throws IOException {
    return read(in, MAX_FRAME);
  }

  /**
   * Reads the next known frame of at most {@link #MAX_FRAME} payload bytes, silently skipping any
   * framed message whose type byte this build does not know so newer peers can introduce frame
   * types without dropping connections to older peers. Oversized frames and malformed frames of
   * known types still fail with {@link Corrupt}.
   */
  public static PtyMessage readKnown(ReadableByteChannel in) throws IOException {
    return readKnown(in, MAX_FRAME);
  }

  /**
   * Reads the next known frame of at most {@code cap} payload bytes, silently skipping unknown
   * frame types while still rejecting oversized or malformed known frames with {@link Corrupt}.
   */
  public static PtyMessage readKnown(ReadableByteChannel in, int cap) throws IOException {
    while (true) {
      try {
        return read(in, cap);
      } catch (Corrupt corrupt) {
        if (!corrupt.isUnknownType()) {
          throw corrupt;
        }
      }
    }
  }

  /**
   * Reads one frame of at most {@code cap} payload bytes, refusing a longer one before allocating
   * for it: a peer that has proven nothing yet makes the reader hold no more than {@code cap}.
   */
  public static PtyMessage read(ReadableByteChannel in, int cap) throws IOException {
    var lengthBuf = ByteBuffer.allocate(4);
    readFully(in, lengthBuf);
    var length = lengthBuf.flip().getInt();
    if (length < 1 || length > cap) {
      throw new Corrupt(
          "Refusing pty frame of " + length + " bytes; the cap is " + cap + " bytes.");
    }
    var payload = ByteBuffer.allocate(length);
    readFully(in, payload);
    payload.flip();
    return decoded(payload);
  }

  /**
   * The frame {@code payload} holds, refused as {@link Corrupt} however it is not one: decoding
   * reads no channel, so whatever fails in it is the payload's, a field cut short among them.
   */
  private static PtyMessage decoded(ByteBuffer payload) throws Corrupt {
    try {
      return decode(payload);
    } catch (Corrupt corrupt) {
      throw corrupt;
    } catch (BufferUnderflowException cutShort) {
      throw new Corrupt(
          "Corrupt pty frame: a frame of type "
              + Byte.toUnsignedInt(payload.get(0))
              + " ends before its fields do.");
    } catch (IOException wrong) {
      throw new Corrupt(wrong.getMessage());
    }
  }

  private static byte[] encode(PtyMessage message) {
    var out = new Writer(sizeHint(message));
    switch (message) {
      case PtyMessage.Hello m -> out.type(9).string(m.token());
      case PtyMessage.Create m -> {
        out.type(1)
            .string(m.session())
            .stringList(m.command())
            .string(m.cwd())
            .string(m.project())
            .string(m.room());
        out.i32(m.cols()).i32(m.rows());
        encodeAgent(out.string(m.workspace()), m.agent());
      }
      case PtyMessage.Attach m -> {
        out.type(2).string(m.session());
        out.bool(m.write()).string(m.client()).bool(m.takes());
        out.bool(m.shown()).i64(m.resumeFrom()).stringList(m.reads());
      }
      case PtyMessage.Presence m -> out.type(17).bool(m.shown());
      case PtyMessage.Input m -> {
        out.type(3);
        out.i64(m.seq());
        out.bytes(m.bytes());
      }
      case PtyMessage.Resize m -> {
        out.type(4);
        out.i32(m.cols()).i32(m.rows());
      }
      case PtyMessage.TakeWrite m -> out.type(5);
      case PtyMessage.Detach m -> out.type(6);
      case PtyMessage.ListSessions m -> {
        out.type(7).string(m.after());
        out.i32(m.limit()).string(m.credential());
      }
      case PtyMessage.Kill m -> out.type(8).string(m.session());
      case PtyMessage.Yield m ->
          out.type(10).string(m.session()).string(m.reason()).string(m.record());
      case PtyMessage.IssueTicket m ->
          out.type(11)
              .string(m.action().wire())
              .string(m.target())
              .string(m.credential())
              .string(m.workspace());
      case PtyMessage.PutChunk m -> {
        out.type(13).i32(m.id()).i64(m.offset());
        out.bytes(m.bytes());
      }
      case PtyMessage.PutEnd m -> out.type(14).i32(m.id()).bytes(m.sha256());
      case PtyMessage.PutCancel m -> out.type(15).i32(m.id());
      case PtyMessage.PutAck m -> out.type(35).i32(m.id()).i64(m.received());
      case PtyMessage.Ticket m -> out.type(33).string(m.ticket());
      case PtyMessage.TicketRefused m ->
          PtyRemedyWire.encode(out.type(34).string(m.kind().wire()).string(m.reason()), m.remedy());
      case PtyMessage.Output m -> {
        out.type(20);
        out.i64(m.lastInputSeq());
        out.bytes(m.bytes());
      }
      case PtyMessage.ReplayBegin m -> {
        out.type(21);
        out.bool(m.safe()).bool(m.resumed()).i64(m.offset());
      }
      case PtyMessage.ReplayEnd m -> out.type(22);
      case PtyMessage.Cwd m -> out.type(38).string(m.path());
      case PtyMessage.Program m -> out.type(39).string(m.argv0()).string(m.argv1());
      case PtyMessage.WriterChanged m -> out.type(23).string(m.fde()).bool(m.yours());
      case PtyMessage.Resized m -> {
        out.type(24);
        out.i32(m.cols()).i32(m.rows());
      }
      case PtyMessage.Paused m -> out.type(25);
      case PtyMessage.Continued m -> out.type(26);
      case PtyMessage.SessionEnded m -> out.type(27).string(m.reason());
      case PtyMessage.SessionInfo m -> {
        encodeProgram(encodePlace(encodeInfo(out.type(28), m), m), m.program());
        if (!m.attention().isEmpty()) {
          encodeAttention(out, m.attention());
        }
      }
      case PtyMessage.Sessions m -> {
        out.type(29);
        out.i32(m.sessions().size());
        for (var info : m.sessions()) {
          encodeInfo(out, info);
        }
        out.string(m.next());
        out.i32(m.sessions().size());
        for (var info : m.sessions()) {
          encodePlace(out, info);
        }
        out.i32(m.sessions().size());
        for (var info : m.sessions()) {
          encodeProgram(out, info.program());
        }
        if (m.sessions().stream().anyMatch(info -> !info.attention().isEmpty())) {
          out.i32(m.sessions().size());
          for (var info : m.sessions()) {
            encodeAttention(out, info.attention());
          }
        }
      }
      case PtyMessage.Ok m -> out.type(30);
      case PtyMessage.Err m -> {
        PtyRemedyWire.encode(out.type(31).string(m.reason()), m.remedy());
        out.string(m.code());
      }
      case PtyMessage.Welcome m -> {
        out.type(32).string(m.hostBootId());
        if (!m.reads().isEmpty()) {
          out.stringList(m.reads());
        }
      }
      case PtyMessage.YieldWorkspace m ->
          out.type(16)
              .string(m.project())
              .string(m.workspace())
              .string(m.reason())
              .string(m.record());
      case PtyMessage.FilesList m -> out.type(40).i32(m.id()).name(m.path());
      case PtyMessage.FilesStat m -> out.type(41).i32(m.id()).name(m.path());
      case PtyMessage.FilesRead m ->
          out.type(42).i32(m.id()).name(m.path()).i64(m.offset()).i64(m.length());
      case PtyMessage.FilesCancel m -> out.type(43).i32(m.id());
      case PtyMessage.FilesWatch m -> {
        out.type(44).i32(m.paths().size());
        m.paths().forEach(watched -> out.name(watched.path()).string(watched.version()));
      }
      case PtyMessage.FilesListing m -> {
        out.type(50).i32(m.id()).string(m.version()).i32(m.entries().size());
        m.entries().forEach(entry -> encodeEntry(out, entry));
        out.bool(m.more()).bool(m.truncated());
      }
      case PtyMessage.FilesEntry m ->
          encodeEntry(out.type(51).i32(m.id()), m.entry()).string(m.version());
      case PtyMessage.FilesData m -> {
        out.type(52).i32(m.id()).string(m.version());
        out.bytes(m.bytes());
        out.bool(m.eof()).bool(m.whole());
        out.string(m.digest());
      }
      case PtyMessage.FilesChanged m -> {
        out.type(53).i32(m.paths().size());
        m.paths().forEach(out::name);
      }
      case PtyMessage.FilesTick m -> out.type(54);
      case PtyMessage.FilesRefused m ->
          out.type(55).i32(m.id()).string(m.kind().wire()).string(m.message());
      case PtyMessage.FilesWrite m ->
          out.type(45).i32(m.id()).name(m.path()).string(m.base()).string(m.seen()).i64(m.size());
      case PtyMessage.FilesCreate m -> out.type(46).i32(m.id()).name(m.path()).bool(m.folder());
      case PtyMessage.FilesMove m -> out.type(47).i32(m.id()).name(m.from()).name(m.to());
      case PtyMessage.FilesRemove m -> out.type(48).i32(m.id()).name(m.path());
      case PtyMessage.FilesWritten m ->
          out.type(56).i32(m.id()).string(m.digest()).string(m.version());
      case PtyMessage.FilesConflict m -> out.type(57).i32(m.id()).string(m.digest());
      case PtyMessage.FilesDone m -> out.type(58).i32(m.id());
      case PtyMessage.FilesChanges m -> out.type(49).i32(m.id());
      case PtyMessage.FilesChangeList m -> {
        out.type(59).i32(m.id()).i64(m.tookMillis()).name(m.root()).name(m.branch());
        out.string(m.failure());
        out.i32(m.entries().size());
        m.entries()
            .forEach(
                change ->
                    out.name(change.path()).string(change.state().wire()).name(change.from()));
        out.i32(m.ignored().size());
        m.ignored().forEach(out::name);
        out.bool(m.truncated()).bool(m.more());
      }
      case PtyMessage.FilesDiff m -> out.type(60).i32(m.id()).name(m.path());
      case PtyMessage.FilesDiffData m -> {
        out.type(61).i32(m.id());
        out.bytes(m.bytes());
        out.bool(m.eof());
      }
      case PtyMessage.DropBegin m -> {
        out.type(62).name(m.folder()).string(m.session()).i64(m.items()).i64(m.bytes());
        out.i32(m.tops().size());
        m.tops().forEach(out::name);
      }
      case PtyMessage.DropReady m -> out.type(63).string(m.transfer()).i64(m.free());
      case PtyMessage.DropEntry m ->
          out.type(64)
              .name(m.path())
              .bool(m.folder())
              .bool(m.executable())
              .i64(m.mtimeSeconds())
              .i64(m.size());
      case PtyMessage.DropBytes m -> out.type(65).bool(m.deflated()).bytes(m.bytes());
      case PtyMessage.DropFileEnd m -> out.type(66).bytes(m.sha256());
      case PtyMessage.DropProgress m -> out.type(67).i64(m.entry()).i64(m.received());
      case PtyMessage.DropEnd m -> out.type(68);
      case PtyMessage.DropLanded m -> {
        out.type(69).i32(m.names().size());
        m.names().forEach(out::name);
      }
      case PtyMessage.DropInPlace m -> {
        out.type(72).string(m.kind().wire()).i64(m.landed()).i32(m.names().size());
        m.names().forEach(out::name);
        out.string(m.message());
      }
      case PtyMessage.DropCancel m -> out.type(70);
      case PtyMessage.DropResume m -> out.type(71).string(m.transfer());
    }
    return out.finish();
  }

  private static Writer encodeEntry(Writer out, PtyMessage.FileEntry entry) {
    out.name(entry.name()).string(entry.kind().wire()).string(entry.target().wire());
    return out.i64(entry.size()).i64(entry.mtimeNanos()).i32(entry.mode());
  }

  private static PtyMessage.FileEntry entry(ByteBuffer in) throws IOException {
    return new PtyMessage.FileEntry(
        name(in),
        PtyMessage.FileKind.of(string(in)),
        PtyMessage.FileKind.of(string(in)),
        in.getLong(),
        in.getLong(),
        in.getInt());
  }

  private static PtyMessage.FilesWatch watch(ByteBuffer in) throws IOException {
    var count = bounded(in);
    var paths = new ArrayList<PtyMessage.Watched>(count);
    for (var i = 0; i < count; i++) {
      paths.add(new PtyMessage.Watched(name(in), string(in)));
    }
    return new PtyMessage.FilesWatch(paths);
  }

  private static PtyMessage.DropBegin dropBegin(ByteBuffer in) throws IOException {
    var folder = name(in);
    var session = string(in);
    var items = in.getLong();
    var bytes = in.getLong();
    var count = bounded(in);
    var tops = new ArrayList<String>(count);
    for (var i = 0; i < count; i++) {
      tops.add(name(in));
    }
    return new PtyMessage.DropBegin(folder, session, items, bytes, tops);
  }

  private static PtyMessage.FilesListing listing(ByteBuffer in) throws IOException {
    var id = in.getInt();
    var version = string(in);
    var count = bounded(in);
    var entries = new ArrayList<PtyMessage.FileEntry>(count);
    for (var i = 0; i < count; i++) {
      entries.add(entry(in));
    }
    return new PtyMessage.FilesListing(id, version, entries, in.get() == 1, in.get() == 1);
  }

  private static PtyMessage.FilesChangeList changeList(ByteBuffer in) throws IOException {
    var id = in.getInt();
    var took = in.getLong();
    var root = name(in);
    var branch = name(in);
    var failure = string(in);
    var count = bounded(in);
    var entries = new ArrayList<PtyMessage.Change>(count);
    for (var i = 0; i < count; i++) {
      entries.add(new PtyMessage.Change(name(in), PtyMessage.ChangeState.of(string(in)), name(in)));
    }
    return new PtyMessage.FilesChangeList(
        id, took, root, branch, failure, entries, names(in), in.get() == 1, in.get() == 1);
  }

  /**
   * A starting buffer size that fits {@code message} without a realloc for the frames whose length
   * we know up front — {@code Output}, the hot path, above all, where doubling from 512 would cost
   * a handful of copies per 64 KiB frame per subscriber. Everything small keeps the modest default.
   */
  private static int sizeHint(PtyMessage message) {
    return switch (message) {
      case PtyMessage.Output(var seq, var bytes) -> bytes.length + 16;
      case PtyMessage.PutChunk(var id, var offset, var bytes) -> bytes.length + 24;
      case PtyMessage.FilesData(var id, var version, var bytes, var eof, var whole, var digest) ->
          bytes.length + version.length() + digest.length() + 32;
      case PtyMessage.FilesDiffData(var id, var bytes, var eof) -> bytes.length + 16;
      case PtyMessage.DropBytes(var deflated, var bytes) -> bytes.length + 16;
      case PtyMessage.SessionEnded(var reason) -> reason.length() + 16;
      default -> 512;
    };
  }

  private static PtyMessage.Err decodeErr(ByteBuffer in) throws IOException {
    return new PtyMessage.Err(string(in), PtyRemedyWire.decode(in), string(in));
  }

  private static PtyMessage.Attach decodeAttach(ByteBuffer in) throws IOException {
    var session = string(in);
    var write = in.get() == 1;
    var client = string(in);
    var takes = in.get() == 1;
    var shown = !in.hasRemaining() || in.get() == 1;
    var resumeFrom = in.hasRemaining() ? in.getLong() : PtyMessage.Attach.NO_RESUME;
    var reads = in.hasRemaining() ? stringList(in) : List.<String>of();
    return new PtyMessage.Attach(session, write, client, takes, shown, resumeFrom, reads);
  }

  private static PtyMessage.ReplayBegin decodeReplayBegin(ByteBuffer in) throws IOException {
    var safe = in.get() == 1;
    var resumed = in.hasRemaining() && in.get() == 1;
    var offset = in.hasRemaining() ? in.getLong() : PtyMessage.Attach.NO_RESUME;
    if (offset < PtyMessage.Attach.NO_RESUME) {
      throw new IOException(
          "Corrupt pty frame: replay offset "
              + offset
              + " is less than "
              + PtyMessage.Attach.NO_RESUME
              + ".");
    }
    return new PtyMessage.ReplayBegin(safe, resumed, offset);
  }

  private static Writer encodeInfo(Writer out, PtyMessage.SessionInfo info) {
    out.string(info.name()).string(info.instanceId());
    out.bool(info.live()).i32(info.attached());
    return out.string(info.writerFde()).string(info.room()).stringList(info.command());
  }

  /**
   * Where a session runs, who opened it and when, and why it ended: its project, its workspace, its
   * opener, its creation in epoch milliseconds, its ended reason, blank while it lives, and the
   * harness it runs.
   */
  private static Writer encodePlace(Writer out, PtyMessage.SessionInfo info) {
    out.string(info.project()).string(info.workspace()).string(info.opener());
    return encodeAgent(out.i64(info.createdAtMillis()).string(info.endedReason()), info.agent());
  }

  /**
   * The harness a session runs, its mode, whether it signs in inside and whether it is the
   * harness's own sign-in: blank for a command.
   */
  private static Writer encodeAgent(Writer out, PtyMessage.Agent agent) {
    return out.string(agent.harness())
        .string(agent.mode())
        .bool(agent.inside())
        .bool(agent.signIn());
  }

  private static PtyMessage.Agent agent(ByteBuffer in) throws IOException {
    return new PtyMessage.Agent(string(in), string(in), in.get() == 1, in.get() == 1);
  }

  private static PtyMessage decode(ByteBuffer in) throws IOException {
    var type = in.get();
    return switch (type) {
      case 9 -> new PtyMessage.Hello(string(in));
      case 1 ->
          new PtyMessage.Create(
              string(in),
              stringList(in),
              string(in),
              string(in),
              string(in),
              in.getInt(),
              in.getInt(),
              string(in),
              agent(in));
      case 2 -> decodeAttach(in);
      case 17 -> new PtyMessage.Presence(in.get() == 1);
      case 3 -> new PtyMessage.Input(in.getLong(), bytes(in));
      case 4 -> new PtyMessage.Resize(in.getInt(), in.getInt());
      case 5 -> new PtyMessage.TakeWrite();
      case 6 -> new PtyMessage.Detach();
      case 7 -> new PtyMessage.ListSessions(string(in), in.getInt(), string(in));
      case 8 -> new PtyMessage.Kill(string(in));
      case 10 -> new PtyMessage.Yield(string(in), string(in), string(in));
      case 11 ->
          new PtyMessage.IssueTicket(
              PtyMessage.TicketAction.of(string(in)), string(in), string(in), string(in));
      case 13 -> new PtyMessage.PutChunk(in.getInt(), in.getLong(), bytes(in));
      case 14 -> new PtyMessage.PutEnd(in.getInt(), bytes(in));
      case 15 -> new PtyMessage.PutCancel(in.getInt());
      case 35 -> new PtyMessage.PutAck(in.getInt(), in.getLong());
      case 33 -> new PtyMessage.Ticket(string(in));
      case 34 ->
          new PtyMessage.TicketRefused(
              PtyMessage.TicketRefusal.of(string(in)), string(in), PtyRemedyWire.decode(in));
      case 20 -> new PtyMessage.Output(in.getLong(), bytes(in));
      case 21 -> decodeReplayBegin(in);
      case 22 -> new PtyMessage.ReplayEnd();
      case 38 -> new PtyMessage.Cwd(string(in));
      case 39 -> new PtyMessage.Program(string(in), string(in));
      case 23 -> new PtyMessage.WriterChanged(string(in), in.get() == 1);
      case 24 -> new PtyMessage.Resized(in.getInt(), in.getInt());
      case 25 -> new PtyMessage.Paused();
      case 26 -> new PtyMessage.Continued();
      case 27 -> new PtyMessage.SessionEnded(string(in));
      case 28 -> {
        var info = placed(decodeInfo(in), in);
        if (in.hasRemaining()) {
          info = info.inFront(new PtyMessage.Program(string(in), string(in)));
        }
        if (in.hasRemaining()) {
          info = info.alerting(decodeAttention(in));
        }
        yield info;
      }
      case 29 -> {
        var count = bounded(in);
        var sessions = new ArrayList<PtyMessage.SessionInfo>(count);
        for (var i = 0; i < count; i++) {
          sessions.add(decodeInfo(in));
        }
        var next = string(in);
        var placed = in.getInt();
        if (placed != count) {
          throw new IOException(
              "Corrupt pty frame: a page places " + placed + " sessions but holds " + count + ".");
        }
        for (var i = 0; i < count; i++) {
          sessions.set(i, placed(sessions.get(i), in));
        }
        if (in.hasRemaining()) {
          var programs = in.getInt();
          if (programs != count) {
            throw new IOException(
                "Corrupt pty frame: a page names "
                    + programs
                    + " programs but holds "
                    + count
                    + ".");
          }
          for (var i = 0; i < count; i++) {
            sessions.set(
                i, sessions.get(i).inFront(new PtyMessage.Program(string(in), string(in))));
          }
        }
        if (in.hasRemaining()) {
          var attentions = in.getInt();
          if (attentions != count) {
            throw new IOException(
                "Corrupt pty frame: a page alerts "
                    + attentions
                    + " sessions but holds "
                    + count
                    + ".");
          }
          for (var i = 0; i < count; i++) {
            sessions.set(i, sessions.get(i).alerting(decodeAttention(in)));
          }
        }
        yield new PtyMessage.Sessions(List.copyOf(sessions), next);
      }
      case 30 -> new PtyMessage.Ok();
      case 31 -> decodeErr(in);
      case 32 -> new PtyMessage.Welcome(string(in), in.hasRemaining() ? stringList(in) : List.of());
      case 16 -> new PtyMessage.YieldWorkspace(string(in), string(in), string(in), string(in));
      case 40 -> new PtyMessage.FilesList(in.getInt(), name(in));
      case 41 -> new PtyMessage.FilesStat(in.getInt(), name(in));
      case 42 -> new PtyMessage.FilesRead(in.getInt(), name(in), in.getLong(), in.getLong());
      case 43 -> new PtyMessage.FilesCancel(in.getInt());
      case 44 -> watch(in);
      case 50 -> listing(in);
      case 51 -> new PtyMessage.FilesEntry(in.getInt(), entry(in), string(in));
      case 52 ->
          new PtyMessage.FilesData(
              in.getInt(), string(in), bytes(in), in.get() == 1, in.get() == 1, string(in));
      case 53 -> new PtyMessage.FilesChanged(names(in));
      case 54 -> new PtyMessage.FilesTick();
      case 55 ->
          new PtyMessage.FilesRefused(
              in.getInt(), PtyMessage.FilesRefusal.of(string(in)), string(in));
      case 45 ->
          new PtyMessage.FilesWrite(in.getInt(), name(in), string(in), string(in), in.getLong());
      case 46 -> new PtyMessage.FilesCreate(in.getInt(), name(in), in.get() == 1);
      case 47 -> new PtyMessage.FilesMove(in.getInt(), name(in), name(in));
      case 48 -> new PtyMessage.FilesRemove(in.getInt(), name(in));
      case 56 -> new PtyMessage.FilesWritten(in.getInt(), string(in), string(in));
      case 57 -> new PtyMessage.FilesConflict(in.getInt(), string(in));
      case 58 -> new PtyMessage.FilesDone(in.getInt());
      case 49 -> new PtyMessage.FilesChanges(in.getInt());
      case 59 -> changeList(in);
      case 60 -> new PtyMessage.FilesDiff(in.getInt(), name(in));
      case 61 -> new PtyMessage.FilesDiffData(in.getInt(), bytes(in), in.get() == 1);
      case 62 -> dropBegin(in);
      case 63 -> new PtyMessage.DropReady(string(in), in.getLong());
      case 64 ->
          new PtyMessage.DropEntry(
              name(in), in.get() == 1, in.get() == 1, in.getLong(), in.getLong());
      case 65 -> new PtyMessage.DropBytes(in.get() == 1, bytes(in));
      case 66 -> new PtyMessage.DropFileEnd(bytes(in));
      case 67 -> new PtyMessage.DropProgress(in.getLong(), in.getLong());
      case 68 -> new PtyMessage.DropEnd();
      case 69 -> new PtyMessage.DropLanded(names(in));
      case 70 -> new PtyMessage.DropCancel();
      case 71 -> new PtyMessage.DropResume(string(in));
      case 72 -> dropInPlace(in);
      default -> throw Corrupt.unknownType(Byte.toUnsignedInt(type));
    };
  }

  /** {@code info} with what {@link #encodePlace} wrote for it. */
  private static PtyMessage.SessionInfo placed(PtyMessage.SessionInfo info, ByteBuffer in)
      throws IOException {
    return info.placed(string(in), string(in), string(in))
        .lived(in.getLong(), string(in))
        .running(agent(in));
  }

  private static Writer encodeProgram(Writer out, PtyMessage.Program program) {
    var value = program == null ? PtyMessage.Program.NONE : program;
    return out.string(value.argv0()).string(value.argv1());
  }

  private static Writer encodeAttention(Writer out, PtyMessage.Attention attention) {
    var value = attention == null ? PtyMessage.Attention.NONE : attention;
    return out.string(value.kind())
        .string(value.why())
        .string(value.title())
        .string(value.body())
        .i64(value.atMillis());
  }

  private static PtyMessage.Attention decodeAttention(ByteBuffer in) throws IOException {
    var kind = string(in);
    var why = string(in);
    var title = string(in);
    var body = string(in);
    var atMillis = in.getLong();
    return kind.isEmpty()
        ? PtyMessage.Attention.NONE
        : new PtyMessage.Attention(kind, why, title, body, atMillis);
  }

  private static PtyMessage.SessionInfo decodeInfo(ByteBuffer in) throws IOException {
    return new PtyMessage.SessionInfo(
        string(in), string(in), in.get() == 1, in.getInt(), string(in), string(in), stringList(in));
  }

  static String string(ByteBuffer in) throws IOException {
    var bytes = bytes(in);
    return bytes.length == 0 ? "" : new String(bytes, StandardCharsets.UTF_8);
  }

  private static byte[] bytes(ByteBuffer in) throws IOException {
    var bytes = new byte[bounded(in)];
    in.get(bytes);
    return bytes;
  }

  /** A file's name or path, its bytes kept whatever they are ({@link FileNames}). */
  private static String name(ByteBuffer in) throws IOException {
    return FileNames.decode(bytes(in));
  }

  private static PtyMessage.DropInPlace dropInPlace(ByteBuffer in) throws IOException {
    var kind = PtyMessage.FilesRefusal.of(string(in));
    var landed = in.getLong();
    var names = names(in);
    if (!IN_PLACE.contains(kind) || names.size() > PtyMessage.DROP_NAMES || landed < names.size()) {
      throw new IOException("Corrupt pty frame: a drop in place that says no part of it.");
    }
    return new PtyMessage.DropInPlace(kind, landed, names, string(in));
  }

  private static List<String> names(ByteBuffer in) throws IOException {
    var count = bounded(in);
    var values = new ArrayList<String>(count);
    for (var i = 0; i < count; i++) {
      values.add(name(in));
    }
    return List.copyOf(values);
  }

  static List<String> stringList(ByteBuffer in) throws IOException {
    var count = bounded(in);
    var values = new ArrayList<String>(count);
    for (var i = 0; i < count; i++) {
      values.add(string(in));
    }
    return List.copyOf(values);
  }

  /**
   * A length or element count read from within a frame, validated before it sizes any allocation: a
   * corrupt inner field can never exceed what the (already-capped) frame still holds, so a tiny
   * frame can never drive a giant array. Fails loud rather than throwing an unchecked {@code
   * NegativeArraySizeException} or {@code OutOfMemoryError} past the {@code read} contract.
   */
  static int bounded(ByteBuffer in) throws IOException {
    var value = in.getInt();
    if (value < 0 || value > in.remaining()) {
      throw new IOException(
          "Corrupt pty frame: a field claims "
              + value
              + " bytes but only "
              + in.remaining()
              + " remain.");
    }
    return value;
  }

  private static void readFully(ReadableByteChannel in, ByteBuffer buf) throws IOException {
    while (buf.hasRemaining()) {
      if (in.read(buf) < 0) {
        throw new EOFException("pty channel closed mid-frame");
      }
    }
  }

  private static void writeFully(WritableByteChannel out, ByteBuffer buf) throws IOException {
    while (buf.hasRemaining()) {
      out.write(buf);
    }
  }

  /**
   * A growing buffer: every write reserves its room first, so no field can overflow whatever the
   * size hint guessed — an overflow here is a RuntimeException the host answers with a generic
   * refusal, and a listing that overflowed by a few bytes refused the same way on every retry.
   */
  static final class Writer {
    private ByteBuffer buffer;

    Writer(int initialCapacity) {
      buffer = ByteBuffer.allocate(Math.max(16, initialCapacity));
    }

    Writer type(int type) {
      ensure(1);
      buffer.put((byte) type);
      return this;
    }

    Writer string(String value) {
      bytes(value == null ? new byte[0] : value.getBytes(StandardCharsets.UTF_8));
      return this;
    }

    /** A file's name or path as its bytes ({@link FileNames}). */
    Writer name(String value) {
      bytes(FileNames.encode(value));
      return this;
    }

    Writer stringList(List<String> values) {
      i32(values.size());
      values.forEach(this::string);
      return this;
    }

    Writer bool(boolean value) {
      ensure(1);
      buffer.put((byte) (value ? 1 : 0));
      return this;
    }

    Writer i32(int value) {
      ensure(4);
      buffer.putInt(value);
      return this;
    }

    Writer i64(long value) {
      ensure(8);
      buffer.putLong(value);
      return this;
    }

    void bytes(byte[] value) {
      ensure(4 + value.length);
      buffer.putInt(value.length).put(value);
    }

    private void ensure(int more) {
      if (buffer.remaining() < more) {
        var grown = ByteBuffer.allocate(Math.max(buffer.capacity() * 2, buffer.position() + more));
        buffer.flip();
        grown.put(buffer);
        buffer = grown;
      }
    }

    byte[] finish() {
      var out = new byte[buffer.position()];
      buffer.flip().get(out);
      return out;
    }
  }
}
