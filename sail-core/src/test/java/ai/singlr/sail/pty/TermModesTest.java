/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertAll;
import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.access.baseline.GoldenFiles;
import ai.singlr.sail.config.YamlUtil;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import org.junit.jupiter.api.Test;

class TermModesTest {

  private static final long WIDE = 1 << 20;

  /**
   * Each stream and the restore of the modes it leaves, as libghostty-vt keeps them. The kit's
   * {@code ModeRestoreTests} reads the pairs ({@code modes/restores.json}) and holds a terminal fed
   * the stream to one fed the restore, key, mouse, paste, screen and flags alike.
   */
  private static final Map<String, String> RESTORES = corpus();

  private static Map<String, String> corpus() {
    var pairs = new LinkedHashMap<String, String>();
    pairs.put("\u001b[?2004h\u001b[>1u", "\u001b[?2004h\u001b[>1u");
    pairs.put("\u001b[?1000;1006h\u001b[?1004h\u001b[?1h\u001b=", "\u001b[?1;66;1004;1000;1006h");
    pairs.put("\u001b[?1002h\u001b[?1000h\u001b[?1015h\u001b[?1006h", "\u001b[?1000;1006h");
    pairs.put("\u001b[?1003h\u001b[?1000l\u001b[?1006h\u001b[?1005l", "");
    pairs.put("\u001b[?1007l\u001b[?2031h\u001b[?2048h", "\u001b[?2031;2048h\u001b[?1007l");
    pairs.put("\u001b[>4;2m", "\u001b[>4;2m");
    pairs.put("\u001b[>4;2m\u001b[?66h\u001b[!p\u001b[?1h", "\u001b[?1h");
    pairs.put("\u001b[>4;2m\u001b[>1;2m", "");
    pairs.put("\u001b[>4;2m\u001b[>4n", "");
    pairs.put("\u001b[>1u\u001b[?1049h\u001b[>5u\u001b[=2;2u", "\u001b[>1u\u001b[?1049h\u001b[>7u");
    pairs.put(
        "\u001b[>1u\u001b[?1049h\u001b[>5u\u001b[?1049l",
        "\u001b[>1u\u001b[?47h\u001b[>5u\u001b[?47l");
    pairs.put(
        "\u001b[>1u\u001b[>2u\u001b[>3u\u001b[>4u\u001b[>5u\u001b[>6u\u001b[>7u\u001b[>8u\u001b[>9u"
            + "\u001b[<2u",
        "\u001b[>2u\u001b[>3u\u001b[>4u\u001b[>5u\u001b[>6u\u001b[>7u");
    pairs.put("\u001b[>3u\u001b[>2u\u001b[<8u\u001b[>1u", "\u001b[>1u");
    pairs.put(
        "\u001b[>3u\u001b[=99u\u001b[>99u\u001b[=1;3u\u001b[=1;4u\u001b[=1;0u\u001b[<0u",
        "\u001b[>2u");
    pairs.put(
        "\u001b[>3u\u001b[>4u\u001b[>5;u\u001b[<1;5u\u001b[=;2u\u001b[=1;1;5u\u001b[>2;5u\u001b[>99;1u",
        "\u001b[>3u\u001b[>1u\u001b[>0u\u001b[>0u");
    pairs.put("\u001b[>3u\u001b[>4u\u001b[<3;u", "");
    pairs.put("\u001b[=5u\u001b[=2;2u", "\u001b[>7u");
    pairs.put("\u001b[?2004h\u001b[>1u\u001bc\u001b[?1h", "\u001b[?1h");
    pairs.put(
        "\u001b]0;title\u0007\u001b[?2004h\u001bP+q\u001b\\\u001b[?1:2h\u001b[?1004\u0018h\u001b[?47h",
        "\u001b[?2004h\u001b[?47h");
    pairs.put("\u001b[?1049h\u001b[?47l\u001b[>2u", "\u001b[>2u");
    pairs.put(
        "\u001b[?1;;2004h\u001b[?20\u001b[?1004h\u001b(B\u001b[4h\u001b[ q",
        "\u001b[?1;1004;2004h");
    pairs.put("\u001b[?2004\u00e9h\u001b[?1004h", "\u001b[?1004;2004h");
    pairs.put("\u001b[?2004h\u001b\u00e9c", "");
    pairs.put("\u001b[?" + "1;".repeat(TermModes.MAX_PARAMS - 1) + "2004h", "\u001b[?1;2004h");
    pairs.put("\u001b[?2004h\u001b\u0007c", "");
    pairs.put("\u001b[?" + "1;".repeat(TermModes.MAX_PARAMS) + "2004h", "");
    pairs.put("\u001b[2004?h\u001b[?1004h", "\u001b[?1004h");
    pairs.put("\u001b[?2004h\u001b\u007fc", "");
    pairs.put("\u001b[?2004h\u001b(\u007fc", "\u001b[?2004h");
    pairs.put("\u001b]0;\u001b[?2004h\u0007", "\u001b[?2004h");
    pairs.put("\u001b]0;[?1004h\u0007\u001bP$q[?1h\u001b\\", "");
    pairs.put("\u001bP1$r\u001b[?1004h\u001b\\", "\u001b[?1004h");
    pairs.put("\u001b_G\u001b[>1u\u001b\\", "\u001b[>1u");
    pairs.put("\u001b[>q\u001b[?u\u001b[>c\u001b[<1q\u001b[=1q\u001b[?1$p", "");
    return pairs;
  }

  private static TermModes fed(String stream) {
    var modes = new TermModes(WIDE);
    var bytes = stream.getBytes(StandardCharsets.UTF_8);
    modes.feed(0, bytes, bytes.length);
    return modes;
  }

