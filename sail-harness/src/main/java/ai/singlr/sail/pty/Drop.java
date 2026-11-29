/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.text.Normalizer;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Objects;
import java.util.Set;
import java.util.function.Predicate;
import java.util.zip.DataFormatException;
import java.util.zip.Inflater;

/**
 * One drop under way in a workspace: the entries its client sends, checked one by one against what
 * {@link PtyMessage.DropBegin} declared, written as a tar stream ({@link TarStream}) into one
 * {@link FileScripts#DROP_STAGE} run, which unpacks it as the dev user into a hidden stage in the
 * target folder; each file's bytes inflated where flagged and hashed as they pass. Nothing it holds
 * is visible until {@link #land}, which renames each top-level item into place in one {@link
 * FileScripts#DROP_LAND} run. Whatever ends it otherwise, {@link #cut} removes the stage. Not
 * thread-safe: one connection's reading thread feeds it at a time.
 */
final class Drop {

  /** The most items a drop into a folder makes. */
  static final long ITEMS = 100_000;

  /** The most items and bytes a drop into a session's drops folder carries. */
  static final long SESSION_ITEMS = 32;

  static final long SESSION_BYTES = 256L << 20;

  /** The longest name one part of a path may have, and the longest path, in bytes. */
  static final int NAME_BYTES = 255;

  static final int PATH_BYTES = 4_096;

  /** Where a session's drops land, under the home. */
  static final String DROPS = ".sail/drops";

  /** How a drop that cannot go on is refused, in words naming what was wrong. */
  static final class Refused extends Exception {
    private final FilesRefusal kind;

    Refused(FilesRefusal kind, String message) {
      super(message, null, false, false);
      this.kind = kind;
    }

    PtyMessage.FilesRefused frame() {
      return new PtyMessage.FilesRefused(0, kind, getMessage());
    }

    FilesRefusal kind() {
      return kind;
    }
  }

  private final PtyMessage.DropBegin begin;
  private final String folder;
  private final FileScripts files;
  private final String container;
  private final FileScripts.Script stage;
  private final String staged;
  private final long free;
  private final DropIntake intake;
  private final Set<String> made = new HashSet<>();
  private final Set<String> folders = new HashSet<>();
  private final Inflater inflater = new Inflater(true);
  private final byte[] inflated = new byte[PtyMessage.DROP_CHUNK];
  private MessageDigest digest = sha256();
  private PtyMessage.DropEntry open;
  private boolean repeat;
  private long entries;
  private long received;
  private long bytes;

  private Drop(
      PtyMessage.DropBegin begin,
      String folder,
      FileScripts files,
      String container,
      FileScripts.Script stage,
      String staged,
      long free) {
    this.begin = begin;
    this.folder = folder;
    this.files = files;
    this.container = container;
    this.stage = stage;
    this.staged = staged;
    this.free = free;
    this.intake = new DropIntake(stage.input());
  }

  /**
   * Checks {@code begin} whole and stages it in {@code container}: refused when a name, a count or
   * a size is one a drop does not make, when the folder is not one in the home, or when the disk
   * has no room for its bytes. {@code session} says whether a session's drops folder is the
   * person's own, asked only for a drop into one.
   */
  static Drop begin(
      PtyMessage.DropBegin begin, FileScripts files, String container, Predicate<String> session)
      throws Refused, InterruptedException {
    var folder = folderOf(begin, files, session);
    requireDeclared(begin);
    FileScripts.Script stage;
    try {
      stage =
          files.start(
              container,
              FileScripts.DROP_STAGE,
              List.of(folder),
              true,
              Long.toString(begin.bytes()),
              begin.session().isBlank() ? "folder" : "session");
    } catch (IOException unstarted) {
      throw new Refused(FilesRefusal.FAILED, "The workspace could not be reached; try again.");
    }
    try {
      var word = stage.field();
      if (!"ready".equals(word)) {
        var refused = stagingRefused(stage, folder, word);
        stage.close();
        throw refused;
      }
      var staged = stage.field();
      var free = Long.parseLong(Objects.requireNonNullElse(stage.field(), ""));
      return new Drop(begin, folder, files, container, stage, Objects.requireNonNull(staged), free);
    } catch (IOException | RuntimeException broken) {
      stage.end();
      stage.close();
      throw new Refused(FilesRefusal.FAILED, "The workspace did not stage the drop; try again.");
    }
  }

  /** What the drop was declared: its first frame. */
  PtyMessage.DropBegin declared() {
    return begin;
  }

  /** The bytes free where it lands, when it was staged. */
  long free() {
    return free;
  }

  /** Where it stands: whole entries held, and the bytes held of the next. */
  PtyMessage.DropProgress position() {
    return new PtyMessage.DropProgress(entries, received);
  }

  /** Every byte of every file it has taken so far. */
  long bytes() {
    return bytes;
  }

  /**
   * Continues after a lost connection: the client sends the entry under way again, then its bytes
   * from {@link #position}.
   */
  void resumed() {
    repeat = open != null;
  }

