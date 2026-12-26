/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import java.util.Arrays;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * Artifact kinds, visibility scopes, filename sanitization, MIME-type inference, and active-content
 * sandboxing classification shared by {@link ArtifactStore} and the HTTP API.
 */
public final class ArtifactKinds {

  public enum Kind {
    DOC("doc"),
    SHEET("sheet"),
    SLIDES("slides"),
    PDF("pdf"),
    HTML("html"),
    CODE("code"),
    IMAGE("image"),
    DATA("data"),
    FILE("file"),
    WIDGET("widget");

    private final String wire;

    Kind(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Kind parse(String raw) {
      if (Strings.isBlank(raw)) {
        throw new IllegalArgumentException("Artifact kind is required.");
      }
      var lower = raw.strip().toLowerCase(Locale.ROOT);
      return Arrays.stream(values())
          .filter(k -> k.wire.equals(lower))
          .findFirst()
          .orElseThrow(
              () ->
                  new IllegalArgumentException(
                      "Artifact kind must be one of: doc, sheet, slides, pdf, html, code, image,"
                          + " data, file, widget."));
    }
  }

  public enum Scope {
    THREAD("thread"),
    CHANNEL("channel"),
    COMPANY("company"),
    PERSON("person");

    private final String wire;

    Scope(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Scope parse(String raw) {
      if (Strings.isBlank(raw)) {
        throw new IllegalArgumentException("Artifact scope is required.");
      }
      var lower = raw.strip().toLowerCase(Locale.ROOT);
      return Arrays.stream(values())
          .filter(s -> s.wire.equals(lower))
          .findFirst()
          .orElseThrow(
              () ->
                  new IllegalArgumentException(
                      "Artifact scope must be one of: thread, channel, company, person."));
    }
  }

  private static final Map<String, String> EXT_TO_MIME =
      Map.ofEntries(
          Map.entry("md", "text/markdown; charset=utf-8"),
          Map.entry("markdown", "text/markdown; charset=utf-8"),
          Map.entry("txt", "text/plain; charset=utf-8"),
          Map.entry(
              "docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document"),
          Map.entry("xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"),
          Map.entry(
              "pptx", "application/vnd.openxmlformats-officedocument.presentationml.presentation"),
          Map.entry("csv", "text/csv; charset=utf-8"),
          Map.entry("tsv", "text/tab-separated-values; charset=utf-8"),
          Map.entry("pdf", "application/pdf"),
          Map.entry("html", "text/html; charset=utf-8"),
          Map.entry("htm", "text/html; charset=utf-8"),
          Map.entry("svg", "image/svg+xml"),
          Map.entry("png", "image/png"),
          Map.entry("jpg", "image/jpeg"),
          Map.entry("jpeg", "image/jpeg"),
          Map.entry("webp", "image/webp"),
          Map.entry("gif", "image/gif"),
          Map.entry("json", "application/json; charset=utf-8"),
          Map.entry("yaml", "text/yaml; charset=utf-8"),
          Map.entry("yml", "text/yaml; charset=utf-8"),
          Map.entry("xml", "application/xml; charset=utf-8"),
          Map.entry("sql", "text/plain; charset=utf-8"),
          Map.entry("java", "text/plain; charset=utf-8"),
          Map.entry("py", "text/plain; charset=utf-8"),
          Map.entry("ts", "text/plain; charset=utf-8"),
          Map.entry("tsx", "text/plain; charset=utf-8"),
          Map.entry("js", "text/plain; charset=utf-8"),
          Map.entry("jsx", "text/plain; charset=utf-8"),
          Map.entry("rs", "text/plain; charset=utf-8"),
          Map.entry("go", "text/plain; charset=utf-8"),
          Map.entry("swift", "text/plain; charset=utf-8"),
          Map.entry("sh", "text/plain; charset=utf-8"),
          Map.entry("css", "text/css; charset=utf-8"));

  private static final Set<String> CODE_EXTS =
      Set.of(
          "java", "py", "ts", "tsx", "js", "jsx", "rs", "go", "swift", "sh", "sql", "css", "c",
          "cpp", "h");

  private ArtifactKinds() {}

  public static String inferMimeType(String filename) {
    var ext = extension(filename);
    return EXT_TO_MIME.getOrDefault(ext, "application/octet-stream");
  }

