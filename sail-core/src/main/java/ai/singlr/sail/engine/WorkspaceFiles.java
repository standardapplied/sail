/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.util.Comparator;
import java.util.List;
import java.util.Locale;
import java.util.stream.Stream;

/**
 * Resolves and lists workspace files from the {@code files/} directory convention. A {@code files/}
 * directory the file store writes for a project is pushed path-preserving into {@code ~/workspace/}
 * inside the container during provisioning.
 */
public final class WorkspaceFiles {

  public static final int MAX_PATH_LENGTH = 1024;

  /** A file entry with its host path and path relative to the {@code files/} directory. */
  public record FileEntry(Path hostPath, String relativePath) {}

  private WorkspaceFiles() {}

  /**
   * Validates a workspace-relative file path, rejecting traversal, leading slashes, backslashes,
   * control characters, and Sail/git internal segments ({@code .git}, {@code .sail}, {@code
   * .sail-thread}) case-insensitively.
   */
  public static String requireSafeWorkspacePath(String raw) {
    if (raw == null
        || raw.isBlank()
        || raw.length() > MAX_PATH_LENGTH
        || raw.startsWith("/")
        || raw.indexOf('\\') >= 0) {
      throw new IllegalArgumentException("Invalid relative workspace path.");
    }
    for (var i = 0; i < raw.length(); i++) {
      var ch = raw.charAt(i);
      if (ch < 0x20 || ch == 0x7f || Character.isISOControl(ch)) {
        throw new IllegalArgumentException("Workspace path contains control characters.");
      }
    }
    for (var seg : raw.split("/", -1)) {
      if (seg.isEmpty() || ".".equals(seg) || "..".equals(seg)) {
        throw new IllegalArgumentException("Workspace path must not traverse directories.");
      }
      var lower = seg.toLowerCase(Locale.ROOT);
      if (".git".equals(lower) || ".sail".equals(lower) || ".sail-thread".equals(lower)) {
        throw new IllegalArgumentException("Access to internal workspace metadata is refused.");
      }
    }
    return raw;
  }

  public static int mode(Path file) throws IOException {
    return (int) Files.getAttribute(file, "unix:mode") & 0777;
  }

  public static void mode(Path file, int mode) throws IOException {
    Files.setAttribute(file, "unix:mode", mode, LinkOption.NOFOLLOW_LINKS);
  }

  /**
   * Lists the regular files under the given directory that belong in the workspace, recursively.
   * Returns entries with paths relative to {@code filesDir} using forward slashes. A project's
   * skills ({@link StageSkill#PROJECT_ROOT}) are left out: they are installed where a harness looks
   * for skills, at the launch that fires them, and never copied into the workspace.
   *
   * @return an immutable list of file entries sorted by relative path
   */
  public static List<FileEntry> listFiles(Path filesDir) throws IOException {
    try (Stream<Path> walk = Files.walk(filesDir)) {
      return walk.filter(Files::isRegularFile)
          .map(
              p -> {
                var rel = filesDir.relativize(p);
                var relStr = rel.toString().replace('\\', '/');
                return new FileEntry(p, relStr);
              })
          .filter(entry -> !entry.relativePath().startsWith(StageSkill.PROJECT_ROOT))
          .sorted(Comparator.comparing(FileEntry::relativePath))
          .toList();
    }
  }
}
