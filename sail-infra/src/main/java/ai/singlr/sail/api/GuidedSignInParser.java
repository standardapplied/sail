/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.util.List;
import java.util.Locale;
import java.util.Optional;
import java.util.Set;
import java.util.regex.Pattern;

/**
 * Pure parser for terminal output emitted by harness login CLIs during server-driven guided sign-in
 * (P6): strips ANSI escape sequences, extracts device-auth one-time user codes, detects paste-code
 * prompts and re-prompts, and extracts sanitized diagnostic errors without echoing submitted codes.
 */
final class GuidedSignInParser {

  private static final int MAX_ERROR_CHARS = 240;
  private static final int SECRET_CHUNK_LEN = 16;

  private static final Pattern ANSI =
      Pattern.compile(
          "\u001b\\][^\u0007\u001b]*(?:\u0007|\u001b\\\\)"
              + "|\u001b\\[[0-?]*[ -/]*[@-~]"
              + "|\u001b[@-Z\\\\-_]");
  private static final Pattern DEVICE_CODE = Pattern.compile("^[A-Z0-9]{3,8}-[A-Z0-9]{3,8}$");

  private static final List<String> PROMPT_MARKERS =
      List.of(
          "paste code here", "paste the authorization code", "paste the code", "and press enter:");

  private static final List<String> NOISE_PREFIXES =
      List.of(
          "signing in…",
          "signing in...",
          "verifying…",
          "verifying...",
          "opening browser",
          "if the browser",
          "follow these steps",
          "open this link",
          "1. open",
          "2. enter");

  private GuidedSignInParser() {}

  /** Strips ANSI OSC, CSI, and 2-byte escape sequences and normalizes CRLF/CR to LF. */
  static String stripAnsi(String raw) {
    if (raw == null || raw.isEmpty()) {
      return "";
    }
    return ANSI.matcher(raw).replaceAll("").replace("\r\n", "\n").replace('\r', '\n');
  }

  /**
   * Extracts the latest standalone one-time device authorization code (e.g. {@code KELM-Y7DXM})
   * from a completed line appearing after {@code url}.
   */
  static Optional<String> extractDeviceCode(String raw, String url) {
    if (raw == null || raw.isEmpty() || url == null || url.isEmpty()) {
      return Optional.empty();
    }
    var clean = stripAnsi(raw);
    var lastNewline = clean.lastIndexOf('\n');
    if (lastNewline < 0) {
      return Optional.empty();
    }
    var completed = clean.substring(0, lastNewline);
    var afterUrlIdx = completed.indexOf(url);
    var searchArea = afterUrlIdx >= 0 ? completed.substring(afterUrlIdx + url.length()) : completed;
    String found = null;
    for (var line : searchArea.split("\n")) {
      var token = line.trim();
      if (DEVICE_CODE.matcher(token).matches()
          && hasUpperLetter(token)
          && !token.equals("ONE-TIME")
          && !token.equals("USER-CODE")) {
        found = token;
      }
    }
    return Optional.ofNullable(found);
  }

  /** Returns whether {@code raw} contains a known paste-code input prompt. */
  static boolean hasCodePrompt(String raw) {
    if (raw == null || raw.isEmpty()) {
      return false;
    }
    var lower = stripAnsi(raw).toLowerCase(Locale.ROOT);
    return PROMPT_MARKERS.stream().anyMatch(lower::contains);
  }

  /**
   * Returns whether {@code deltaSinceSubmit} contains a re-prompt strictly after the echoed input
   * line's first newline (preventing a submitted code from spoofing a prompt marker).
   */
  static boolean hasRepromptAfterEcho(String deltaSinceSubmit) {
    var clean = stripAnsi(deltaSinceSubmit);
    var nl = clean.indexOf('\n');
    return nl >= 0 && hasCodePrompt(clean.substring(nl + 1));
  }

  /**
   * Extracts a single concise, sanitized diagnostic error line from CLI output, filtering out any
   * echoed or wrapped fragment of {@code secrets}, prompt lines, and banner/progress noise.
   */
  static String extractError(String raw, Set<String> secrets, String fallback) {
    var lines = stripAnsi(raw).split("\n");
    for (var rawLine : lines) {
      var line = rawLine.trim();
      if (!line.isEmpty() && !containsSecret(line, secrets) && !isNoiseLine(line)) {
        return clip(line);
      }
    }
    return fallback;
  }

  private static boolean containsSecret(String line, Set<String> secrets) {
    if (secrets == null || secrets.isEmpty()) {
      return false;
    }
    for (var secret : secrets) {
      if (secret.isEmpty()) {
        continue;
      }
      if (line.contains(secret) || secret.contains(line)) {
        return true;
      }
      if (secret.length() >= SECRET_CHUNK_LEN && matchesWrappedFragment(line, secret)) {
        return true;
      }
    }
    return false;
  }

  private static boolean matchesWrappedFragment(String line, String secret) {
    for (var i = 0; i + SECRET_CHUNK_LEN <= secret.length(); i += SECRET_CHUNK_LEN) {
      if (line.contains(secret.substring(i, i + SECRET_CHUNK_LEN))) {
        return true;
      }
    }
    return line.contains(secret.substring(secret.length() - SECRET_CHUNK_LEN));
  }

  private static boolean isNoiseLine(String line) {
    var lower = line.toLowerCase(Locale.ROOT);
    return NOISE_PREFIXES.stream().anyMatch(lower::startsWith) || hasCodePrompt(line);
  }

  private static String clip(String line) {
    var single = line.replaceAll("\\s+", " ").trim();
    return single.length() <= MAX_ERROR_CHARS
        ? single
        : single.substring(0, MAX_ERROR_CHARS - 1).trim() + "…";
  }

  private static boolean hasUpperLetter(String token) {
    return token.chars().anyMatch(ch -> ch >= 'A' && ch <= 'Z');
  }
}
