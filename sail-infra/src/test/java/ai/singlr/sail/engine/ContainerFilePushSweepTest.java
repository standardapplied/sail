/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.regex.Pattern;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;

/**
 * Every {@code incus file} command Sail runs is {@link ContainerFilePush}'s, so each transfer
 * survives Incus closing an idle SFTP server as it reaches it; a class that builds one itself fails
 * on that close. The forms looked for are the argv {@code "incus", "file"}, {@code "file"} after a
 * constant naming the binary, and {@code incus file} in a shell script: quoted in a Java string, as
 * a line of a text block, or anywhere in a script among the resources. A command assembled any
 * other way (an argv built in a loop, a binary named by a variable) is beyond what this sweep can
 * see.
 */
class ContainerFilePushSweepTest {

  private static final Map<Pattern, String> FORMS =
      Map.of(
          Pattern.compile("\"incus\",\\s*\"file\""),
          "List.of(\"incus\", \"file\", \"pull\", container + path, \"-\")",
          Pattern.compile("\\b[A-Z][A-Z0-9_]*,\\s*\"file\""),
          "List.of(INCUS, \"file\", \"push\", source, target)",
          Pattern.compile("\"[^\"\\n]*\\bincus\\s+file\\b"),
          "List.of(\"bash\", \"-c\", \"incus file pull acme/etc/hosts -\")",
          Pattern.compile("(?m)^\\s*(?:sudo\\s+)?incus\\s+file\\b"),
          "\"\"\"\n    incus file push hosts acme/etc/hosts\n    \"\"\"");

  private static final Pattern IN_A_SCRIPT = Pattern.compile("\\bincus\\s+file\\b");

  @Test
  void everyFormTheSweepLooksForIsSeenAndAMentionInADocumentationCommentIsNot() {
    var told = "   * Writes it with {@code incus file push}, avoiding shell injection.";
    for (var form : FORMS.entrySet()) {
      assertTrue(form.getKey().matcher(form.getValue()).find(), form.getValue());
      assertFalse(form.getKey().matcher(told).find(), form.getKey().pattern());
    }
  }

  @Test
  void noClassButTheSeamBuildsAnIncusFileCommand() {
    var building =
        Stream.of("sail-core", "sail-harness", "sail-infra")
            .map(module -> Path.of("..", module, "src", "main", "java"))
            .flatMap(ContainerFilePushSweepTest::files)
            .filter(
                source ->
                    FORMS.keySet().stream().anyMatch(form -> form.matcher(read(source)).find()))
            .map(source -> source.getFileName().toString())
            .toList();

    assertEquals(List.of("ContainerFilePush.java"), building);
  }

  @Test
  void noScriptAmongTheResourcesRunsAnIncusFileCommand() {
    var running =
        Stream.of("sail-core", "sail-harness", "sail-infra")
            .map(module -> Path.of("..", module, "src", "main", "resources"))
            .filter(Files::isDirectory)
            .flatMap(ContainerFilePushSweepTest::files)
            .filter(resource -> IN_A_SCRIPT.matcher(read(resource)).find())
            .toList();

    assertEquals(List.of(), running);
  }

  private static Stream<Path> files(Path root) {
    try (var walk = Files.walk(root)) {
      return walk.filter(Files::isRegularFile).toList().stream();
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
  }

  private static String read(Path source) {
    try {
      return new String(Files.readAllBytes(source), StandardCharsets.ISO_8859_1);
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
  }
}
