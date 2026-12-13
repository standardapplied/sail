/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.util.Objects;

/**
 * The box's side of channels' Environments ({@link Environments}): {@code templates} reads a
 * project's template as this box's builds keep it, {@code resizer} sizes a project's containers,
 * and {@code moves} tells each template this server's builds and doors move.
 */
public record EnvironmentBox(
    EnvironmentTemplates.Reader templates, EnvironmentSizes.Resizer resizer, TemplateMoves moves) {
  public EnvironmentBox {
    Objects.requireNonNull(templates, "templates");
    Objects.requireNonNull(resizer, "resizer");
    Objects.requireNonNull(moves, "moves");
  }
}
