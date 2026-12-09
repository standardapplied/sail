/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

/**
 * The words of one agent turn, taken a fragment at a time: the one rule by which the words streamed
 * while it works and the text stored when it ends are joined, so the two read the same. A fragment
 * that starts a paragraph is set off from the words before it by a blank line; the mark is kept
 * when the fragment that carries it is empty, as a harness sends it when a block opens, and spent
 * on the next words.
 */
public final class TurnText {

  private boolean said;
  private boolean paragraph;

  /** What {@code text} adds to the turn's words: itself, a blank line first when it opens one. */
  public String piece(String text, boolean newParagraph) {
    paragraph |= newParagraph;
    if (text == null || text.isEmpty()) {
      return "";
    }
    var piece = said && paragraph ? "\n\n" + text : text;
    said = true;
    paragraph = false;
    return piece;
  }
}
