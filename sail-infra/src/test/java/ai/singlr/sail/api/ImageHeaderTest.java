/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import org.junit.jupiter.api.Test;

/**
 * An image's kind and size are read from its own first bytes, which a workspace wrote: each of the
 * four kinds the model reads, and nothing for a header cut short or of no known shape.
 */
class ImageHeaderTest {

  /** The bytes of each part in order: a string as its Latin-1 bytes, an int as one byte. */
  static byte[] bytes(Object... parts) {
    var out = new ByteArrayOutputStream();
    for (var part : parts) {
      if (part instanceof String word) {
        out.writeBytes(word.getBytes(StandardCharsets.ISO_8859_1));
      } else {
        out.write((Integer) part);
      }
    }
    return out.toByteArray();
  }

  /** A PNG's first 24 bytes, {@code width} by {@code height}. */
  static byte[] png(int width, int height) {
    return bytes(
        "\u0089PNG\r\n\u001a\n",
        0,
        0,
        0,
        13,
        "IHDR",
        0,
        0,
        width >> 8,
        width & 0xff,
        0,
        0,
        height >> 8,
        height & 0xff);
  }

  /** A JPEG's start, {@code width} by {@code height}: its application segment, then its frame. */
  static byte[] jpeg(int frame, int width, int height) {
    return bytes(
        0xff,
        0xd8,
        0xff,
        0xe0,
        0,
        16,
        "JFIF",
        0,
        1,
        1,
        0,
        0,
        1,
        0,
        1,
        0,
        0,
        0xff,
        frame,
        0,
        17,
        8,
        height >> 8,
        height & 0xff,
        width >> 8,
        width & 0xff);
  }

  /** A GIF's first 10 bytes. */
  static byte[] gif(String version, int width, int height) {
    return bytes(version, width & 0xff, width >> 8, height & 0xff, height >> 8);
  }

  /** A lossy WebP's first 30 bytes. */
  static byte[] webp(int width, int height) {
    return bytes(
        "RIFF",
        0,
        0,
        0,
        0,
        "WEBPVP8 ",
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0x9d,
        1,
        0x2a,
        width & 0xff,
        width >> 8,
        height & 0xff,
        height >> 8);
  }

  @Test
  void eachKindSaysItsSizeFromItsOwnHeader() {
    assertEquals(new ImageHeader("image/png", 1200, 12000), ImageHeader.read(png(1200, 12000)));
    assertEquals(new ImageHeader("image/jpeg", 640, 480), ImageHeader.read(jpeg(0xc0, 640, 480)));
    assertEquals(new ImageHeader("image/jpeg", 9000, 3), ImageHeader.read(jpeg(0xc2, 9000, 3)));
    assertEquals(
        new ImageHeader("image/gif", 300, 9001), ImageHeader.read(gif("GIF89a", 300, 9001)));
    assertEquals(new ImageHeader("image/gif", 2, 1), ImageHeader.read(gif("GIF87a", 2, 1)));
    assertEquals(new ImageHeader("image/webp", 800, 600), ImageHeader.read(webp(800, 600)));
    assertEquals(
        new ImageHeader("image/webp", 8001, 2),
        ImageHeader.read(
            bytes("RIFF", 0, 0, 0, 0, "WEBPVP8L", 0, 0, 0, 0, 0x2f, 0x40, 0x5f, 0, 0, 0)),
        "lossless: 14 bits of width less one, then 14 of height less one");
    assertEquals(
        new ImageHeader("image/webp", 70000, 3),
        ImageHeader.read(
            bytes(
                "RIFF",
                0,
                0,
                0,
                0,
                "WEBPVP8X",
                10,
                0,
                0,
                0,
                0,
                0,
                0,
                0,
                0x6f,
                0x11,
                1,
                2,
                0,
                0,
                0)),
        "extended: 24 bits of each less one");
  }

  @Test
  void aJpegsSegmentsBeforeItsFrameArePassedByTheirOwnLength() {
    var tables = bytes(0xff, 0xd8, 0xff, 0xc4, 0, 4, 9, 9, 0xff, 0xc1, 0, 17, 8, 0, 5, 0, 7);
    assertEquals(new ImageHeader("image/jpeg", 7, 5), ImageHeader.read(tables), "tables, no frame");
    assertNull(ImageHeader.read(bytes(0xff, 0xd8, 0xff, 0xe0, 0, 2, 9, 9, 0, 17, 8, 0, 5, 0, 7)));
    assertNull(
        ImageHeader.read(bytes(0xff, 0xd8, 0xff, 0xda, 0, 2, 0xff, 0xc0, 0, 17, 8, 0, 5, 0, 7)),
        "the picture's data began with no frame before it");
    assertNull(ImageHeader.read(bytes(0xff, 0xd8, 0xff, 0xe0, 0xff, 0xff)), "past the end");
    assertNull(ImageHeader.read(bytes(0xff, 0xd8, 0xff, 0xc0, 0, 17, 8, 0, 5, 0)), "a frame cut");
  }

  @Test
  void whatIsCutShortOrOfNoKnownShapeSaysNothing() {
    assertNull(ImageHeader.read(new byte[0]));
    assertNull(ImageHeader.read(bytes("not an image at all, only words")));
    assertNull(ImageHeader.read(Arrays.copyOf(png(16, 16), 23)));
    assertNull(
        ImageHeader.read(
            bytes("\u0089PNG\r\n\u001a\n", 0, 0, 0, 13, "IDAT", 0, 0, 0, 1, 0, 0, 0, 1)),
        "a PNG begins with its header chunk");
    assertNull(ImageHeader.read(bytes("\u0089PNG\r\n\u001a\n", 0, 0, 0, 13)));
    assertNull(ImageHeader.read(Arrays.copyOf(gif("GIF89a", 2, 2), 9)));
    assertNull(ImageHeader.read(bytes("GIF90a", 2, 0, 2, 0)));
    assertNull(ImageHeader.read(Arrays.copyOf(webp(2, 2), 29)));
    assertNull(ImageHeader.read(bytes("RIFF", 0, 0, 0, 0, "WAVEfmt ", 0, 0, 0, 0, 0, 0, 0, 0)));
    assertNull(ImageHeader.read(bytes("RIFF", 0, 0, 0, 0, "WEBPALPH", 0, 0, 0, 0, 0, 0, 0, 0)));
    assertNull(ImageHeader.read(bytes("RIFF", 0, 0, 0, 0, "WEB")));
  }

  @Test
  void aPictureIsWithinASideWhenBothOfItsSidesAre() {
    assertTrue(new ImageHeader("image/png", 8000, 8000).within(8000));
    assertTrue(new ImageHeader("image/png", 1, 1).within(8000));
    assertFalse(new ImageHeader("image/png", 8001, 10).within(8000));
    assertFalse(new ImageHeader("image/png", 10, 8001).within(8000));
    assertFalse(new ImageHeader("image/png", 0, 10).within(8000));
    assertFalse(new ImageHeader("image/png", 10, 0).within(8000));
    assertFalse(new ImageHeader("image/png", -1, 10).within(8000), "a size past what an int holds");
  }
}
