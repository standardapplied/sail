/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.store.ArtifactKinds;
import ai.singlr.sail.store.ArtifactStore;
import com.sun.net.httpserver.HttpExchange;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * Hardened HTTP binary content responder supporting {@code ETag}/{@code If-None-Match} (304), RFC
 * 7233 single byte ranges ({@code 206 Partial Content} / {@code 416 Range Not Satisfiable}), {@code
 * X-Content-Type-Options: nosniff}, and {@code Content-Security-Policy: sandbox}.
 */
final class ArtifactsContent {

  private static final String CACHE_CONTROL = "private, max-age=3600, immutable";
  private static final String WIDGET_CACHE_CONTROL = "private, no-cache";
  static final String WIDGET_CSP =
      "sandbox allow-scripts; default-src 'none'; base-uri 'none';"
          + " script-src 'unsafe-inline'; style-src 'unsafe-inline';"
          + " img-src data: blob:; font-src data:; connect-src 'none'; form-action 'none';"
          + " frame-ancestors 'none'";
  private static final Set<String> INLINE_SAFE_MIMES =
      Set.of(
          "application/pdf",
          "application/json",
          "image/png",
          "image/jpeg",
          "image/gif",
          "image/webp",
          "text/plain",
          "text/markdown",
          "text/csv");

  private record ByteRange(long start, long end) {
    long length() {
      return end - start + 1L;
    }
  }

  private ArtifactsContent() {}

  static ApiResponse artifactResponse(
      ArtifactStore.Artifact artifact,
      ArtifactStore store,
      HttpExchange exchange,
      boolean forceDownload) {
    var etag = "\"" + artifact.contentHash() + "\"";
    var cacheControl =
        artifact.kind() == ArtifactKinds.Kind.WIDGET ? WIDGET_CACHE_CONTROL : CACHE_CONTROL;
    if (etagMatches(exchange.getRequestHeaders().getFirst("If-None-Match"), etag)) {
      return new ApiResponse(
          304, Map.of(), Map.of("ETag", etag, "Cache-Control", cacheControl), null);
    }
    var rangeHeader = exchange.getRequestHeaders().getFirst("Range");
    var size = artifact.sizeBytes();
    if (!Strings.isBlank(rangeHeader)) {
      var parsed = parseSingleByteRange(rangeHeader.strip(), size);
      if (parsed == null) {
        return new ApiResponse(
            416,
            ApiJson.withSchema(
                new ErrorResponse(
                    new ApiError(
                        "RANGE_NOT_SATISFIABLE", "Requested byte range is invalid.", null))),
            Map.of("Content-Range", "bytes */" + size),
            null);
      }
      var headers =
          contentHeaders(
              artifact.kind(),
              artifact.mimeType(),
              artifact.filename(),
              parsed.length(),
              forceDownload);
      headers.put("ETag", etag);
      headers.put("Cache-Control", cacheControl);
      headers.put("Accept-Ranges", "bytes");
      headers.put("Content-Range", "bytes " + parsed.start() + "-" + parsed.end() + "/" + size);
      var stream = store.blobs().openRange(artifact.contentHash(), parsed.start(), parsed.length());
      return new ApiResponse(206, Map.of(), headers, stream);
    }
    var headers =
        contentHeaders(
            artifact.kind(), artifact.mimeType(), artifact.filename(), size, forceDownload);
    headers.put("ETag", etag);
    headers.put("Cache-Control", cacheControl);
    headers.put("Accept-Ranges", "bytes");
    return new ApiResponse(200, Map.of(), headers, store.blobs().open(artifact.contentHash()));
  }