  /** Takes the next entry: refused unless it is one the drop declared, in an order tar can make. */
  void entry(PtyMessage.DropEntry entry) throws Refused, InterruptedException {
    if (repeat) {
      repeat = false;
      if (!entry.equals(open)) {
        throw broken("the entry sent again on resuming is not the one under way");
      }
      return;
    }
    if (open != null) {
      throw broken("an entry came before the last file's end");
    }
    if (entries >= begin.items()) {
      throw broken("more entries came than the drop declared");
    }
    requireMade(entry);
    if (entry.folder()) {
      if (entry.size() != 0) {
        throw broken("a folder came with bytes");
      }
      folders.add(entry.path());
      pass(TarStream.header(entry));
      entries++;
      return;
    }
    if (entry.size() < 0 || entry.size() > begin.bytes() - bytes) {
      throw broken("a file is larger than the drop's bytes left");
    }
    pass(TarStream.header(entry));
    open = entry;
    received = 0;
    digest = sha256();
  }

  /** Takes the next bytes of the file under way, inflated where flagged. */
  void bytes(PtyMessage.DropBytes chunk) throws Refused, InterruptedException {
    if (open == null || repeat) {
      throw broken("bytes came with no file under way");
    }
    var raw = chunk.deflated() ? inflate(chunk.bytes()) : chunk.bytes();
    if (raw.length > PtyMessage.DROP_CHUNK || received + raw.length > open.size()) {
      throw broken("a file came with more bytes than it declared");
    }
    digest.update(raw);
    pass(raw);
    received += raw.length;
    bytes += raw.length;
  }

  /** Ends the file under way: refused when its bytes came short or are not the digest said. */
  void fileEnd(PtyMessage.DropFileEnd end) throws Refused, InterruptedException {
    if (open == null || repeat || received != open.size()) {
      throw broken("a file ended before all its bytes came");
    }
    if (!MessageDigest.isEqual(digest.digest(), end.sha256())) {
      throw new Refused(
          FilesRefusal.FAILED,
          "The bytes of a dropped file did not match their SHA-256, so nothing was added.");
    }
    pass(new byte[TarStream.padding(open.size())]);
    open = null;
    received = 0;
    entries++;
  }

  /**
   * Ends the stream once every entry came, then renames each top-level item into place under {@code
   * writes}' lock, the workspace asked again under it, and syncs the folder once: the names each
   * landed under.
   */
  List<String> land(FilesConnection.Writes writes) throws Refused, InterruptedException {
    if (open != null || entries != begin.items() || bytes != begin.bytes()) {
      throw broken("the drop ended before every entry it declared came");
    }
    try {
      pass(TarStream.end());
      intake.finish();
      var word = stage.field();
      var status = stage.status();
      if (status != 0 || !"staged".equals(word)) {
        throw stagingRefused(stage, folder, word);
      }
      stage.close();
    } catch (IOException broken) {
      throw new Refused(FilesRefusal.FAILED, "The workspace stopped taking the drop; try again.");
    }
    writes.lock().lockInterruptibly();
    try {
      if (writes.current().get() != writes.lock()) {
        throw new Refused(
            FilesRefusal.FAILED, "The workspace's files were closed meanwhile; drop again.");
      }
      var refusal = writes.gate().refusal();
      if (refusal != null) {
        throw new Refused(FilesRefusal.NOT_PERMITTED, refusal.reason());
      }
      return renamed();
    } catch (IOException unasked) {
      throw new Refused(FilesRefusal.FAILED, "The workspace could not be asked; try again.");
    } finally {
      writes.lock().unlock();
    }
  }

  /** Ends the drop: its stream cut, its run ended, its stage removed. Nothing of it is left. */
  void cut() {
    intake.stop();
    stage.end();
    stage.close();
    inflater.end();
    try (var removing = files.start(container, FileScripts.REMOVE, staged)) {
      var unused = removing.status();
    } catch (IOException unreachable) {
      var unused = unreachable;
    }
  }

  private List<String> renamed() throws IOException, Refused {
    var fields = new ArrayList<String>();
    fields.add(folder);
    fields.add(staged);
    for (var top : begin.tops()) {
      fields.add(top.name());
      fields.add(top.clash().wire());
    }
    try (var landing = files.start(container, FileScripts.DROP_LAND, fields, false)) {
      var names = new ArrayList<String>();
      for (var name = landing.field(); name != null; name = landing.field()) {
        names.add(name);
      }
      if (landing.status() != 0 || names.size() != begin.tops().size()) {
        throw new Refused(
            FilesRefusal.FAILED, "The drop could not be put in place; nothing more was added.");
      }
      inflater.end();
      return List.copyOf(names);
    }
  }

  private void pass(byte[] piece) throws Refused, InterruptedException {
    try {
      intake.put(piece);
    } catch (IOException stopped) {
      throw new Refused(
          FilesRefusal.FAILED, "The workspace stopped taking the drop; nothing was added.");
    }
  }

