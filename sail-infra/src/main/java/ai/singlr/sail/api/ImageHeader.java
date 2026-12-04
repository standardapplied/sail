/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static java.nio.charset.StandardCharsets.ISO_8859_1;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.Arrays;
import java.util.Set;

/**
 * What an image's own first bytes declare: its kind and its size in pixels, read from the header
 * without decoding the picture. The bytes come from a workspace, so every read is of a claim: one
 * cut short or of no known shape declares nothing.
 */
record ImageHeader(String mediaType, int width, int height) {

  /** The JPEG markers that open a frame, which holds its size. */
  private static final Set<Integer> FRAMES =
      Set.of(
          0xffc0, 0xffc1, 0xffc2, 0xffc3, 0xffc5, 0xffc6, 0xffc7, 0xffc9, 0xffca, 0xffcb, 0xffcd,
          0xffce, 0xffcf);

  /** The JPEG marker that opens the picture's data: no frame follows it. */
  private static final int SCAN = 0xffda;

  /**
   * The header of {@code image}, a PNG, a JPEG, a GIF or a WebP by its first bytes; null for
   * anything else and for one whose header does not hold its size.
   */
  static ImageHeader read(byte[] image) {
    var bytes = ByteBuffer.wrap(image);
    try {
      if (has(image, 0, "\u0089PNG\r\n\u001a\n") && has(image, 12, "IHDR")) {
        return new ImageHeader("image/png", bytes.getInt(16), bytes.getInt(20));
      }
      if (has(image, 0, "ÿØÿ")) {
        return jpeg(bytes);
      }
      bytes.order(ByteOrder.LITTLE_ENDIAN);
      if (has(image, 0, "GIF87a") || has(image, 0, "GIF89a")) {
        return new ImageHeader("image/gif", unsigned(bytes, 6), unsigned(bytes, 8));
      }
      return has(image, 0, "RIFF") && has(image, 8, "WEBP") ? webp(image, bytes) : null;
    } catch (IndexOutOfBoundsException cut) {
      return null;
    }
  }

  /** Whether it declares a picture, each side of at most {@code side} pixels. */
  boolean within(int side) {
    return Math.min(width, height) > 0 && Math.max(width, height) <= side;
  }

  /**
   * A JPEG's size is in its first frame segment: each segment before it is passed by the length it
   * declares, which moves on by two bytes at least, so the walk ends at the frame, at what is no
   * segment, or past the end.
   */
  private static ImageHeader jpeg(ByteBuffer bytes) {
    var at = 2;
    while (true) {
      var marker = unsigned(bytes, at);
      if (FRAMES.contains(marker)) {
        return new ImageHeader("image/jpeg", unsigned(bytes, at + 7), unsigned(bytes, at + 5));
      }
      if (marker >> 8 != 0xff || marker == SCAN) {
        return null;
      }
      at += 2 + unsigned(bytes, at + 2);
    }
  }

  /** A WebP's size by its first chunk: lossy, lossless or extended. */
  private static ImageHeader webp(byte[] image, ByteBuffer bytes) {
    if (has(image, 12, "VP8 ")) {
      return new ImageHeader(
          "image/webp", unsigned(bytes, 26) & 0x3fff, unsigned(bytes, 28) & 0x3fff);
    }
    if (has(image, 12, "VP8L")) {
      var packed = bytes.getInt(21);
      return new ImageHeader("image/webp", (packed & 0x3fff) + 1, (packed >> 14 & 0x3fff) + 1);
    }
    return has(image, 12, "VP8X")
        ? new ImageHeader(
            "image/webp", (bytes.getInt(24) & 0xffffff) + 1, (bytes.getInt(27) & 0xffffff) + 1)
        : null;
  }

  private static int unsigned(ByteBuffer bytes, int at) {
    return bytes.getShort(at) & 0xffff;
  }

  private static boolean has(byte[] image, int at, String word) {
    var expected = word.getBytes(ISO_8859_1);
    return image.length >= at + expected.length
        && Arrays.equals(image, at, at + expected.length, expected, 0, expected.length);
  }
}
