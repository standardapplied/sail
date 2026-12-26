/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import java.util.Arrays;
import java.util.Locale;
import java.util.Optional;
import java.util.Set;

/**
 * Pure path validation, scope parsing, and protected-instruction path classification for Sail
 * Knowledge & Shared Memory.
 */
public final class KnowledgePath {

  public static final int MAX_PATH_CHARS = 512;

  private static final Set<String> ALLOWED_EXTENSIONS =
      Set.of(".md", ".txt", ".csv", ".tsv", ".json", ".jsonl", ".yaml", ".yml", ".toml");

  private static final Set<String> RESERVED_PROTECTED_NAMES =
      Set.of(
          "agents.md",
          "claude.md",
          "gemini.md",
          "skill.md",
          "playbook.md",
          "policy.md",
          "copilot-instructions.md",
          ".cursorrules",
          ".windsurfrules");

  private static final Set<String> RESERVED_PROTECTED_DIRS =
      Set.of(".sail", ".claude", ".codex", ".cursor", ".github", ".vscode", ".agents");

  /** Visibility scope of a Sail Knowledge file. */
  public enum Scope {
    COMPANY("company"),
    CHANNEL("channel"),
    PERSON("person");

    private final String wire;

    Scope(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<Scope> of(String raw) {
      if (Strings.isBlank(raw)) {
        return Optional.empty();
      }
      var normalized = raw.trim().toLowerCase(Locale.ROOT);
      return Arrays.stream(values()).filter(s -> s.wire.equals(normalized)).findFirst();
    }

    public static Scope parse(String raw) {
      return of(raw)
          .orElseThrow(
              () ->
                  new IllegalArgumentException("scope must be 'company', 'channel', or 'person'."));
    }
  }

  private KnowledgePath() {}

  /**
   * Validates and returns a normalized relative POSIX knowledge path (max 512 chars, allowed text
   * extension, no leading/trailing slash, no traversal, no control characters, no {@code .git}).
   */
  public static String validatePath(String raw) {
    if (raw == null || raw.isEmpty() || raw.length() > MAX_PATH_CHARS) {
      throw new IllegalArgumentException(
          "Knowledge path must be 1 to " + MAX_PATH_CHARS + " characters.");
    }
    requireSafePosix(raw, "Knowledge path");
    var segments = raw.split("/", -1);
    var leaf = segments[segments.length - 1].toLowerCase(Locale.ROOT);
    if (!hasAllowedExtension(leaf) && !RESERVED_PROTECTED_NAMES.contains(leaf)) {
      throw new IllegalArgumentException(
          "Knowledge path must use a supported text extension ("
              + String.join(", ", ALLOWED_EXTENSIONS.stream().sorted().toList())
              + ").");
    }
    return raw;
  }

  /** Validates an optional folder prefix filter (trailing slash normalized away). */
  public static String validatePrefix(String raw) {
    if (Strings.isBlank(raw)) {
      return "";
    }
    var trimmed = raw.trim();
    if (trimmed.endsWith("/")) {
      trimmed = trimmed.substring(0, trimmed.length() - 1);
    }
    if (trimmed.isEmpty()) {
      return "";
    }
    if (trimmed.length() > MAX_PATH_CHARS) {
      throw new IllegalArgumentException("Invalid knowledge prefix.");
    }
    requireSafePosix(trimmed, "Knowledge prefix");
    return trimmed;
  }

  /**
   * Returns {@code true} if {@code path} matches a reserved policy or agent-instruction path that
   * no agent may autonomously mutate (even under {@code approval_policy = auto}).
   */
  public static boolean isReservedProtected(String path) {
    if (Strings.isBlank(path)) {
      return false;
    }
    var lower = path.toLowerCase(Locale.ROOT);
    if (lower.startsWith("policies/")) {
      return true;
    }
    var segments = lower.split("/", -1);
    for (var i = 0; i < segments.length; i++) {
      var seg = segments[i];
      if (RESERVED_PROTECTED_DIRS.contains(seg)) {
        return true;
      }
      if (i == segments.length - 1 && RESERVED_PROTECTED_NAMES.contains(seg)) {
        return true;
      }
    }
    return false;
  }

  /** Returns the lowercase file extension (including leading dot), or {@code ""} if none. */
  public static String extensionOf(String path) {
    var slash = path.lastIndexOf('/');
    var dot = path.lastIndexOf('.');
    return dot > slash ? path.substring(dot).toLowerCase(Locale.ROOT) : "";
  }

  /** Convenience delegation to {@link KnowledgeGlob#matches(String, String)}. */
  public static boolean matchesGlob(String path, String glob) {
    return KnowledgeGlob.matches(path, glob);
  }

  /** Convenience delegation to {@link KnowledgeGlob#validate(String)}. */
  public static String validateGlob(String raw) {
    return KnowledgeGlob.validate(raw);
  }

  private static void requireSafePosix(String raw, String label) {
    if (raw.startsWith("/") || raw.endsWith("/") || raw.indexOf('\\') >= 0) {
      throw new IllegalArgumentException(
          label + " must be a relative POSIX path without leading/trailing slashes.");
    }
    for (var i = 0; i < raw.length(); ) {
      var cp = raw.codePointAt(i);
      if (cp < 0x20
          || cp == 0x7f
          || Character.isISOControl(cp)
          || Character.getType(cp) == Character.FORMAT) {
        throw new IllegalArgumentException(
            label + " must not contain control or formatting characters.");
      }
      i += Character.charCount(cp);
    }
    for (var seg : raw.split("/", -1)) {
      if (seg.isEmpty() || ".".equals(seg) || "..".equals(seg)) {
        throw new IllegalArgumentException(
            label + " must not contain empty, '.', or '..' segments.");
      }
      if (".git".equals(seg.toLowerCase(Locale.ROOT))) {
        throw new IllegalArgumentException(label + " must not reference '.git'.");
      }
    }
  }

  private static boolean hasAllowedExtension(String leafLower) {
    var dot = leafLower.lastIndexOf('.');
    return dot > 0 && ALLOWED_EXTENSIONS.contains(leafLower.substring(dot));
  }
}
