/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.LineDiff;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.store.CheckpointStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.TimeoutException;

/**
 * Owner-only workspace document listing and structured pure-Java redline diff service against git
 * {@code HEAD} or a ZFS checkpoint snapshot.
 */
final class DocumentDiffService {

  static final String NOT_OWNER = "Only this thread's owner may inspect its documents.";
  static final String NOT_RUNNING = "This thread's computer is not running.";
  static final int MAX_DEPTH = 6;
  static final int MAX_SCAN_FILES = 4_000;
  static final int MAX_DIFF_BYTES = 2 * 1024 * 1024;
  private static final int MAX_PATH_LENGTH = 1024;

  enum DocumentKind {
    MARKDOWN("markdown"),
    PDF("pdf"),
    DOCX("docx"),
    TABLE("table"),
    HTML("html"),
    CODE("code"),
    OTHER("other");

    private static final Set<String> MARKDOWN_EXT = Set.of("md", "markdown", "mdx");
    private static final Set<String> DOCX_EXT = Set.of("docx", "doc", "odt", "rtf");
    private static final Set<String> TABLE_EXT = Set.of("csv", "tsv", "xlsx", "xls", "parquet");
    private static final Set<String> HTML_EXT = Set.of("html", "htm");
    private static final Set<String> CODE_EXT =
        Set.of(
            "java", "swift", "ts", "tsx", "js", "jsx", "py", "go", "rs", "c", "h", "cpp", "hpp",
            "rb", "sh", "bash", "zsh", "sql", "json", "yaml", "yml", "toml", "xml", "css", "scss",
            "kt", "scala", "zig", "lua", "php", "cs");

    private final String wire;

    DocumentKind(String wire) {
      this.wire = wire;
    }

    String wire() {
      return wire;
    }

    static DocumentKind classify(String relativePath) {
      var name = DocumentSearch.fileName(relativePath).toLowerCase(Locale.ROOT);
      if (name.equals("dockerfile") || name.equals("makefile")) {
        return CODE;
      }
      var dot = name.lastIndexOf('.');
      if (dot < 0 || dot == name.length() - 1) {
        return OTHER;
      }
      var ext = name.substring(dot + 1);
      if (MARKDOWN_EXT.contains(ext)) {
        return MARKDOWN;
      }
      if (ext.equals("pdf")) {
        return PDF;
      }
      if (DOCX_EXT.contains(ext)) {
        return DOCX;
      }
      if (TABLE_EXT.contains(ext)) {
        return TABLE;
      }
      if (HTML_EXT.contains(ext)) {
        return HTML;
      }
      if (CODE_EXT.contains(ext)) {
        return CODE;
      }
      return OTHER;
    }
  }

  private final MessagingRouter.Stores stores;
  private final MessagingRouter.Turns turns;
  private final CheckpointStore checkpoints;
  private final DocumentBackend backend;
  private final int maxDiffBytes;

  DocumentDiffService(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      CheckpointStore checkpoints,
      DocumentBackend backend) {
    this(stores, turns, checkpoints, backend, MAX_DIFF_BYTES);
  }

