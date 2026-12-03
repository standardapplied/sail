/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.pty.PtyMessage.FilesRefusal;
import java.nio.charset.StandardCharsets;
import java.text.Normalizer;
import java.util.HashSet;
import java.util.Set;

/**
 * What a drop declared in its {@link PtyMessage.DropBegin}, checked whole before its stage is made,
 * and each entry checked against it as it comes: a relative path of names Sail makes, a top-level
 * item declared and begun once, anything deeper inside the folder last begun or one holding it, as
 * a depth-first walk sends a tree. What it holds is bounded by the first frame, never by the
 * entries, so a drop of 100,000 items costs the host no more than one of ten. A file sent twice in
 * one folder is refused by the stage's {@code tar}, which keeps the first and fails, so nothing of
 * that drop lands.
 */
final class DropDeclared {

  /** The most items a drop into a folder makes. */
  static final long ITEMS = 100_000;

  /**
   * The most top-level items, what a person dropped or pasted, and the most bytes a drop into a
   * session's drops folder carries: a folder is one item whatever it holds, what it holds bounded
   * by the bytes and by {@link #ITEMS}.
   */
  static final int SESSION_ITEMS = 32;

  static final long SESSION_BYTES = 256L << 20;

  /** The longest name one part of a path may have, and the longest path, in bytes. */
  static final int NAME_BYTES = 255;

  static final int PATH_BYTES = 4_096;

  private final long items;
  private final Set<String> tops;
  private final Set<String> begun = new HashSet<>();
  private String open = "";
  private long taken;

  private DropDeclared(long items, Set<String> tops) {
    this.items = items;
    this.tops = tops;
  }

  /**
   * Checks {@code begin}'s counts and names: 1 to {@link #ITEMS} items, into a session no more than
   * {@link #SESSION_ITEMS} of them top-level nor more than {@link #SESSION_BYTES}; its top-level
   * items each a name Sail makes, none twice, no more of them than items.
   */
  static DropDeclared of(PtyMessage.DropBegin begin) throws Drop.Refused {
    var session = !begin.session().isBlank();
    if (begin.items() < 1 || begin.items() > ITEMS || begin.bytes() < 0) {
      throw new Drop.Refused(FilesRefusal.TOO_LARGE, "A drop holds 1 to " + ITEMS + " items.");
    }
    if (session && begin.tops().size() > SESSION_ITEMS) {
      throw new Drop.Refused(
          FilesRefusal.TOO_LARGE, "A drop into a session holds up to " + SESSION_ITEMS + " items.");
    }
    if (session && begin.bytes() > SESSION_BYTES) {
      throw new Drop.Refused(FilesRefusal.TOO_LARGE, "A drop into a session holds up to 256 MB.");
    }
    var tops = new HashSet<String>();
    for (var top : begin.tops()) {
      if (!name(top)) {
        throw unsafe();
      }
      if (!tops.add(top)) {
        throw Drop.Refused.broken("a top-level item was declared twice");
      }
    }
    if (tops.isEmpty() || tops.size() > begin.items()) {
      throw Drop.Refused.broken("its top-level items are not among its entries");
    }
    return new DropDeclared(begin.items(), tops);
  }

  /**
   * Takes the next entry: refused when more came than were declared, when its path is not one Sail
   * makes, when a top-level one was not declared or came again, when a deeper one is outside the
   * folders begun and not yet left, and when a folder comes with bytes.
   */
  void take(PtyMessage.DropEntry entry) throws Drop.Refused {
    if (taken >= items) {
      throw Drop.Refused.broken("more entries came than the drop declared");
    }
    var path = entry.path();
    if (!made(path)) {
      throw unsafe();
    }
    var slash = path.lastIndexOf('/');
    var parent = slash < 0 ? "" : path.substring(0, slash);
    if (parent.isEmpty()) {
      if (!tops.contains(path)) {
        throw Drop.Refused.broken("an entry is under no top-level item the drop declared");
      }
      if (!begun.add(path)) {
        throw Drop.Refused.broken("a top-level item came twice");
      }
    } else if (!open.equals(parent) && !open.startsWith(parent + "/")) {
      throw Drop.Refused.broken("an entry came before its folder");
    }
    if (entry.folder() && entry.size() != 0) {
      throw Drop.Refused.broken("a folder came with bytes");
    }
    open = entry.folder() ? path : parent;
    taken++;
  }

  /** Whether every top-level item declared has come. */
  boolean everyTop() {
    return begun.size() == tops.size();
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
   * Whether {@code part} is one name Sail makes: no {@code .} or {@code ..}, NFC, at most {@link
   * #NAME_BYTES} bytes.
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

  private static Drop.Refused unsafe() {
    return new Drop.Refused(FilesRefusal.UNSAFE, "A dropped item has a name Sail does not make.");
  }
}