  private byte[] inflate(byte[] deflated) throws Refused {
    inflater.reset();
    inflater.setInput(deflated);
    try {
      var length = inflater.inflate(inflated);
      if (!inflater.finished() || inflater.getRemaining() != 0) {
        throw broken("a deflated chunk was not whole, or held more than a chunk");
      }
      var raw = new byte[length];
      System.arraycopy(inflated, 0, raw, 0, length);
      return raw;
    } catch (DataFormatException corrupt) {
      throw broken("a deflated chunk was not deflate");
    }
  }

  /**
   * Refuses an entry that is no relative path the drop may make, or not under its tops in order.
   */
  private void requireMade(PtyMessage.DropEntry entry) throws Refused {
    var path = entry.path();
    if (!made(path)) {
      throw new Refused(FilesRefusal.UNSAFE, "A dropped item has a name Sail does not make.");
    }
    var slash = path.lastIndexOf('/');
    var top = slash < 0 ? path : path.substring(0, path.indexOf('/'));
    if (begin.tops().stream().noneMatch(item -> item.name().equals(top))) {
      throw broken("an entry is under no top-level item the drop declared");
    }
    if (slash >= 0 && !folders.contains(path.substring(0, slash))) {
      throw broken("an entry came before its folder");
    }
    if (!made.add(path)) {
      throw broken("an entry came twice");
    }
  }

  /** Whether {@code path} is relative, plainly spelled, and made only of names Sail makes. */
  static boolean made(String path) {
    if (path.isEmpty() || FileNames.encode(path).length > PATH_BYTES) {
      return false;
    }
    for (var part : path.split("/", -1)) {
      if (!name(part)) {
        return false;
      }
    }
    return true;
  }

  /**
   * Whether {@code part} is one name Sail makes: no {@code .} or {@code ..}, NFC, at most 255
   * bytes.
   */
  static boolean name(String part) {
    return !part.isEmpty()
        && !part.equals(".")
        && !part.equals("..")
        && part.indexOf('/') < 0
        && part.getBytes(StandardCharsets.UTF_8).length <= NAME_BYTES
        && Normalizer.isNormalized(part, Normalizer.Form.NFC)
        && FilesConnection.makes(part);
  }

  private static String folderOf(
      PtyMessage.DropBegin begin, FileScripts files, Predicate<String> session) throws Refused {
    if (begin.session().isBlank()) {
      if (!files.inHome(begin.folder())) {
        throw new Refused(FilesRefusal.OUTSIDE_HOME, "A drop lands in a folder of the home.");
      }
      return begin.folder();
    }
    if (!begin.folder().isBlank() || !name(begin.session()) || !session.test(begin.session())) {
      throw new Refused(
          FilesRefusal.NOT_PERMITTED, "A drop into a session lands in a live session of your own.");
    }
    return files.home() + "/" + DROPS + "/" + begin.session();
  }

  private static void requireDeclared(PtyMessage.DropBegin begin) throws Refused {
    var session = !begin.session().isBlank();
    var items = session ? SESSION_ITEMS : ITEMS;
    if (begin.items() < 1 || begin.items() > items || begin.bytes() < 0) {
      throw new Refused(FilesRefusal.TOO_LARGE, "A drop holds 1 to " + items + " items.");
    }
    if (session && begin.bytes() > SESSION_BYTES) {
      throw new Refused(FilesRefusal.TOO_LARGE, "A drop into a session holds up to 256 MB.");
    }
    var names = new HashSet<String>();
    for (var top : begin.tops()) {
      if (!name(top.name())) {
        throw new Refused(FilesRefusal.UNSAFE, "A dropped item has a name Sail does not make.");
      }
      if (!names.add(top.name())) {
        throw broken("a top-level item was declared twice");
      }
    }
    if (names.isEmpty() || names.size() > begin.items()) {
      throw broken("its top-level items are not among its entries");
    }
  }

  private static Refused stagingRefused(FileScripts.Script stage, String folder, String said) {
    var status = stage.status();
    if (status == FileScripts.NO_SPACE) {
      return new Refused(
          FilesRefusal.NO_SPACE,
          "The workspace's disk or quota has no room for this drop"
              + (said == null || said.isBlank() ? "" : ": " + said + " bytes are free")
              + ". Nothing was added.");
    }
    var kind = FileScripts.refusalOf(status);
    return kind == null
        ? new Refused(
            FilesRefusal.FAILED, "The workspace did not take the drop; nothing was added.")
        : new Refused(
            kind, "The drop's folder " + folder + " cannot take it: " + kind.wire() + ".");
  }

  private static Refused broken(String why) {
    return new Refused(FilesRefusal.FAILED, "The drop's frames were out of order: " + why + ".");
  }

  private static MessageDigest sha256() {
    try {
      return MessageDigest.getInstance("SHA-256");
    } catch (NoSuchAlgorithmException absent) {
      throw new IllegalStateException(absent);
    }
  }
}
