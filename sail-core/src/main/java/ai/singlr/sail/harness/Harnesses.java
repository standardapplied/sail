/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import java.util.List;
import java.util.Optional;

/** The harnesses sail knows, and the one it assumes when a project names none. */
public final class Harnesses {

  /** The harness a project gets when its definition names none. */
  public static final Harness DEFAULT = new ClaudeCode();

  private static final List<Harness> ALL = List.of(DEFAULT, new Codex(), new Antigravity());

  private Harnesses() {}

  /** Every known harness, in the order sail lists them. */
  public static List<Harness> all() {
    return ALL;
  }

  /** The names a definition gives every known harness, in the same order. */
  public static List<String> names() {
    return ALL.stream().map(Harness::yamlName).toList();
  }

  /** The harness a definition names {@code yamlName}, or empty if unknown. */
  public static Optional<Harness> find(String yamlName) {
    return ALL.stream().filter(harness -> harness.yamlName().equals(yamlName)).findFirst();
  }

  /**
   * What the agent {@code yamlName} is called wherever a reader sees it: its harness's {@link
   * Harness#displayName()}, or the name itself for an agent this binary does not know.
   */
  public static String displayName(String yamlName) {
    return find(yamlName).map(Harness::displayName).orElse(yamlName);
  }

  /**
   * The harness a definition names {@code yamlName}.
   *
   * @throws IllegalArgumentException if no harness has that name
   */
  public static Harness of(String yamlName) {
    return find(yamlName)
        .orElseThrow(
            () ->
                new IllegalArgumentException(
                    "Unknown agent CLI: '"
                        + yamlName
                        + "'. Known agents: "
                        + String.join(", ", names())
                        + ".\n  Check the install list in the project's agent section."));
  }
}
