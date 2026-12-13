/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.util.Objects;

/**
 * The box's side of channels' Environments ({@link Environments}): {@code templates} reads a
 * project's template as this box's builds keep it, {@code resizer} sizes a project's containers,
 * {@code moves} tells each template this server's builds and doors move, and {@code verbs} runs a
 * channel's template verbs.
 */
public record EnvironmentBox(
    EnvironmentTemplates.Reader templates,
    EnvironmentSizes.Resizer resizer,
    TemplateMoves moves,
    TemplateBox verbs) {
  public EnvironmentBox {
    Objects.requireNonNull(verbs, "verbs");
    Objects.requireNonNull(templates, "templates");
    Objects.requireNonNull(resizer, "resizer");
    Objects.requireNonNull(moves, "moves");
  }
}
