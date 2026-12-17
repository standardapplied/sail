/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.nio.charset.StandardCharsets;
import java.util.Locale;
import java.util.Set;
import java.util.regex.Pattern;

/**
 * Normalizes a process's {@code /proc/<pid>/cmdline} into a wire-safe {@link PtyMessage.Program}
 * carrying basenames only. Strips directory paths and leading login-shell dashes, drops flag or
 * credential-like {@code argv1} values (anything starting with {@code '-'} or containing
 * whitespace, {@code '='}, or {@code ':'}), and maps plain interactive shells to {@link
 * PtyMessage.Program#NONE} so the wire reports two empty strings when the shell itself is in front.
 */
public final class ForegroundProgram {

  static final int MAX_TOKEN_LENGTH = 128;
  static final int MAX_CMDLINE_BYTES = 4096;

  private static final Pattern CONTROL = Pattern.compile("[\\x00-\\x1F\\x7F]");
  private static final Pattern UNSAFE_ARG = Pattern.compile("^-|[=:\\s\\x00-\\x1F\\x7F]");
  private static final Pattern WHITESPACE = Pattern.compile("\\s+");
  private static final Set<String> INTERACTIVE_SHELLS =
      Set.of("sh", "bash", "zsh", "fish", "dash", "ash", "ksh", "mksh", "csh", "tcsh");

  private ForegroundProgram() {}

  /**
   * Parses raw NUL-delimited {@code /proc/<pid>/cmdline} bytes into a {@link PtyMessage.Program},
   * or {@code null} when the cmdline is empty/unreadable.
   */
  public static PtyMessage.Program fromCmdline(byte[] cmdline) {
    if (cmdline == null || cmdline.length == 0) {
      return null;
    }
    var firstEnd = indexOfZero(cmdline, 0);
    var rawArgv0 = new String(cmdline, 0, firstEnd, StandardCharsets.UTF_8);
    var rawArgv1 = "";
    if (firstEnd + 1 < cmdline.length) {
      var secondEnd = indexOfZero(cmdline, firstEnd + 1);
      rawArgv1 =
          new String(cmdline, firstEnd + 1, secondEnd - (firstEnd + 1), StandardCharsets.UTF_8);
    }
    return of(rawArgv0, rawArgv1);
  }

  /**
   * Normalizes raw {@code argv0} and {@code argv1} strings into a wire-safe {@link
   * PtyMessage.Program}, or {@code null} when {@code rawArgv0} carries no usable program name.
   */
  public static PtyMessage.Program of(String rawArgv0, String rawArgv1) {
    var argv0 = normalizeArgv0(rawArgv0);
    if (argv0.isEmpty()) {
      return null;
    }
    var argv1 = normalizeArgv1(rawArgv1);
    if (argv1.isEmpty() && INTERACTIVE_SHELLS.contains(argv0.toLowerCase(Locale.ROOT))) {
      return PtyMessage.Program.NONE;
    }
    return new PtyMessage.Program(argv0, argv1);
  }

  private static String normalizeArgv0(String raw) {
    var base = normalizeToken(raw, true);
    var token = base.isEmpty() ? "" : WHITESPACE.split(base, 2)[0];
    return token.indexOf('=') >= 0 || token.indexOf(':') >= 0 ? "" : token;
  }

  private static String normalizeArgv1(String raw) {
    if (raw == null || raw.isEmpty() || UNSAFE_ARG.matcher(raw).find()) {
      return "";
    }
    return normalizeToken(raw, false);
  }

  private static String normalizeToken(String raw, boolean stripLoginDash) {
    if (raw == null || raw.isEmpty()) {
      return "";
    }
    var cleaned = CONTROL.matcher(raw).replaceAll("").trim();
    var end = cleaned.length();
    while (end > 0 && cleaned.charAt(end - 1) == '/') {
      end--;
    }
    if (end == 0) {
      return "";
    }
    var base = cleaned.substring(cleaned.lastIndexOf('/', end - 1) + 1, end);
    if (stripLoginDash && base.startsWith("-")) {
      base = base.substring(1);
    }
    return truncate(base);
  }

  private static String truncate(String value) {
    if (value.length() <= MAX_TOKEN_LENGTH) {
      return value;
    }
    var limit =
        Character.isHighSurrogate(value.charAt(MAX_TOKEN_LENGTH - 1))
            ? MAX_TOKEN_LENGTH - 1
            : MAX_TOKEN_LENGTH;
    return value.substring(0, limit);
  }

  private static int indexOfZero(byte[] bytes, int from) {
    for (var i = from; i < bytes.length; i++) {
      if (bytes[i] == 0) {
        return i;
      }
    }
    return bytes.length;
  }
}
