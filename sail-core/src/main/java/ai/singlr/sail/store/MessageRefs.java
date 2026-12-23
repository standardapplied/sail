/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.WorkspaceFiles;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * Structured thing references ({@code @file}, {@code @artifact}, {@code @thread}, {@code @skill})
 * attached to human messages (R2). Stored compactly in {@code messages.refs_json}, omitted on the
 * wire when empty, and expanded server-side under strict principal and channel-confinement checks
 * at turn assembly time.
 */
public final class MessageRefs {

  public static final int MAX_REFS = 20;
  public static final int MAX_ID_CHARS = WorkspaceFiles.MAX_PATH_LENGTH;
  public static final int MAX_SHORT_ID_CHARS = 128;
  public static final int MAX_LABEL_CHARS = 160;

  public enum Kind {
    FILE("file"),
    ARTIFACT("artifact"),
    THREAD("thread"),
    SKILL("skill");

    private final String wire;

    Kind(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<Kind> of(String wire) {
      if (wire == null) {
        return Optional.empty();
      }
      return Arrays.stream(values()).filter(k -> k.wire.equals(wire)).findFirst();
    }

    String validateId(String raw) {
      if (Strings.isBlank(raw)) {
        throw new IllegalArgumentException("ref id is required.");
      }
      return switch (this) {
        case FILE -> WorkspaceFiles.requireSafeWorkspacePath(raw);
        case THREAD -> {
          MessagingLimits.requireThreadId(raw);
          yield raw;
        }
        case ARTIFACT, SKILL -> requireSafeOpaqueId(raw, wire + " ref id");
      };
    }

    private static String requireSafeOpaqueId(String raw, String field) {
      if (raw.length() > MAX_SHORT_ID_CHARS) {
        throw new IllegalArgumentException(
            field + " must be at most " + MAX_SHORT_ID_CHARS + " characters.");
      }
      for (var i = 0; i < raw.length(); i++) {
        var ch = raw.charAt(i);
        if (Character.isWhitespace(ch) || Character.isISOControl(ch)) {
          throw new IllegalArgumentException(
              field + " must not contain whitespace or control chars.");
        }
      }
      return raw;
    }
  }

  public record Ref(Kind kind, String id, String label) {
    public Ref {
      Objects.requireNonNull(kind, "kind");
      Objects.requireNonNull(id, "id");
    }

    public Ref(Kind kind, String id) {
      this(kind, id, null);
    }

    Ref normalized() {
      return new Ref(kind, kind.validateId(id), cleanLabel(label));
    }

    String dedupeKey() {
      return kind.wire() + ":" + id;
    }

    public Map<String, Object> toWire() {
      var map = new LinkedHashMap<String, Object>();
      map.put("kind", kind.wire());
      map.put("id", id);
      if (label != null) {
        map.put("label", label);
      }
      return map;
    }

    private static String cleanLabel(String raw) {
      if (raw == null) {
        return null;
      }
      var trimmed = raw.strip();
      if (trimmed.isEmpty()) {
        return null;
      }
      if (trimmed.length() > MAX_LABEL_CHARS) {
        throw new IllegalArgumentException(
            "ref label must be at most " + MAX_LABEL_CHARS + " characters.");
      }
      for (var i = 0; i < trimmed.length(); i++) {
        if (Character.isISOControl(trimmed.charAt(i))) {
          throw new IllegalArgumentException("ref label must not contain control characters.");
        }
      }
      return trimmed;
    }
  }

  private MessageRefs() {}

  /**
   * Validates and normalizes {@code raw} references, rejecting > {@value #MAX_REFS} items, invalid
   * kinds/ids/paths/labels, and deduplicating identical {@code (kind, id)} pairs in caller order.
   */
  public static List<Ref> clean(List<Ref> raw) {
    if (raw == null || raw.isEmpty()) {
      return List.of();
    }
    if (raw.size() > MAX_REFS) {
      throw new IllegalArgumentException("At most " + MAX_REFS + " refs per message.");
    }
    var seen = new LinkedHashSet<String>();
    var cleaned = new ArrayList<Ref>(raw.size());
    for (var ref : raw) {
      if (ref == null || ref.kind() == null) {
        throw new IllegalArgumentException("Each ref requires a kind.");
      }
      var normalized = ref.normalized();
      if (seen.add(normalized.dedupeKey())) {
        cleaned.add(normalized);
      }
    }
    return List.copyOf(cleaned);
  }

  public static String requireSafeWorkspacePath(String raw) {
    return WorkspaceFiles.requireSafeWorkspacePath(raw);
  }

  public static String encode(List<Ref> refs) {
    if (refs == null || refs.isEmpty()) {
      return null;
    }
    return YamlUtil.dumpJson(toWire(refs));
  }

  public static List<Ref> decode(String json) {
    if (Strings.isBlank(json)) {
      return List.of();
    }
    var rows = YamlUtil.parseList(json);
    var out = new ArrayList<Ref>(rows.size());
    for (var row : rows) {
      var kind = Kind.of(row.get("kind") instanceof String s ? s : null);
      var idRaw = row.get("id") instanceof String s ? s : null;
      var labelRaw = row.get("label") instanceof String s && !s.isBlank() ? s : null;
      if (kind.isPresent() && !Strings.isBlank(idRaw)) {
        out.add(new Ref(kind.get(), idRaw, labelRaw));
      }
    }
    return List.copyOf(out);
  }

  public static List<Map<String, Object>> toWire(List<Ref> refs) {
    if (refs == null || refs.isEmpty()) {
      return List.of();
    }
    return refs.stream().map(Ref::toWire).toList();
  }
}