  static ApiResponse streamDocument(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      DocumentBackend backend,
      String personId,
      HttpExchange exchange,
      Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, Set.of("path", "download"));
    var path = ai.singlr.sail.engine.BoundedFileStream.requireSafeWorkspacePath(query.get("path"));
    var download =
        "1".equals(query.get("download")) || "true".equalsIgnoreCase(query.get("download"));
    var running =
        PortalsAndDocs.requireRunning(
            stores,
            turns,
            personId,
            params.get("thread"),
            DocumentDiffService.NOT_OWNER,
            DocumentDiffService.NOT_RUNNING);
    DocumentBackend.FileStream opened;
    try {
      opened = backend.openCurrentFile(running.container(), path, ArtifactStore.MAX_ARTIFACT_BYTES);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new ApiException(ErrorCode.CONTAINER_ERROR, "Interrupted streaming document.", e);
    } catch (java.io.IOException | java.util.concurrent.TimeoutException e) {
      throw new ApiException(ErrorCode.CONTAINER_ERROR, "Failed to stream document.", e);
    }
    return switch (opened) {
      case DocumentBackend.FileStream.Missing ignored ->
          throw new ApiException(ErrorCode.NOT_FOUND, "Document '" + path + "' not found.");
      case DocumentBackend.FileStream.TooLarge ignored ->
          throw new ApiException(
              ErrorCode.REQUEST_TOO_LARGE, "Document exceeds the 50 MiB streaming limit.");
      case DocumentBackend.FileStream.Present present ->
          rawDocumentResponse(path, present, download);
    };
  }

  static ApiResponse rawDocumentResponse(
      String path, DocumentBackend.FileStream.Present present, boolean forceDownload) {
    var slash = path.lastIndexOf('/');
    var filename = ArtifactKinds.sanitizeFilename(slash >= 0 ? path.substring(slash + 1) : path);
    var mimeType = ArtifactKinds.inferMimeType(filename);
    var headers = contentHeaders(null, mimeType, filename, present.sizeBytes(), forceDownload);
    headers.put("Cache-Control", "no-store");
    return new ApiResponse(200, Map.of(), headers, present.stream());
  }

  private static Map<String, String> contentHeaders(
      ArtifactKinds.Kind kind,
      String mimeType,
      String filename,
      long contentLength,
      boolean forceDownload) {
    var headers = new LinkedHashMap<String, String>();
    headers.put("Content-Type", mimeType);
    headers.put("Content-Length", Long.toString(contentLength));
    headers.put("X-Content-Type-Options", "nosniff");
    var isInlineWidget = kind == ArtifactKinds.Kind.WIDGET && !forceDownload;
    headers.put("Content-Security-Policy", isInlineWidget ? WIDGET_CSP : "sandbox");
    if (isInlineWidget) {
      headers.put("Referrer-Policy", "no-referrer");
      headers.put("Cross-Origin-Resource-Policy", "same-origin");
    }
    var semi = mimeType.indexOf(';');
    var baseMime =
        (semi >= 0 ? mimeType.substring(0, semi) : mimeType).strip().toLowerCase(Locale.ROOT);
    var disposition =
        isInlineWidget || (!forceDownload && INLINE_SAFE_MIMES.contains(baseMime))
            ? "inline"
            : "attachment";
    var safeName = filename.replace("\"", "_").replace("\\", "_");
    headers.put("Content-Disposition", disposition + "; filename=\"" + safeName + "\"");
    return headers;
  }

  private static boolean etagMatches(String header, String etag) {
    if (Strings.isBlank(header)) {
      return false;
    }
    for (var token : header.split(",")) {
      var trimmed = token.strip();
      if ("*".equals(trimmed) || etag.equals(trimmed) || ("W/" + etag).equals(trimmed)) {
        return true;
      }
    }
    return false;
  }

  private static ByteRange parseSingleByteRange(String header, long totalSize) {
    if (totalSize <= 0L
        || !header.toLowerCase(Locale.ROOT).startsWith("bytes=")
        || header.indexOf(',') >= 0) {
      return null;
    }
    var spec = header.substring("bytes=".length()).strip();
    var dash = spec.indexOf('-');
    if (dash < 0) {
      return null;
    }
    var left = spec.substring(0, dash).strip();
    var right = spec.substring(dash + 1).strip();
    if (left.startsWith("+") || right.startsWith("+")) {
      return null;
    }
    try {
      if (left.isEmpty()) {
        var suffix = Long.parseLong(right);
        if (suffix <= 0L) {
          return null;
        }
        var start = Math.max(0L, totalSize - suffix);
        return new ByteRange(start, totalSize - 1L);
      }
      var start = Long.parseLong(left);
      if (start < 0L || start >= totalSize) {
        return null;
      }
      var end = right.isEmpty() ? totalSize - 1L : Math.min(Long.parseLong(right), totalSize - 1L);
      return end < start ? null : new ByteRange(start, end);
    } catch (NumberFormatException bad) {
      return null;
    }
  }
}
