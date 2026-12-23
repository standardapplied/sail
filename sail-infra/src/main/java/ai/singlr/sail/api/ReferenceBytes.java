/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.ArtifactKinds;
import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.util.Locale;
import java.util.Set;

/**
 * Pure UTF-8 boundary-safe decoding and binary/Office artifact classification for R2 structured
 * message references ({@link ReferenceExpander}).
 */
final class ReferenceBytes {

  private static final Set<ArtifactKinds.Kind> BINARY_KINDS =
      Set.of(
          ArtifactKinds.Kind.SHEET,
          ArtifactKinds.Kind.SLIDES,
          ArtifactKinds.Kind.PDF,
          ArtifactKinds.Kind.IMAGE);
  private static final Set<String> OFFICE_EXTS =
      Set.of(".docx", ".doc", ".xlsx", ".xls", ".pptx", ".ppt", ".pdf");
  private static final Set<String> TEXT_MIMES =
      Set.of(
          "application/json",
          "application/xml",
          "application/javascript",
          "application/x-yaml",
          "application/yaml");

  private ReferenceBytes() {}

  /**
   * Decodes strictly valid UTF-8 text without NUL bytes; returns {@code null} when the payload is
   * binary or contains invalid UTF-8 sequences.
   */
  static String decodeUtf8Text(byte[] bytes) {
    return bytes == null ? null : decodeUtf8Slice(bytes, 0, bytes.length);
  }

  /**
   * Decodes a head slice cut at an arbitrary byte boundary by dropping any trailing incomplete
   * multi-byte UTF-8 sequence (at most 3 bytes), still rejecting NUL or malformed UTF-8.
   */
  static String decodeUtf8HeadSlice(byte[] bytes) {
    if (bytes == null || bytes.length == 0) {
      return bytes == null ? null : "";
    }
    var end = bytes.length;
    var back = 0;
    while (end > 0 && back < 3 && (bytes[end - 1] & 0xC0) == 0x80) {
      end--;
      back++;
    }
    if (end > 0) {
      var lead = bytes[end - 1] & 0xFF;
      var expected =
          lead >= 0xF0 && lead <= 0xF7
              ? 4
              : lead >= 0xE0 && lead <= 0xEF ? 3 : lead >= 0xC0 && lead <= 0xDF ? 2 : 1;
      if (expected > 1 && back + 1 < expected) {
        end--;
      } else {
        end = bytes.length;
      }
    }
    return decodeUtf8Slice(bytes, 0, end);
  }

  /**
   * Decodes a tail slice cut at an arbitrary byte boundary by skipping up to 3 leading UTF-8
   * continuation bytes ({@code 10xxxxxx}), still rejecting NUL or malformed UTF-8.
   */
  static String decodeUtf8TailSlice(byte[] bytes) {
    if (bytes == null || bytes.length == 0) {
      return bytes == null ? null : "";
    }
    var start = 0;
    while (start < bytes.length && start < 3 && (bytes[start] & 0xC0) == 0x80) {
      start++;
    }
    return decodeUtf8Slice(bytes, start, bytes.length - start);
  }

  private static String decodeUtf8Slice(byte[] bytes, int offset, int length) {
    for (var i = offset; i < offset + length; i++) {
      if (bytes[i] == 0) {
        return null;
      }
    }
    try {
      return StandardCharsets.UTF_8
          .newDecoder()
          .onMalformedInput(CodingErrorAction.REPORT)
          .onUnmappableCharacter(CodingErrorAction.REPORT)
          .decode(ByteBuffer.wrap(bytes, offset, length))
          .toString();
    } catch (CharacterCodingException e) {
      return null;
    }
  }

  /** Whether an artifact's kind/MIME/filename is binary or Office/PDF (metadata summary only). */
  static boolean isBinaryOrOfficeArtifact(
      ArtifactKinds.Kind kind, String mimeType, String filename) {
    if (BINARY_KINDS.contains(kind)) {
      return true;
    }
    var lowerName = filename == null ? "" : filename.toLowerCase(Locale.ROOT);
    var dot = lowerName.lastIndexOf('.');
    if (dot >= 0 && OFFICE_EXTS.contains(lowerName.substring(dot))) {
      return true;
    }
    var lowerMime = mimeType == null ? "" : mimeType.toLowerCase(Locale.ROOT);
    var semi = lowerMime.indexOf(';');
    var baseMime = (semi >= 0 ? lowerMime.substring(0, semi) : lowerMime).strip();
    if (baseMime.startsWith("text/")
        || TEXT_MIMES.contains(baseMime)
        || baseMime.endsWith("+json")
        || baseMime.endsWith("+xml")) {
      return false;
    }
    return kind == ArtifactKinds.Kind.FILE || "application/octet-stream".equals(baseMime);
  }
}
