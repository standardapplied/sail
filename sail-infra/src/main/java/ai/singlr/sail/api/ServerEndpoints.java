/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import com.sun.net.httpserver.HttpExchange;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * HTTP handlers for company/server metadata ({@code PATCH /v1/server}) and company logo ({@code
 * GET}, {@code PUT}, {@code DELETE /v1/server/logo}).
 */
final class ServerEndpoints {

  private final Sqlite db;
  private final DatabaseCatalog catalog;
  private final StreamLog streamLog;

  ServerEndpoints(Sqlite db, StreamLog streamLog) {
    this.db = Objects.requireNonNull(db, "db");
    this.catalog = new DatabaseCatalog(db);
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
  }

  ApiResponse updateServer(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var name = MessagingRequest.updateServer(JsonBody.readMap(exchange));
    var updated =
        db.transaction(
            () -> {
              catalog.rename(name);
              return new Positioned<>(catalog.metadata(), streamLog.position());
            });
    return serverResponse(updated);
  }

  ApiResponse serverLogo(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var ifNoneMatch = exchange.getRequestHeaders().get("If-None-Match");
    return db.read(
        () -> {
          var etagRaw =
              catalog
                  .logoEtag()
                  .orElseThrow(
                      () -> new ApiException(ErrorCode.NOT_FOUND, "No company logo is set."));
          var seq = streamLog.position();
          var etag = "\"" + etagRaw + "\"";
          if (ifNoneMatchMatches(ifNoneMatch, etag)) {
            return MessagingViews.at(
                new ApiResponse(
                    304,
                    Map.of(),
                    Map.of(
                        "ETag",
                        etag,
                        "Cache-Control",
                        "private, max-age=300",
                        "X-Content-Type-Options",
                        "nosniff")),
                seq);
          }
          var logo = catalog.logo().orElseThrow();
          return MessagingViews.at(
              new ApiResponse(
                  200,
                  Map.of(),
                  Map.of(
                      "Content-Type",
                      "image/png",
                      "Content-Length",
                      Integer.toString(logo.bytes().length),
                      "ETag",
                      etag,
                      "Cache-Control",
                      "private, max-age=300",
                      "X-Content-Type-Options",
                      "nosniff"),
                  new ByteArrayInputStream(logo.bytes())),
              seq);
        });
  }

  ApiResponse putServerLogo(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    if (!isPngContentType(exchange.getRequestHeaders().getFirst("Content-Type"))) {
      throw new ApiException(
          ErrorCode.UNSUPPORTED_MEDIA_TYPE,
          DatabaseCatalog.INVALID_LOGO,
          "Send a PNG image with Content-Type: image/png.");
    }
    var bytes = exchange.getRequestBody().readNBytes(DatabaseCatalog.LOGO_MAX_BYTES + 1);
    if (bytes.length > DatabaseCatalog.LOGO_MAX_BYTES) {
      throw new ApiException(
          ErrorCode.REQUEST_TOO_LARGE,
          "Company logo must be at most 256 KiB.",
          "Upload a PNG image of at most 256 KiB.");
    }
    var updated =
        db.transaction(
            () -> {
              catalog.setLogo(bytes);
              return new Positioned<>(catalog.metadata(), streamLog.position());
            });
    return serverResponse(updated);
  }

  ApiResponse deleteServerLogo(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var updated =
        db.transaction(
            () -> {
              catalog.clearLogo();
              return new Positioned<>(catalog.metadata(), streamLog.position());
            });
    return serverResponse(updated);
  }

  private static ApiResponse serverResponse(Positioned<DatabaseCatalog.Metadata> positioned) {
    var meta = positioned.value();
    return MessagingViews.positioned(
        MessagingObjects.serverObject(meta.id(), meta.name(), meta.logoEtag()), positioned.seq());
  }

  private static boolean isPngContentType(String contentType) {
    if (contentType == null) {
      return false;
    }
    var semicolon = contentType.indexOf(';');
    var mediaType = semicolon >= 0 ? contentType.substring(0, semicolon) : contentType;
    return "image/png".equals(mediaType.strip().toLowerCase(Locale.ROOT));
  }

  private static boolean ifNoneMatchMatches(List<String> headers, String etag) {
    return headers != null
        && headers.stream()
            .flatMap(line -> Arrays.stream(line.split(",")))
            .map(String::strip)
            .anyMatch(
                value -> value.equals("*") || value.equals(etag) || value.equals("W/" + etag));
  }
}
