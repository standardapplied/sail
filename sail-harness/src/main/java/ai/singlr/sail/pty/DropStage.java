/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.List;
import java.util.function.Predicate;
import java.util.regex.Pattern;

/**
 * A drop's side in the workspace: one {@link FileScripts#DROP_STAGE} run that makes a hidden stage
 * in the drop's folder and unpacks the tar stream written to {@link #input} there as the dev user,
 * then holds the stage until one {@link FileScripts#DROP_LAND} run has renamed each top-level item
 * from it into place, and is ended; or, whatever ends the drop otherwise, the stage removed. Its
 * refusals say what the workspace said: a full disk with the bytes free, a folder the drop cannot
 * land in, or a run that failed.
 */
final class DropStage {

  /** Where a session's drops land, under the home. */
  static final String DROPS = ".sail/drops";

  private static final Pattern STAGE =
      Pattern.compile(Pattern.quote(FileScripts.SAVING) + "[A-Za-z0-9]{10}\\.part");

  private final FileScripts files;
  private final String container;
  private final String folder;
  private final FileScripts.Script run;
  private final String path;
  private final long free;
  private volatile boolean settled;

  /**
   * What a removal of a stage put back that a landing had moved aside: each original now beside its
   * name, as it was named and as it is now; and each it could not put back, kept with the stage in
   * {@code gone}.
   */
  record Restored(List<Moved> moved, List<String> kept, String gone) {

    /** Nothing put back, nothing kept. */
    static final Restored NONE = new Restored(List.of(), List.of(), "");

    public Restored {
      moved = List.copyOf(moved);
      kept = List.copyOf(kept);
    }
  }

  /**
   * An original put back beside its name: its name, the name it has now, and whether that name is
   * taken by the item that replaced it, landed though its landing was cut before it said so.
   */
  record Moved(String was, String now, boolean landed) {}

  private DropStage(
      FileScripts files,
      String container,
      String folder,
      FileScripts.Script run,
      String path,
      long free) {
    this.files = files;
    this.container = container;
    this.folder = folder;
    this.run = run;
    this.path = path;
    this.free = free;
  }

  /**
   * The folder {@code begin} lands in: a folder of the home, or the drops folder of a live session
   * of the person's own, which {@code session} says; refused otherwise.
   */
  static String folder(PtyMessage.DropBegin begin, FileScripts files, Predicate<String> session)
      throws Drop.Refused {
    if (begin.session().isBlank()) {
      if (!files.inHome(begin.folder())) {
        throw new Drop.Refused(FilesRefusal.OUTSIDE_HOME, "A drop lands in a folder of the home.");
      }
      return begin.folder();
    }
    if (!begin.folder().isBlank()
        || !DropDeclared.name(begin.session())
        || !session.test(begin.session())) {
      throw new Drop.Refused(
          FilesRefusal.NOT_PERMITTED, "A drop into a session lands in a live session of your own.");
    }
    return files.home() + "/" + DROPS + "/" + begin.session();
  }

  /**
   * Stages a drop of {@code bytes} into {@code folder} of {@code container}, made first when it is
   * a session's drops folder, the workspace asked in the same run for a stuck save, once it said it
   * is ready ({@link #stuck}), when {@code stuck} says it is still to be asked: refused when the
   * folder cannot take it or the disk has no room. A stage not said whole is removed, as its run,
   * ended, cannot remove it (with no path said, the removal has nothing to take).
   */
  static DropStage open(
      FileScripts files,
      String container,
      String folder,
      long bytes,
      boolean session,
      FilesConnection.StuckAsk stuck)
      throws Drop.Refused {
    var fields = new ArrayList<String>();
    fields.add(folder);
    if (stuck != null) {
      fields.addAll(stuck.running());
      fields.add("");
    }
    FileScripts.Script run;
    try {
      run =
          files.start(
              container,
              FileScripts.DROP_STAGE,
              fields,
              true,
              Long.toString(bytes),
              session ? "session" : "folder",
              stuck == null ? "" : Long.toString(stuck.bound().toSeconds()));
    } catch (IOException unstarted) {
      throw new Drop.Refused(FilesRefusal.FAILED, "The workspace could not be reached; try again.");
    }
    String path = null;
    try {
      var word = run.field();
      if (!"ready".equals(word)) {
        var refused = refused(run, folder, word);
        run.close();
        throw refused;
      }
      path = staging(run.field(), files);
      if (path == null) {
        throw new IOException("the workspace said no stage of a stage's shape in the home");
      }
      return new DropStage(files, container, folder, run, path, Long.parseLong(run.field()));
    } catch (IOException | NumberFormatException broken) {
      new DropStage(files, container, folder, run, path, 0).remove();
      throw unstaged();
    }
  }

