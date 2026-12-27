/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.AccessRefused;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.net.URI;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Shared HTTP exchange runner, error ladder, response writer and query-string parser used by every
 * JSON API router.
 */
final class ApiExchange {

  /** User-facing remedy for unexpected internal server failures (never assumes CLI log access). */
  static final String INTERNAL_REMEDY = "Try again, or tell whoever runs this server.";

  @FunctionalInterface
  interface Dispatch {
    ApiResponse run() throws Exception;
  }

  private ApiExchange() {}

  static void handle(HttpExchange exchange, Dispatch dispatch) throws IOException {
    var abortStream = false;
    try {
      var response = dispatch.run();
      if (response != null) {
        writeSafely(exchange, response);
      }
    } catch (ApiException e) {
      abortStream = writeOrAbort(exchange, ApiResponse.error(e));
    } catch (AccessRefused e) {
      abortStream =
          writeOrAbort(exchange, ApiResponse.error(Refusals.exception(e.refusal()).failure()));
    } catch (IllegalArgumentException e) {
      abortStream =
          writeOrAbort(
              exchange, ApiResponse.error(ApiException.of(ErrorCode.INVALID_REQUEST, e).failure()));
    } catch (Exception e) {
      ApiLog.unexpected(exchange.getRequestMethod() + " " + exchange.getRequestURI().getPath(), e);
      abortStream =
          writeOrAbort(
              exchange,
              ApiResponse.error(
                  e instanceof Remedied
                      ? ApiException.of(ErrorCode.INTERNAL, e).failure()
                      : new Result.Failure<>(
                          ErrorCode.INTERNAL,
                          "sail API request failed.",
                          Remedy.of(INTERNAL_REMEDY),
                          null,
                          e)));
    } catch (Error e) {
      try {
        ApiLog.unexpected(
            exchange.getRequestMethod() + " " + exchange.getRequestURI().getPath(), e);
        if (!(e instanceof OutOfMemoryError)) {
          abortStream =
              writeOrAbort(
                  exchange,
                  ApiResponse.error(
                      new Result.Failure<>(
                          ErrorCode.INTERNAL,
                          "sail API request failed.",
                          Remedy.of(INTERNAL_REMEDY),
                          null,
                          e)));
        }
      } finally {
        if (e instanceof VirtualMachineError) {
          throw e;
        }
      }
    } finally {
      if (!abortStream) {
        exchange.close();
      }
    }
    if (abortStream) {
      throw new IOException("Aborted response after headers were committed.");
    }
  }

  private static boolean writeOrAbort(HttpExchange exchange, ApiResponse response)
      throws IOException {
    if (exchange.getResponseCode() != -1) {
      return true;
    }
    writeSafely(exchange, response);
    return false;
  }

  private static void writeSafely(HttpExchange exchange, ApiResponse response) throws IOException {
    var interrupted = Thread.interrupted();
    try {
      write(exchange, response);
    } finally {
      if (interrupted) {
        Thread.currentThread().interrupt();
      }
    }
  }

  static void write(HttpExchange exchange, ApiResponse response) throws IOException {
    var headers = exchange.getResponseHeaders();
    if (response.status() == 304 || response.status() == 204) {
      for (var entry : response.headers().entrySet()) {
        headers.set(entry.getKey(), entry.getValue());
      }
      exchange.sendResponseHeaders(response.status(), -1);
      return;
    }
    headers.set("Content-Type", "application/json; charset=utf-8");
    for (var entry : response.headers().entrySet()) {
      headers.set(entry.getKey(), entry.getValue());
    }
    if (response.content() != null) {
      try (var input = response.content()) {
        var size = Long.parseLong(response.headers().get("Content-Length"));
        exchange.sendResponseHeaders(response.status(), size == 0 ? -1 : size);
        try (var output = exchange.getResponseBody()) {
          input.transferTo(output);
        }
      }
      return;
    }
    var body =
        YamlUtil.dumpJson(new LinkedHashMap<>(response.body())).getBytes(StandardCharsets.UTF_8);
    exchange.sendResponseHeaders(response.status(), body.length == 0 ? -1 : body.length);
    try (var output = exchange.getResponseBody()) {
      output.write(body);
    }
  }

  static Map<String, String> query(URI uri) {
    var raw = uri.getRawQuery();
    if (Strings.isBlank(raw)) {
      return Map.of();
    }
    var values = new LinkedHashMap<String, String>();
    for (var part : raw.split("&")) {
      var separator = part.indexOf('=');
      var name = separator >= 0 ? part.substring(0, separator) : part;
      var value = separator >= 0 ? part.substring(separator + 1) : "";
      values.put(
          URLDecoder.decode(name, StandardCharsets.UTF_8),
          URLDecoder.decode(value, StandardCharsets.UTF_8));
    }
    return values;
  }
}
