/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;

/**
 * The tar stream the host writes is what GNU tar reads: a name past ustar's 100 bytes and a size
 * past its eleven octal digits each go in a pax record, and tar lists every entry as written.
 */
class TarStreamTest {

  @TempDir Path dir;

  @Test
  void aSizePastUstarsDigitsGoesInAPaxRecordAndANameWithinItDoesNot() {
    var huge = new PtyMessage.DropEntry("big.iso", false, false, 0, 1L << 33);
    var header = new String(TarStream.header(huge), StandardCharsets.UTF_8);
    assertEquals(3 * TarStream.BLOCK, header.length());
    assertEquals("19 size=8589934592\n", header.substring(TarStream.BLOCK, TarStream.BLOCK + 19));
    assertEquals(
        TarStream.BLOCK,
        TarStream.header(new PtyMessage.DropEntry("a", true, false, -5, 0)).length);
    assertEquals(0, TarStream.padding(1024));
    assertEquals(511, TarStream.padding(1));
  }

  /**
   * A path past ustar's name goes whole in a pax record whose length counts its own digits, even
   * where they carry over, and the ustar name keeps its first 100 bytes; one of exactly 100 bytes
   * needs no record. A folder's header names it with a slash, types it a folder, says it is ustar,
   * and its mode, owner and group are whole octal fields.
   */
  @Test
  void aLongPathGoesWholeInAPaxRecordAndEveryUstarFieldIsWhole() {
    var path =
        "a".repeat(250) + "/" + "b".repeat(250) + "/" + "c".repeat(250) + "/" + "d".repeat(238);
    var header =
        new String(
            TarStream.header(new PtyMessage.DropEntry(path, false, false, 0, 1)),
            StandardCharsets.ISO_8859_1);
    assertEquals(
        "1002 path=" + path + "\n", header.substring(TarStream.BLOCK, TarStream.BLOCK + 1002));
    var ustar = header.substring(header.length() - TarStream.BLOCK);
    assertEquals(path.substring(0, 100), ustar.substring(0, 100));
    assertEquals(
        TarStream.BLOCK,
        TarStream.header(new PtyMessage.DropEntry("n".repeat(100), false, false, 0, 0)).length);
    var folder =
        new String(
            TarStream.header(new PtyMessage.DropEntry("a", true, false, 0, 0)),
            StandardCharsets.ISO_8859_1);
    assertEquals("a/\0", folder.substring(0, 3));
    assertEquals("0000755\0", folder.substring(100, 108));
    assertEquals("0000000\0", folder.substring(108, 116));
    assertEquals("0000000\0", folder.substring(116, 124));
    assertEquals('5', folder.charAt(156));
    assertEquals("ustar\0" + "00", folder.substring(257, 265));
  }

  @Test
  @EnabledOnOs(OS.LINUX)
  void gnuTarListsEveryEntryAsTheHostWroteIt() throws IOException, InterruptedException {
    var deep = "n".repeat(150);
    var archive = new ByteArrayOutputStream();
    archive.writeBytes(TarStream.header(new PtyMessage.DropEntry("docs", true, false, 1, 0)));
    var file = new PtyMessage.DropEntry("docs/" + deep, false, true, 1_700_000_000L, 3);
    archive.writeBytes(TarStream.header(file));
    archive.writeBytes("abc".getBytes(StandardCharsets.UTF_8));
    archive.writeBytes(new byte[TarStream.padding(3)]);
    archive.writeBytes(TarStream.end());
    var tar = Files.write(dir.resolve("drop.tar"), archive.toByteArray());
    var listing =
        new ProcessBuilder("tar", "-tvf", tar.toString(), "--numeric-owner", "--utc")
            .redirectErrorStream(true)
            .start();
    listing.getOutputStream().close();
    String said;
    try (var out = listing.getInputStream()) {
      said = new String(out.readAllBytes(), StandardCharsets.UTF_8);
    }
    listing.waitFor(30, TimeUnit.SECONDS);
    assertEquals(0, listing.exitValue(), said);
    assertEquals(
        "drwxr-xr-x 0/0 0 1970-01-01 00:00 docs/\n"
            + "-rwxr-xr-x 0/0 3 2023-11-14 22:13 docs/"
            + deep
            + "\n",
        said.replaceAll(" +", " "));
  }
}