  private static String restoredAtTheEnd(String stream) {
    return restored(fed(stream), stream.getBytes(StandardCharsets.UTF_8).length);
  }

  private static String restored(TermModes modes, long offset) {
    return new String(modes.restore(offset), StandardCharsets.US_ASCII);
  }

  @Test
  void eachStreamIsRestoredAsTheClientsTerminalKeepsItsModes() {
    assertAll(
        RESTORES.entrySet().stream()
            .map(
                pair ->
                    () ->
                        assertEquals(
                            pair.getValue(), restoredAtTheEnd(pair.getKey()), pair.getKey())));
    var golden =
        RESTORES.entrySet().stream()
            .map(
                pair ->
                    new TreeMap<>(
                        Map.of(
                            "stream",
                            pair.getKey(),
                            "restore",
                            pair.getValue(),
                            "leave",
                            left(pair.getKey()))))
            .toList();
    GoldenFiles.check(
        Path.of("..", "clients", "SailKit", "Tests", "Goldens", "modes"),
        new TreeMap<>(Map.of("restores.json", YamlUtil.dumpJsonPretty(golden) + "\n")));
  }

  @Test
  void aSequenceSplitAcrossReadsIsReadAsOne() {
    for (var stream : RESTORES.keySet()) {
      var bytes = stream.getBytes(StandardCharsets.UTF_8);
      for (var cut = 0; cut <= bytes.length; cut++) {
        var modes = new TermModes(WIDE);
        modes.feed(0, bytes, cut);
        var rest = Arrays.copyOfRange(bytes, cut, bytes.length);
        modes.feed(cut, rest, rest.length);
        assertEquals(
            RESTORES.get(stream), restored(modes, bytes.length), stream + " cut at " + cut);
      }
    }
  }

  /**
   * A replay that starts at an offset gets the modes in force there: what the replay itself sets
   * later is not restored ahead of it, and one that starts inside a sequence gets the modes before
   * it.
   */
  @Test
  void theModesRestoredAreThoseInForceWhereTheReplayStarts() {
    var stream = "ab\u001b[?2004hcd\u001b[>1u\u001b[?2004l";
    var modes = fed(stream);
    assertEquals("", restored(modes, 0));
    assertEquals("", restored(modes, 9), "inside the sequence that sets it");
    assertEquals("\u001b[?2004h", restored(modes, 10));
    assertEquals("\u001b[?2004h", restored(modes, 16));
    assertEquals("\u001b[?2004h\u001b[>1u", restored(modes, 17));
    assertEquals("\u001b[>1u", restored(modes, stream.length()));
  }

  /**
   * The changes are kept back to the window and at most {@link TermModes#MAX_CHANGES} of them, with
   * the modes in force before the oldest kept: a replay from before it restores those, so a shell
   * turning bracketed paste on and off at every prompt never costs the flags a long-lived program
   * pushed once.
   */
  @Test
  void theModesBeforeTheOldestChangeKeptAreKeptWithIt() {
    var modes = new TermModes(100);
    var set = "\u001b[?2004h".getBytes(StandardCharsets.UTF_8);
    modes.feed(0, set, set.length);
    var text = "x".repeat(1000).getBytes(StandardCharsets.UTF_8);
    modes.feed(set.length, text, text.length);
    assertEquals(
        "\u001b[?2004h", restored(modes, 1000), "the modes in force at the window's start");
    assertEquals("\u001b[?2004h", restored(modes, 0), "and before it");

    var prompts = new TermModes(WIDE);
    var push = "\u001b[>1u".getBytes(StandardCharsets.UTF_8);
    prompts.feed(0, push, push.length);
    var prompt = "\u001b[?2004h$ \u001b[?2004l".getBytes(StandardCharsets.UTF_8);
    var offset = (long) push.length;
    for (var i = 0; i < TermModes.MAX_CHANGES; i++) {
      prompts.feed(offset, prompt, prompt.length);
      offset += prompt.length;
    }
    assertEquals("\u001b[>1u", restored(prompts, 0), "before every change kept");
    assertEquals("\u001b[?2004h\u001b[>1u", restored(prompts, offset - 2 - 8));
    assertEquals("\u001b[>1u", restored(prompts, offset));
  }

  /**
   * What a terminal that showed the stream is sent to leave its modes: popped as deep as pushed,
   * the alternate screen left, the rest reset; the kit holds every stream's to a fresh terminal.
   */
  @Test
  void leavingTakesOffWhatTheStreamSet() {
    assertEquals("", left(""));
    assertEquals("\u001b[<1u\u001b[?2004l", left("\u001b[?2004h\u001b[>1u"));
    assertEquals(
        "\u001b[<1u\u001b[?1049l\u001b[<2u\u001b[>4m\u001b[?1000;1006l\u001b[?1007h",
        left(
            "\u001b[>1u\u001b[>3u\u001b[?1000;1006h\u001b[>4;2m\u001b[?1007l\u001b[?1049h\u001b[>5u"));
    assertEquals("\u001b[?47h\u001b[<1u\u001b[?47l", left("\u001b[?1049h\u001b[>5u\u001b[?1049l"));
  }

  private static String left(String stream) {
    return new String(fed(stream).leave(), StandardCharsets.US_ASCII);
  }

  @Test
  void restoringTheDefaultsIsNothing() {
    for (var stream :
        List.of("", "plain text\r\n", "\u001b[?2004h\u001b[?2004l", "\u001b[>1u\u001b[<u")) {
      assertEquals("", restoredAtTheEnd(stream), stream);
    }
  }
}
