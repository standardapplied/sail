/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.store.FdeStore;
import java.util.Collection;
import java.util.List;
import java.util.Objects;

/**
 * The git tokens a save of a template searches it for, of each person who typed in its edit (V5a2):
 * fail-closed. A person the roster no longer holds has no tokens Sail can name (their logins went
 * with them), so a search for theirs would find nothing whatever they left: the save is refused in
 * words, and the edit stays open to discard.
 */
final class TemplateTokens {

  static final String GONE =
      " typed in this template and is no longer on this box's roster, so Sail cannot search it for"
          + " their git tokens and does not save it.";

  private TemplateTokens() {}

  /** The git tokens of person {@code handle}, refused when the roster no longer holds them. */
  static Collection<String> of(FdeStore fdes, String handle) {
    var held = Objects.requireNonNull(fdes, "fdes").byHandle(handle);
    if (held.isEmpty()) {
      throw Remedied.state(
          handle + GONE,
          Remedy.of(
              "Discard the edit. A box admin can look in the template on the box before then, and"
                  + " remove what should not be kept."));
    }
    return List.copyOf(fdes.logins().gitTokens(held.get().id()).values());
  }
}
