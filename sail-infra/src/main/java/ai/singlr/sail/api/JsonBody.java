/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.YamlUtil;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.Map;

public final class JsonBody {

  private static final int MAX_BYTES = 66 * 1024;

  private JsonBody() {}

  public static Map<String, Object> readMap(HttpExchange exchange) throws IOException {
    return readMap(exchange, MAX_BYTES);
  }

  public static Map<String, Object> readMap(HttpExchange exchange, int maxBytes)
      throws IOException {
    var contentType = exchange.getRequestHeaders().getFirst("Content-Type");
    if (contentType != null && !contentType.toLowerCase().startsWith("application/json")) {
      throw new ApiException(
          ErrorCode.UNSUPPORTED_MEDIA_TYPE,
          "Requests with a body must use application/json.",
          "Set Content-Type to application/json.");
    }
    var bytes = exchange.getRequestBody().readNBytes(maxBytes + 1);
    if (bytes.length > maxBytes) {
      throw new ApiException(
          ErrorCode.REQUEST_TOO_LARGE, "Request body is too large.", "Send a smaller JSON body.");
    }
    if (bytes.length == 0) {
      return Map.of();
    }
    try {
      return YamlUtil.parseMap(new String(bytes, StandardCharsets.UTF_8));
    } catch (RuntimeException e) {
      throw new ApiException(ErrorCode.INVALID_JSON, "Request body is not valid JSON.", e);
    }
  }

  public static Boolean optionalBoolean(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw == null) {
      return null;
    }
    if (!(raw instanceof Boolean value)) {
      throw new IllegalArgumentException(field + " must be true or false.");
    }
    return value;
  }
}
