/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.YamlUtil;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Map;

public record ApiResponse(
    int status,
    Map<String, Object> body,
    Map<String, String> headers,
    java.io.InputStream content) {

  public ApiResponse {
    headers = Map.copyOf(headers);
  }

  public ApiResponse(int status, Map<String, Object> body) {
    this(status, body, Map.of(), null);
  }

  public ApiResponse(int status, Map<String, Object> body, Map<String, String> headers) {
    this(status, body, headers, null);
  }

  public static ApiResponse file(java.io.InputStream content, long size, String hash) {
    return new ApiResponse(
        200,
        Map.of(),
        Map.of(
            "Content-Type",
            "application/octet-stream",
            "Content-Length",
            Long.toString(size),
            "ETag",
            "\"" + hash + "\""),
        content);
  }

  public ApiResponse withHeader(String name, String value) {
    if (value == null) {
      return this;
    }
    var next = new LinkedHashMap<>(headers);
    next.put(name, value);
    return new ApiResponse(status, body, next, content);
  }

  public static ApiResponse from(Result<?> result) {
    return switch (result) {
      case Result.Success<?> success ->
          new ApiResponse(success.code(), ApiJson.withSchema(success.value()));
      case Result.Failure<?> failure -> error(failure);
    };
  }

  public static ApiResponse fromAccepted(Result<?> result) {
    return switch (result) {
      case Result.Success<?> success -> new ApiResponse(202, ApiJson.withSchema(success.value()));
      case Result.Failure<?> failure -> error(failure);
    };
  }

  public static ApiResponse fromCreated(Result<?> result) {
    return switch (result) {
      case Result.Success<?> success -> new ApiResponse(201, ApiJson.withSchema(success.value()));
      case Result.Failure<?> failure -> error(failure);
    };
  }

  public static ApiResponse ok(Object body) {
    return new ApiResponse(200, ApiJson.withSchema(body));
  }

  /** A change that has nothing to answer: {@code 204}, with no body. */
  public static ApiResponse noContent() {
    return new ApiResponse(204, Map.of());
  }

  public static ApiResponse created(Object body) {
    return new ApiResponse(201, ApiJson.withSchema(body));
  }

  public static ApiResponse error(Result.Failure<?> failure) {
    var response =
        new ApiResponse(
            failure.errorCode().httpCode(),
            ApiJson.withSchema(new ErrorResponse(ApiError.from(failure))));
    return failure.errorCode() == ErrorCode.RATE_LIMITED
        ? response.withHeader("Retry-After", "60")
        : response;
  }

  public static ApiResponse error(ApiException error) {
    var response = error(error.failure());
    return error.retryAfterSeconds() != null
        ? response.withHeader("Retry-After", Long.toString(error.retryAfterSeconds()))
        : response;
  }

  /** Answers {@code exchange} with {@code error} alone: its status and its error envelope. */
  static void sendError(HttpExchange exchange, ApiException error) throws IOException {
    var response = error(error);
    var body =
        YamlUtil.dumpJson(new LinkedHashMap<>(response.body())).getBytes(StandardCharsets.UTF_8);
    var headers = exchange.getResponseHeaders();
    headers.set("Content-Type", "application/json; charset=utf-8");
    for (var entry : response.headers().entrySet()) {
      headers.set(entry.getKey(), entry.getValue());
    }
    exchange.sendResponseHeaders(response.status(), body.length);
    try (var output = exchange.getResponseBody()) {
      output.write(body);
    }
  }
}
