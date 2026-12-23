/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.store.MessageRefs;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Pure deterministic, prompt-injection-safe XML tag formatting, escaping, and strict wire {@code
 * refs} list parsing for R2 structured message references ({@link ReferenceExpander}).
 */
final class ReferenceXml {

  private static final Set<String> REF_FIELDS = Set.of("kind", "id", "label");

  record Emitted(String xml, int spentBytes) {}

  private ReferenceXml() {}

  /** Strict parser for optional {@code refs} arrays on create-thread and post-message requests. */
  @SuppressWarnings("unchecked")
  static List<MessageRefs.Ref> parseRequestRefs(Map<String, Object> body) {
    var raw = body.get("refs");
    if (raw == null) {
      return List.of();
    }
    if (!(raw instanceof List<?> list)) {
      throw new IllegalArgumentException("refs must be a list of reference objects.");
    }
    if (list.size() > MessageRefs.MAX_REFS) {
      throw new IllegalArgumentException("At most " + MessageRefs.MAX_REFS + " refs per message.");
    }
    var refs = new ArrayList<MessageRefs.Ref>(list.size());
    for (var item : list) {
      if (!(item instanceof Map<?, ?> rawMap)) {
        throw new IllegalArgumentException("Each ref must be an object with kind and id.");
      }
      MessagingRequest.rejectUnknown(rawMap, REF_FIELDS);
      var map = (Map<String, Object>) rawMap;
      var kindWord = MessagingRequest.requireString(map, "kind");
      var kind =
          MessageRefs.Kind.of(kindWord)
              .orElseThrow(
                  () ->
                      new IllegalArgumentException(
                          "ref kind must be \"file\", \"artifact\", \"thread\", or \"skill\"."));
      refs.add(
          new MessageRefs.Ref(
              kind,
              MessagingRequest.requireString(map, "id"),
              MessagingRequest.optionalString(map, "label")));
    }
    return MessageRefs.clean(refs);
  }

  /** Identical redacted stub emitted for both missing and unauthorized references (zero oracle). */
  static String unavailable(int index, MessageRefs.Ref ref) {
    return "<ref index=\""
        + index
        + "\" kind=\""
        + ref.kind().wire()
        + "\" id=\""
        + escapeAttr(ref.id())
        + "\" available=\"false\"/>";
  }

  static Emitted emitUnavailable(int index, MessageRefs.Ref ref) {
    return new Emitted(unavailable(index, ref), 0);
  }

  /** Formats an available reference with CDATA byte capping and returns post-escape bytes spent. */
  static Emitted emitAvailable(
      int index,
      MessageRefs.Ref ref,
      String title,
      String path,
      String mime,
      Long sizeBytes,
      boolean truncated,
      String body,
      int budget) {
    var capped = ReferenceText.capCdata(new ReferenceText.Clipped(body, truncated), budget);
    var xml =
        available(index, ref, title, path, mime, sizeBytes, capped.truncated(), capped.text());
    var spent =
        capped.text().isEmpty()
            ? 0
            : sanitizeCdata(capped.text()).getBytes(StandardCharsets.UTF_8).length;
    return new Emitted(xml, spent);
  }

  /**
   * Formats an available reference in deterministic canonical attribute order ({@code index},
   * {@code kind}, {@code id}, {@code title}, {@code path}, {@code mime}, {@code size_bytes}, {@code
   * truncated}) with CDATA body escaping so untrusted content can never break out of {@code <ref>}.
   */
  static String available(
      int index,
      MessageRefs.Ref ref,
      String title,
      String path,
      String mime,
      Long sizeBytes,
      boolean truncated,
      String body) {
    var sb = new StringBuilder(128 + (body == null ? 0 : body.length()));
    sb.append("<ref index=\"")
        .append(index)
        .append("\" kind=\"")
        .append(ref.kind().wire())
        .append("\" id=\"")
        .append(escapeAttr(ref.id()))
        .append('"');
    if (!Strings.isBlank(title)) {
      sb.append(" title=\"").append(escapeAttr(title)).append('"');
    }
    if (!Strings.isBlank(path)) {
      sb.append(" path=\"").append(escapeAttr(path)).append('"');
    }
    if (!Strings.isBlank(mime)) {
      sb.append(" mime=\"").append(escapeAttr(mime)).append('"');
    }
    if (sizeBytes != null && sizeBytes >= 0L) {
      sb.append(" size_bytes=\"").append(sizeBytes).append('"');
    }
    if (truncated) {
      sb.append(" truncated=\"true\"");
    }
    if (Strings.isBlank(body)) {
      sb.append("/>");
      return sb.toString();
    }
    sb.append("><![CDATA[").append(sanitizeCdata(body)).append("]]></ref>");
    return sb.toString();
  }

  /** Escapes XML attribute characters and flattens all line breaks / control chars to spaces. */
  static String escapeAttr(String raw) {
    if (raw == null || raw.isEmpty()) {
      return "";
    }
    var sb = new StringBuilder(raw.length());
    for (var i = 0; i < raw.length(); i++) {
      var ch = raw.charAt(i);
      if (ch == '\r' || ch == '\n' || ch == '\t') {
        sb.append(' ');
      } else if (!Character.isISOControl(ch)) {
        switch (ch) {
          case '&' -> sb.append("&amp;");
          case '<' -> sb.append("&lt;");
          case '>' -> sb.append("&gt;");
          case '"' -> sb.append("&quot;");
          case '\'' -> sb.append("&apos;");
          default -> sb.append(ch);
        }
      }
    }
    return sb.toString();
  }

  /**
   * Neutralizes {@code ]]>} sequences and illegal XML 1.0 control chars inside CDATA so untrusted
   * content can never close {@code <![CDATA[...]]>} or inject forged {@code </ref>} tags.
   */
  static String sanitizeCdata(String raw) {
    if (raw == null || raw.isEmpty()) {
      return "";
    }
    var sb = new StringBuilder(raw.length());
    for (var i = 0; i < raw.length(); i++) {
      var ch = raw.charAt(i);
      if (ch == '\n' || ch == '\r' || ch == '\t' || !Character.isISOControl(ch)) {
        sb.append(ch);
      }
    }
    return sb.toString().replace("]]>", "]]]]><![CDATA[>");
  }
}