  public static Kind inferKind(String filename, String mimeType) {
    var ext = extension(filename);
    var mime = mimeType == null ? "" : mimeType.toLowerCase(Locale.ROOT);
    if (ext.equals("pdf") || mime.startsWith("application/pdf")) {
      return Kind.PDF;
    }
    if (ext.equals("xlsx")
        || ext.equals("csv")
        || ext.equals("tsv")
        || mime.contains("spreadsheet")) {
      return Kind.SHEET;
    }
    if (ext.equals("pptx") || mime.contains("presentation")) {
      return Kind.SLIDES;
    }
    if (ext.equals("docx")
        || ext.equals("md")
        || ext.equals("markdown")
        || ext.equals("txt")
        || mime.contains("wordprocessingml")) {
      return Kind.DOC;
    }
    if (ext.equals("html") || ext.equals("htm") || mime.startsWith("text/html")) {
      return Kind.HTML;
    }
    if (mime.startsWith("image/")
        || Set.of("png", "jpg", "jpeg", "webp", "gif", "svg").contains(ext)) {
      return Kind.IMAGE;
    }
    if (ext.equals("json")
        || ext.equals("yaml")
        || ext.equals("yml")
        || ext.equals("xml")
        || ext.equals("parquet")) {
      return Kind.DATA;
    }
    if (CODE_EXTS.contains(ext)) {
      return Kind.CODE;
    }
    return Kind.FILE;
  }

  /** Strips path separators, control/BiDi/non-ASCII chars, and quotes for safe HTTP headers. */
  public static String sanitizeFilename(String raw) {
    if (Strings.isBlank(raw)) {
      throw new IllegalArgumentException("Artifact filename is required.");
    }
    var trimmed = raw.strip();
    var slash = Math.max(trimmed.lastIndexOf('/'), trimmed.lastIndexOf('\\'));
    var base = slash >= 0 ? trimmed.substring(slash + 1) : trimmed;
    var sb = new StringBuilder(base.length());
    for (var i = 0; i < base.length(); i++) {
      var c = base.charAt(i);
      if (c >= 0x20 && c < 0x7f && c != '"' && c != '\\' && c != ';') {
        sb.append(c);
      }
    }
    var clean = sb.toString().strip();
    if (clean.isEmpty() || ".".equals(clean) || "..".equals(clean) || clean.length() > 200) {
      throw new IllegalArgumentException("Invalid artifact filename.");
    }
    return clean;
  }

  public static String sanitizeMimeType(String raw, String filename) {
    if (Strings.isBlank(raw)) {
      return inferMimeType(filename);
    }
    var trimmed = raw.strip();
    if (trimmed.length() > 160) {
      throw new IllegalArgumentException("Invalid artifact MIME type.");
    }
    for (var i = 0; i < trimmed.length(); i++) {
      var c = trimmed.charAt(i);
      if (c < 0x20 || c >= 0x7f) {
        throw new IllegalArgumentException("Invalid artifact MIME type.");
      }
    }
    return trimmed;
  }

  /**
   * Validates that a widget artifact's MIME type is {@code text/html} and normalizes it to {@code
   * text/html; charset=utf-8}.
   */
  public static String normalizeWidgetMimeType(String mimeType) {
    var safe = Strings.isBlank(mimeType) ? "text/html; charset=utf-8" : mimeType.strip();
    var semi = safe.indexOf(';');
    var base = (semi >= 0 ? safe.substring(0, semi) : safe).strip().toLowerCase(Locale.ROOT);
    if (!"text/html".equals(base)) {
      throw new IllegalArgumentException("Widget artifacts must have MIME type text/html.");
    }
    return "text/html; charset=utf-8";
  }

  /**
   * Validates that an optional external artifact {@code source_url} is strictly {@code https://}.
   */
  public static String sanitizeSourceUrl(String raw) {
    if (Strings.isBlank(raw)) {
      return null;
    }
    var trimmed = raw.strip();
    if (trimmed.length() > 2048) {
      throw new IllegalArgumentException("Artifact source_url exceeds 2048 characters.");
    }
    for (var i = 0; i < trimmed.length(); i++) {
      var c = trimmed.charAt(i);
      if (c <= 0x20 || c >= 0x7f) {
        throw new IllegalArgumentException("Artifact source_url contains invalid characters.");
      }
    }
    try {
      var uri = java.net.URI.create(trimmed);
      if (!"https".equalsIgnoreCase(uri.getScheme()) || Strings.isBlank(uri.getHost())) {
        throw new IllegalArgumentException("Artifact source_url must be an https:// URL.");
      }
    } catch (IllegalArgumentException bad) {
      throw new IllegalArgumentException("Artifact source_url must be a valid https:// URL.", bad);
    }
    return trimmed;
  }

  private static String extension(String filename) {
    if (Strings.isBlank(filename)) {
      return "";
    }
    var dot = filename.lastIndexOf('.');
    if (dot < 0 || dot == filename.length() - 1) {
      return "";
    }
    return filename.substring(dot + 1).toLowerCase(Locale.ROOT);
  }
}