  DocumentDiffService(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      CheckpointStore checkpoints,
      DocumentBackend backend,
      int maxDiffBytes) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.turns = Objects.requireNonNull(turns, "turns");
    this.checkpoints = Objects.requireNonNull(checkpoints, "checkpoints");
    this.backend = Objects.requireNonNull(backend, "backend");
    this.maxDiffBytes = maxDiffBytes;
  }

  ApiResponse listDocuments(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, Set.of("q", "limit", "base"));
    var tokens = DocumentSearch.parseQuery(query.get("q"));
    var limit = DocumentSearch.parseLimit(query.get("limit"));
    var hasBase = query.containsKey("base");
    var base = hasBase ? requireBaseParam(query.get("base")) : null;
    var threadId = params.get("thread");
    var running =
        PortalsAndDocs.requireRunning(stores, turns, personId, threadId, NOT_OWNER, NOT_RUNNING);
    Map<String, Object> body;
    if (hasBase) {
      body = listDocumentsSinceBase(running.container(), threadId, base, tokens, limit);
    } else {
      var listing = readListing(running.container());
      PortalsAndDocs.updateChangedFiles(stores, threadId, listing.changedCount());
      body =
          DocumentSearch.listBody(
              listing, tokens, limit, MAX_SCAN_FILES, path -> DocumentKind.classify(path).wire());
    }
    var latest = checkpoints.list(threadId);
    if (!latest.isEmpty()) {
      body.put("latest_checkpoint", latest.getFirst().toMap());
    }
    return MessagingViews.positioned(body, running.seq());
  }

  private static String requireBaseParam(String raw) {
    if (Strings.isBlank(raw)) {
      throw new IllegalArgumentException("base must not be blank.");
    }
    return raw.strip();
  }

  private Map<String, Object> listDocumentsSinceBase(
      String container, String threadId, String base, List<String> tokens, int limit) {
    if ("HEAD".equals(base)) {
      var listing = readListing(container);
      return DocumentBaseListing.changedHeadBody(
          listing, tokens, limit, MAX_SCAN_FILES, path -> DocumentKind.classify(path).wire());
    }
    var checkpoint =
        checkpoints
            .find(threadId, base)
            .orElseThrow(() -> new ApiException(ErrorCode.NOT_FOUND, "Checkpoint not found."));
    var changes =
        runBackend(
                "list changes since checkpoint",
                () ->
                    backend.listChangesSinceSnapshot(
                        container, checkpoint.snapshotName(), MAX_DEPTH, MAX_SCAN_FILES + 1))
            .orElseThrow(
                () ->
                    new ApiException(
                        ErrorCode.NOT_FOUND, "Checkpoint snapshot is no longer available."));
    return DocumentBaseListing.baseListBody(
        base, changes, tokens, limit, path -> DocumentKind.classify(path).wire());
  }

  ApiResponse diffDocument(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, Set.of("path", "base"));
    var path = validateRelativePath(query.get("path"));
    var rawBase = query.get("base");
    var base = Strings.isBlank(rawBase) ? "HEAD" : rawBase.strip();
    var threadId = params.get("thread");
    var running =
        PortalsAndDocs.requireRunning(stores, turns, personId, threadId, NOT_OWNER, NOT_RUNNING);
    var beforeBytes = readBaseline(running.container(), threadId, path, base);
    var afterBytes = readCurrent(running.container(), path);
    if (beforeBytes == null && afterBytes == null) {
      throw new ApiException(ErrorCode.NOT_FOUND, "Document '" + path + "' not found.");
    }
    var body = buildDiffBody(path, base, beforeBytes, afterBytes);
    return MessagingViews.positioned(body, running.seq());
  }

  ApiResponse streamDocumentContent(
      String personId, HttpExchange exchange, Map<String, String> params) {
    return ArtifactsContent.streamDocument(stores, turns, backend, personId, exchange, params);
  }

  static String validateRelativePath(String raw) {
    if (Strings.isBlank(raw)) {
      throw new IllegalArgumentException("path query parameter is required.");
    }
    if (raw.length() > MAX_PATH_LENGTH || raw.startsWith("/") || raw.indexOf('\\') >= 0) {
      throw new IllegalArgumentException("Invalid relative document path.");
    }
    for (var i = 0; i < raw.length(); i++) {
      var ch = raw.charAt(i);
      if (ch < 0x20 || ch == 0x7f) {
        throw new IllegalArgumentException("Document path contains control characters.");
      }
    }
    for (var segment : raw.split("/", -1)) {
      if (segment.isEmpty() || segment.equals(".") || segment.equals("..")) {
        throw new IllegalArgumentException("Document path must not traverse directories.");
      }
    }
    return raw;
  }

  private byte[] readBaseline(String container, String threadId, String path, String base) {
    if ("HEAD".equals(base)) {
      return unwrapRead(() -> backend.readGitHeadFile(container, path, maxDiffBytes));
    }
    var checkpoint =
        checkpoints
            .find(threadId, base)
            .orElseThrow(() -> new ApiException(ErrorCode.NOT_FOUND, "Checkpoint not found."));
    return unwrapRead(
        () -> backend.readSnapshotFile(container, checkpoint.snapshotName(), path, maxDiffBytes));
  }

  private byte[] readCurrent(String container, String path) {
    return unwrapRead(() -> backend.readCurrentFile(container, path, maxDiffBytes));
  }

  @FunctionalInterface
  private interface BackendCall<T> {
    T call() throws IOException, InterruptedException, TimeoutException;
  }

  private byte[] unwrapRead(BackendCall<DocumentBackend.FileRead> call) {
    var read = runBackend("read document", call);
    return switch (read) {
      case DocumentBackend.FileRead.Present(var bytes) -> bytes;
      case DocumentBackend.FileRead.Missing ignored -> null;
      case DocumentBackend.FileRead.TooLarge ignored ->
          throw new ApiException(
              ErrorCode.REQUEST_TOO_LARGE, "Document exceeds the 2 MiB diff size limit.");
    };
  }

  private DocumentBackend.WorkspaceListing readListing(String container) {
    return runBackend(
        "list workspace documents",
        () -> backend.listWorkspaceWithChanges(container, MAX_DEPTH, MAX_SCAN_FILES + 1));
  }

  private static <T> T runBackend(String action, BackendCall<T> call) {
    try {
      return call.call();
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new ApiException(ErrorCode.CONTAINER_ERROR, "Failed to " + action + ".", e);
    } catch (IOException | TimeoutException e) {
      throw new ApiException(ErrorCode.CONTAINER_ERROR, "Failed to " + action + ".", e);
    }
  }

  private static Map<String, Object> buildDiffBody(
      String path, String base, byte[] beforeBytes, byte[] afterBytes) {
    var status = statusOf(beforeBytes, afterBytes);
    var binary =
        (beforeBytes != null && LineDiff.isBinary(beforeBytes))
            || (afterBytes != null && LineDiff.isBinary(afterBytes));
    var body = new LinkedHashMap<String, Object>();
    body.put("path", path);
    body.put("base", base);
    body.put("kind", DocumentKind.classify(path).wire());
    body.put("status", status);
    body.put("binary", binary);
    if (binary) {
      body.put("changed", !status.equals("unchanged"));
      body.put("additions", 0);
      body.put("deletions", 0);
      body.put("hunks", List.of());
      body.put("unified", "");
      return body;
    }
    var beforeText = beforeBytes == null ? null : new String(beforeBytes, StandardCharsets.UTF_8);
    var afterText = afterBytes == null ? null : new String(afterBytes, StandardCharsets.UTF_8);
    var diff = LineDiff.diff(path, beforeText, afterText);
    body.put("changed", diff.changed());
    body.put("additions", diff.additions());
    body.put("deletions", diff.deletions());
    body.put("hunks", diff.hunks().stream().map(DocumentDiffService::hunkToMap).toList());
    body.put("unified", diff.unified());
    return body;
  }

  private static String statusOf(byte[] beforeBytes, byte[] afterBytes) {
    if (beforeBytes == null) {
      return "added";
    }
    if (afterBytes == null) {
      return "deleted";
    }
    return Arrays.equals(beforeBytes, afterBytes) ? "unchanged" : "modified";
  }

  static Map<String, Object> hunkToMap(LineDiff.Hunk hunk) {
    var map = new LinkedHashMap<String, Object>();
    map.put("old_start", hunk.oldStart());
    map.put("old_count", hunk.oldCount());
    map.put("new_start", hunk.newStart());
    map.put("new_count", hunk.newCount());
    map.put("lines", hunk.lines().stream().map(DocumentDiffService::lineToMap).toList());
    return map;
  }

  private static Map<String, Object> lineToMap(LineDiff.DiffLine line) {
    var map = new LinkedHashMap<String, Object>();
    map.put("op", line.op().wire());
    map.put("text", line.text());
    if (line.oldLine() != null) {
      map.put("old_line", line.oldLine());
    }
    if (line.newLine() != null) {
      map.put("new_line", line.newLine());
    }
    return map;
  }
}
