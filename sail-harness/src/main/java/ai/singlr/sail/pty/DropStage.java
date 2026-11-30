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

  private final FileScripts files;
  private final String container;
  private final String folder;
  private final FileScripts.Script run;
  private final String path;
  private final long free;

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
   * a session's drops folder: refused when the folder cannot take it or the disk has no room. A
   * stage said but not said whole is removed, as its run, ended, cannot remove it.
   */
  static DropStage open(
      FileScripts files, String container, String folder, long bytes, boolean session)
      throws Drop.Refused {
    FileScripts.Script run;
    try {
      run =
          files.start(
              container,
              FileScripts.DROP_STAGE,
              List.of(folder),
              true,
              Long.toString(bytes),
              session ? "session" : "folder");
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
      path = run.field();
      var free = run.field();
      if (free == null) {
        throw new IOException("the stage was not said whole");
      }
      return new DropStage(files, container, folder, run, path, Long.parseLong(free));
    } catch (IOException | NumberFormatException broken) {
      if (path == null) {
        run.end();
        run.close();
      } else {
        new DropStage(files, container, folder, run, path, 0).remove();
      }
      throw new Drop.Refused(
          FilesRefusal.FAILED, "The workspace did not stage the drop; try again.");
    }
  }

  /** Where the tar stream goes. */
  OutputStream input() {
    return run.input();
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
    String word;
    try {
      word = run.field();
    } catch (IOException broken) {
      word = null;
    }
    if (!"staged".equals(word)) {
      var refused = refused(run, folder, word);
      run.close();
      throw refused;
    }
  }

  /**
   * Renames each of {@code tops} from the stage into the folder as its clash answer says, then
   * syncs and removes the stage: the names each landed under.
   */
  List<String> land(List<PtyMessage.DropItem> tops) throws Drop.Refused {
    var fields = new ArrayList<String>();
    fields.add(folder);
    fields.add(path);
    for (var top : tops) {
      fields.add(top.name());
      fields.add(top.clash().wire());
    }
    try (var landing = files.start(container, FileScripts.DROP_LAND, fields, false)) {
      var names = new ArrayList<String>();
      for (var name = landing.field(); name != null; name = landing.field()) {
        names.add(name);
      }
      if (landing.status() == 0 && names.size() == tops.size()) {
        return List.copyOf(names);
      }
    } catch (IOException unreachable) {
      var unused = unreachable;
    } finally {
      run.end();
      run.close();
    }
    throw new Drop.Refused(
        FilesRefusal.FAILED, "The drop could not be put in place; nothing more was added.");
  }

  /** Ends the stage's run and removes the stage, whatever it holds. */
  void remove() {
    run.end();
    run.close();
    try (var removing = files.start(container, FileScripts.REMOVE, path)) {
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