  private static Drop.Refused unstaged() {
    return new Drop.Refused(
        FilesRefusal.FAILED, "The workspace did not stage the drop; try again.");
  }

  /**
   * {@code said}, the stage the workspace's run says it made, once it is a stage's shape in the
   * home: what the workspace prints is never trusted as a path to remove; null otherwise.
   */
  private static String staging(String said, FileScripts files) {
    if (said == null || !files.inHome(said)) {
      return null;
    }
    var name = said.substring(said.lastIndexOf('/') + 1);
    return STAGE.matcher(name).matches() ? said : null;
  }

  /** Runs {@code then} once its run has ended, however it ended. */
  void onEnd(Runnable then) {
    run.onEnd(then);
  }

  /** Where the tar stream goes. */
  OutputStream input() {
    return run.input();
  }

  /**
   * The stuck save the stage's run found when asked for one, which it says after {@code ready}, so
   * a drop's first answer never waits on the ask: null for none, or when not asked. Refused when
   * the run ended before it said.
   */
  String stuck() throws Drop.Refused {
    try {
      var held = run.field();
      if (held != null) {
        return held.isEmpty() ? null : held;
      }
    } catch (IOException broken) {
      var unused = broken;
    }
    throw unstaged();
  }

  /** The bytes free where the drop lands, when it was staged. */
  long free() {
    return free;
  }

  /**
   * Waits for the stream written and closed to be unpacked whole, its run then holding the stage
   * until it is landed or removed: refused when it was not.
   */
  void staged() throws Drop.Refused {
    var word = said();
    if (!"staged".equals(word)) {
      throw ended(word);
    }
  }

  /**
   * Why the workspace stopped taking the stream before its end, as its run says: a full disk with
   * the bytes free, the drop's folder, or a run that failed or was ended.
   */
  Drop.Refused stopped() {
    return ended(said());
  }

  private String said() {
    try {
      return run.field();
    } catch (IOException broken) {
      return null;
    }
  }

  private Drop.Refused ended(String said) {
    var refused = refused(run, folder, said);
    run.close();
    return refused;
  }

  /**
   * Renames each of {@code tops} from the stage into the folder as its clash answer says, its run
   * held to {@code bound} ({@link DropLanding}): the landing, once it said every name, the items in
   * place, its flush still to come ({@link #flushed}). Refused, naming the items in place, when it
   * did not: its run ended, then the stage removed once what it moved aside is put back, which the
   * refusal says ({@link #restore}); when its process outlived that in the workspace past {@code
   * connection}'s hold bound (it may still rename there), every write in the workspace held back
   * until it ends, as for a save's ({@link FilesConnection#outlived}), and the stage, with any
   * original it moved aside, kept for the sweep that finds no process working in it.
   */
  DropLanding land(
      List<PtyMessage.DropItem> tops, DropLanding.Bound bound, FilesConnection connection)
      throws Drop.Refused {
    var fields = new ArrayList<String>();
    fields.add(folder);
    fields.add(path);
    for (var top : tops) {
      fields.add(top.name());
      fields.add(top.clash().wire());
    }
    List<String> names = List.of();
    var held = false;
    try {
      var landing = DropLanding.start(files, container, fields, tops.size(), bound);
      if (landing.whole()) {
        return landing;
      }
      names = landing.names();
      held = connection.outlived(landing.script(), new FilesConnection.Held(path, true));
      landing.close();
    } catch (IOException unreachable) {
      var unused = unreachable;
    }
    letGo();
    settled = held;
    throw DropLanding.partly(names, tops.size(), held, held ? Restored.NONE : restore());
  }

