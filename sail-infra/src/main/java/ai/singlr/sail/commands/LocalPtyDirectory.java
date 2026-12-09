/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.pty.Account;
import java.io.IOException;
import java.nio.file.FileAlreadyExistsException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFileAttributes;
import java.nio.file.attribute.PosixFilePermission;
import java.nio.file.attribute.PosixFilePermissions;
import java.util.EnumSet;
import java.util.List;
import java.util.Set;

/**
 * The directory the local terminal host serves, {@code ~/.sail/local} in the home the account
 * database names, held to being its person's alone ({@link LocalPtyHost}). Before anything is made
 * in it, each directory down to it is read without following a link, as ssh's StrictModes reads
 * {@code ~/.ssh} and its parents: the home and {@code ~/.sail} must be the person's (the home may
 * be root's) and writable by no one else, and {@code ~/.sail/local}, made owner-only when absent,
 * must be the person's and open to no one else. Whoever could write in either above could replace
 * what is below it, and so take the socket the app connects to.
 */
final class LocalPtyDirectory {

  static final Set<PosixFilePermission> OWNER_ONLY = PosixFilePermissions.fromString("rwx------");

  /** What no one but the owner may hold on the home and {@code ~/.sail}, as ssh's StrictModes. */
  private static final Set<PosixFilePermission> WRITTEN_BY_OTHERS =
      Set.of(PosixFilePermission.GROUP_WRITE, PosixFilePermission.OTHERS_WRITE);

  /** What no one but the owner may hold on {@code ~/.sail/local}: anything at all. */
  private static final Set<PosixFilePermission> OPENED_BY_OTHERS =
      EnumSet.complementOf(EnumSet.copyOf(OWNER_ONLY));

  private LocalPtyDirectory() {}

  /**
   * Refuses, naming the path, its owner and mode and the fix, unless {@code dir} and the
   * directories down to it are {@code account}'s alone and what the host keeps in it is of its own
   * kind and the person's. A missing {@code ~/.sail} or {@code dir} is made owner-only.
   */
  static void require(Account account, Path dir) throws IOException {
    requireSafe(account, dir, account.home(), WRITTEN_BY_OTHERS, true);
    requireSafe(account, dir, dir.getParent(), WRITTEN_BY_OTHERS, false);
    requireSafe(account, dir, dir, OPENED_BY_OTHERS, false);
    requireOwnEntries(account, dir);
  }

  /**
   * Refuses {@code path}, read without following a link, unless it is a directory that {@code
   * account} owns (or root, where {@code rootMayOwn}) and that no one else holds any of the {@code
   * denied} permissions on. A missing {@code ~/.sail} or {@code ~/.sail/local} is made owner-only
   * first; the home is never made.
   */
  private static void requireSafe(
      Account account, Path dir, Path path, Set<PosixFilePermission> denied, boolean rootMayOwn)
      throws IOException {
    var home = path.equals(account.home());
    if (!home) {
      try {
        Files.createDirectory(path, PosixFilePermissions.asFileAttribute(OWNER_ONLY));
      } catch (FileAlreadyExistsException present) {
        var unused = present;
      }
    }
    var found = Files.readAttributes(path, PosixFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
    var owner = found.owner().getName();
    var owned = owner.equals(account.name()) || (rootMayOwn && owner.equals("root"));
    var exposed = found.permissions().stream().anyMatch(denied::contains);
    if (found.isDirectory() && owned && !exposed) {
      return;
    }
    var kind =
        found.isSymbolicLink() ? "a symbolic link" : found.isDirectory() ? "a directory" : "a file";
    var fix =
        path.equals(dir) || (!found.isDirectory() && !home)
            ? "Remove it, and the host makes the directory itself."
            : !found.isDirectory() || !owned
                ? home
                    ? "Make it a directory of " + account.name() + "'s."
                    : "Remove it, or make it " + account.name() + "'s with chown."
                : "Run 'chmod go-w " + path + "'.";
    throw new IOException(
        "This machine's terminal host keeps its socket in "
            + dir
            + ", so "
            + path
            + " must be a directory that "
            + account.name()
            + (rootMayOwn ? " or root" : "")
            + " owns and no one else may "
            + (denied.equals(WRITTEN_BY_OTHERS) ? "write" : "open")
            + ", and it is "
            + kind
            + " owned by "
            + owner
            + " with mode "
            + PosixFilePermissions.toString(found.permissions())
            + ". "
            + fix);
  }

  /** What the host keeps in its directory, by name and the file type each must have. */
  private record Entry(String name, int type) {}

  private static final int TYPE_MASK = 0170000;

  private static final List<Entry> ENTRIES =
      List.of(
          new Entry("sessions", 0040000),
          new Entry(LocalPtyHost.LOCK, 0100000),
          new Entry("pty.sock", 0140000),
          new Entry(LocalPtyHost.ASKING, 0140000));

  /**
   * Refuses whatever the host keeps in {@code dir} that is, read without following a link, not of
   * its own kind or not {@code account}'s: a host would otherwise write its sessions, take its lock
   * or bind its socket wherever such an entry leads. A directory that passed {@link #requireSafe}
   * admits no one else to plant one, unless it was once open to others.
   */
  private static void requireOwnEntries(Account account, Path dir) throws IOException {
    for (var entry : ENTRIES) {
      var path = dir.resolve(entry.name());
      if (!Files.exists(path, LinkOption.NOFOLLOW_LINKS)) {
        continue;
      }
      var type = (int) Files.getAttribute(path, "unix:mode", LinkOption.NOFOLLOW_LINKS) & TYPE_MASK;
      var owner = Files.getOwner(path, LinkOption.NOFOLLOW_LINKS).getName();
      if (type == entry.type() && owner.equals(account.name())) {
        continue;
      }
      throw new IOException(
          "This machine's terminal host keeps its socket in "
              + dir
              + ", so "
              + path
              + " must be "
              + kind(entry.type())
              + " of "
              + account.name()
              + "'s, and it is "
              + kind(type)
              + " owned by "
              + owner
              + ". Remove it, and the host makes it again.");
    }
  }

  private static String kind(int type) {
    return switch (type) {
      case 0040000 -> "a directory";
      case 0100000 -> "a file";
      case 0140000 -> "a socket";
      case 0120000 -> "a symbolic link";
      case 0010000 -> "a pipe";
      default -> "a device";
    };
  }
}
