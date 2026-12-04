/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.config.YamlUtil;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.net.URISyntaxException;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileSystems;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.TreeMap;
import java.util.regex.Pattern;

/**
 * A line Claude Code 2.1.332 wrote, or was written, in the S0 probes of 2026-11-27, cut whole from
 * its recording: {@code claude-chat/<recording>.<line>.json} is line {@code <line>} of {@code
 * probe/claude/<recording>.jsonl} (the first probe), {@code probe2/claude/<recording>.jsonl} (the
 * second: always rules behind wrappers, the bypass mode, read-deny paths, a subagent's request and
 * Edits freely), {@code probe3/claude/<recording>.jsonl} (the third: Asks first launched as {@code
 * manual}, and the refusals of the room lane's read-deny rules) or {@code
 * probe4/claude/<recording>.jsonl} (the fourth: what a read-deny rule stops, technique by
 * technique), or, for {@code 17} and {@code 17a}, a line of the model probe of 2026-12-04 against
 * 2.1.335 (its {@code initialize} and its answer, whose account, pid, commands and agents, this
 * box's own, are emptied; a model set and one refused), its {@code msg} as it went over the pipe,
 * or for a recording's first line the {@code argv} it ran and the probe's {@code note}.
 */
public final class Recorded {

  /** A cut line's file name: its recording's name, then its line number. */
  private static final Pattern RECORDED = Pattern.compile("(.+)\\.([0-9]+)\\.json");

  private Recorded() {}

  /** Line {@code number} of {@code recording}, as the pipe carried it. */
  public static String line(String recording, int number) {
    var name = "/ai/singlr/sail/engine/claude-chat/" + recording + "." + number + ".json";
    try (var in = Objects.requireNonNull(Recorded.class.getResourceAsStream(name), name)) {
      return new String(in.readAllBytes(), StandardCharsets.UTF_8).strip();
    } catch (IOException unread) {
      throw new UncheckedIOException(unread);
    }
  }

  /** Every recording by its name, each with the lines cut from it, in the order it said them. */
  public static Map<String, List<String>> recordings() {
    try {
      var location =
          Path.of(Recorded.class.getProtectionDomain().getCodeSource().getLocation().toURI());
      if (Files.isDirectory(location)) {
        return recordingsUnder(location);
      }
      try (var jar = FileSystems.newFileSystem(location)) {
        return recordingsUnder(jar.getPath("/"));
      }
    } catch (IOException unread) {
      throw new UncheckedIOException(unread);
    } catch (URISyntaxException unplaced) {
      throw new IllegalStateException(unplaced);
    }
  }

  private static Map<String, List<String>> recordingsUnder(Path root) throws IOException {
    var numbered = new TreeMap<String, TreeMap<Integer, String>>();
    try (var files = Files.list(root.resolve("ai/singlr/sail/engine/claude-chat"))) {
      for (var file : files.toList()) {
        var cut = RECORDED.matcher(file.getFileName().toString());
        if (cut.matches()) {
          numbered
              .computeIfAbsent(cut.group(1), recording -> new TreeMap<>())
              .put(
                  Integer.parseInt(cut.group(2)),
                  Files.readString(file, StandardCharsets.UTF_8).strip());
        }
      }
    }
    var recordings = new LinkedHashMap<String, List<String>>();
    numbered.forEach((recording, lines) -> recordings.put(recording, List.copyOf(lines.values())));
    return recordings;
  }

  /** Line {@code number} of {@code recording}, parsed. */
  public static Map<String, Object> parsed(String recording, int number) {
    return parsed(line(recording, number));
  }

  /** {@code line} parsed as the reader parses one. */
  public static Map<String, Object> parsed(String line) {
    return YamlUtil.parseJsonLine(line, LiveStream.MAX_LINE_CHARS);
  }
}