  /**
   * Waits for {@code landing}'s flush, held to {@code flush}, then ends the stage's run: the items
   * landed, and whether the disk was synced; when it was not, the stage removed once what the
   * landing moved aside is put back ({@link #restore}).
   */
  DropLanding.Landed flushed(DropLanding landing, DropLanding.Bound flush) {
    boolean synced;
    try {
      synced = landing.flushed(flush);
    } finally {
      landing.close();
      letGo();
    }
    return new DropLanding.Landed(landing.names(), synced, synced ? Restored.NONE : restore());
  }

  /**
   * Removes the stage once every original its landing moved aside is put back ({@link
   * FileScripts#DROP_REMOVE}): what was put beside its name, and what could not be put back, the
   * stage then kept whole for the next sweep, as it is when the workspace cannot be asked.
   */
  private Restored restore() {
    settled = true;
    var moved = new ArrayList<Moved>();
    var kept = new ArrayList<String>();
    try (var removing = files.start(container, FileScripts.DROP_REMOVE, path)) {
      for (var was = removing.field(); was != null; was = removing.field()) {
        var now = removing.field();
        var took = removing.field();
        if (now == null || now.isEmpty()) {
          kept.add(was);
        } else {
          moved.add(new Moved(was, now, "landed".equals(took)));
        }
      }
      var unused = removing.status();
    } catch (IOException unreachable) {
      var unused = unreachable;
    }
    return new Restored(moved, kept, path + "/gone");
  }

  /** Ends the stage's run, which held the stage while it landed. */
  private void letGo() {
    run.end();
    run.close();
  }

  /**
   * Ends the stage's run now, from any thread: a write into it that waits on a workspace taking
   * nothing fails, and lets go of its input.
   */
  void kill() {
    try {
      run.kill();
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    }
  }

  /**
   * Ends the stage's run, killed first, and removes the stage, whatever it holds, once what its
   * landing moved aside is put back ({@link #restore}); never one its landing's answer settled
   * already: removed, or kept as its landing outlived its end, which the sweep removes once nothing
   * works in it.
   */
  void remove() {
    kill();
    run.close();
    if (path != null && !settled) {
      var unused = restore();
    }
  }

  private static Drop.Refused refused(FileScripts.Script run, String folder, String said) {
    var status = run.status();
    if (status == FileScripts.NO_SPACE) {
      return new Drop.Refused(
          FilesRefusal.NO_SPACE,
          "The workspace's disk or quota has no room for this drop"
              + (said == null || said.isBlank() ? "" : ": " + said + " bytes are free")
              + ". Nothing was added.");
    }
    if (status == FileScripts.KEPT && said != null) {
      return new Drop.Refused(
          FilesRefusal.FAILED,
          "An earlier drop could not put back a file it was replacing, so Sail keeps it in "
              + FileNames.shown(said)
              + "; drops into this workspace resume once it is put back, which each drop tries"
              + " first. Nothing was added.");
    }
    var kind = FileScripts.refusalOf(status);
    return kind == null
        ? new Drop.Refused(
            FilesRefusal.FAILED, "The workspace did not take the drop; nothing was added.")
        : new Drop.Refused(
            kind,
            "The drop's folder "
                + FileNames.shown(folder)
                + " cannot take it: "
                + kind.wire()
                + ".");
  }
}
