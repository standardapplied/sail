/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.engine.AgentUnit;
import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.io.IOException;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.List;
import java.util.function.Function;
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
  static final String DROPS = AgentUnit.DROPS;

  private static final Pattern STAGE =
      Pattern.compile(Pattern.quote(FileScripts.SAVING) + "[A-Za-z0-9]{10}\\.part");

  private final FileScripts files;
  private final String container;
  private final String folder;
  private final FileScripts.Script run;
  private final String path;
  private final long free;
  private volatile boolean settled;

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
  static String folder(
      PtyMessage.DropBegin begin, FileScripts files, Function<String, DropGate> session)
      throws Drop.Refused {
    if (begin.session().isBlank()) {
      if (!files.inHome(begin.folder())) {
        throw new Drop.Refused(FilesRefusal.OUTSIDE_HOME, "A drop lands in a folder of the home.");
      }
      return begin.folder();
    }
    var gate =
        begin.folder().isBlank() && DropDeclared.name(begin.session())
            ? session.apply(begin.session())
            : DropGate.CLOSED;
    if (gate == DropGate.UNREAD) {
      throw new Drop.Refused(FilesRefusal.FAILED, Drops.SESSION_UNREAD);
    }
    if (gate != DropGate.OPEN) {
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
   * Renames each of {@code tops} from the stage into the folder, beside a name that is taken, its
   * run held to {@code bound} ({@link DropLanding}): the landing, once it said every name, the
   * items in place, its flush still to come ({@link #flushed}). Refused, naming the items in place,
   * when it did not: its run ended, they are counted from what the stage still holds ({@link
   * #left}), read while the stage's own run still holds it from any sweep, then that run ended and
   * the stage left for {@link #remove}, which runs once the write lock is let go; when its process
   * outlived that in the workspace past {@code connection}'s hold bound (it may still rename
   * there), every write in the workspace held back until it ends, as for a save's ({@link
   * FilesConnection#outlived}), and the stage kept for the sweep that finds no process working in
   * it.
   */
  DropLanding land(List<String> tops, DropLanding.Bound bound, FilesConnection connection)
      throws Drop.Refused {
    var fields = new ArrayList<String>();
    fields.add(folder);
    fields.add(path);
    fields.addAll(tops);
    var cut = DropLanding.Cut.NONE;
    var held = false;
    try {
      var landing = DropLanding.start(files, container, fields, tops.size(), bound);
      if (landing.whole()) {
        return landing;
      }
      held = connection.outlived(landing.script(), new FilesConnection.Held(path, true));
      cut = landing.cut(held);
      landing.close();
    } catch (IOException unreachable) {
      var unused = unreachable;
    }
    var left = held ? DropOutcome.UNKNOWN : left();
    letGo();
    settled = held;
    throw DropOutcome.partly(cut, tops, folder, held, left);
  }

  /**
   * How many items the stage still holds ({@link FileScripts#DROP_LEFT}), what a landing ended did
   * not put in place: {@link DropOutcome#UNKNOWN} when the workspace does not say.
   */
  private int left() {
    try (var counting = files.start(container, FileScripts.DROP_LEFT, path)) {
      var count = counting.field();
      if (counting.status() == 0 && count != null) {
        return Integer.parseInt(count);
      }
    } catch (IOException | NumberFormatException unsaid) {
      var unused = unsaid;
    }
    return DropOutcome.UNKNOWN;
  }

  /**
   * Waits for {@code landing}'s flush, held to {@code flush}, then ends the stage's run: the items
   * landed, and whether the disk was synced; when it was not, the stage removed ({@link #remove})
   * before the drop is answered.
   */
  DropLanding.Landed flushed(DropLanding landing, DropLanding.Bound flush) {
    boolean synced;
    try {
      synced = landing.flushed(flush);
    } finally {
      landing.close();
      letGo();
    }
    if (!synced) {
      remove();
    }
    return new DropLanding.Landed(landing.names(), synced, landing.unsaved());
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
   * Ends the stage's run, killed first, and removes the stage, whatever it holds, a link in it as
   * itself, once; never one its landing outlived, which the sweep removes once nothing works in it.
   */
  void remove() {
    kill();
    run.close();
    if (path == null || settled) {
      return;
    }
    settled = true;
    removed(path);
  }

  /**
   * Removes the folder the drop landed in with all it holds: a session's drops folder, when its
   * session or chat ended while the drop was on its way, so its end removed the folder before the
   * drop put anything there.
   */
  void forget() {
    removed(folder);
  }

  /**
   * Removes what the drop landed as {@code names} and nothing else of its folder: a drop refused
   * once it landed in a chat's folder that holds the chat's earlier attachments.
   */
  void unland(List<String> names) {
    names.forEach(name -> removed(folder + "/" + name));
  }

  private void removed(String gone) {
    try (var removing = files.start(container, FileScripts.REMOVE, gone)) {
      var unused = removing.status();
    } catch (IOException unreachable) {
      var unused = unreachable;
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
