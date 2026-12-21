/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.WebauthnConfig;
import ai.singlr.sail.config.YamlUtil;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Serves Apple Associated Domains metadata ({@code /.well-known/apple-app-site-association}) as
 * {@code application/json} with HTTP {@code 200} and no redirect so iOS and macOS bind Sail
 * passkeys directly to this host without relying on an external static site. Supports both {@code
 * GET} and {@code HEAD}.
 */
final class WellKnownHandler implements HttpHandler, RouteTable {

  static final String AASA_PATH = "/.well-known/apple-app-site-association";

  private static final String GET = "GET";
  private static final String HEAD = "HEAD";
  private static final Gate AASA_GATE = Gate.unauthenticated("Apple Associated Domains manifest");

  private final List<Route<byte[]>> routes;

  WellKnownHandler(List<String> appleAppIds) {
    var apps =
        appleAppIds == null || appleAppIds.isEmpty()
            ? List.of(WebauthnConfig.DEFAULT_APPLE_APP_ID)
            : List.copyOf(appleAppIds);
    var body = new LinkedHashMap<String, Object>();
    body.put("webcredentials", Map.of("apps", apps));
    var json = YamlUtil.dumpJson(body).getBytes(StandardCharsets.UTF_8);
    this.routes =
        List.of(
            new Route<>(GET, AASA_PATH, AASA_GATE, json),
            new Route<>(HEAD, AASA_PATH, AASA_GATE, json));
  }

  @Override
  public List<Route<?>> routes() {
    return List.copyOf(routes);
  }

  @Override
  public void handle(HttpExchange exchange) throws IOException {
    try {
      var method = exchange.getRequestMethod();
      switch (RouteTable.serve(routes, method, exchange.getRequestURI().getPath())) {
        case RouteTable.Served.Match<byte[]>(var route, _) ->
            send(
                exchange,
                200,
                "application/json",
                "public, max-age=3600",
                route.handler(),
                HEAD.equals(method));
        case RouteTable.Served.NotFound<byte[]> none
            when GET.equals(method) || HEAD.equals(method) ->
            send(
                exchange,
                404,
                "text/plain; charset=utf-8",
                "no-store",
                "Not Found".getBytes(StandardCharsets.UTF_8),
                HEAD.equals(method));
        default ->
            send(
                exchange,
                405,
                "text/plain; charset=utf-8",
                "no-store",
                "Method Not Allowed".getBytes(StandardCharsets.UTF_8),
                false);
      }
    } finally {
      exchange.close();
    }
  }

  private static void send(
      HttpExchange exchange,
      int status,
      String contentType,
      String cacheControl,
      byte[] bytes,
      boolean headOnly)
      throws IOException {
    var headers = exchange.getResponseHeaders();
    headers.set("Content-Type", contentType);
    headers.set("Cache-Control", cacheControl);
    if (headOnly) {
      headers.set("Content-Length", Integer.toString(bytes.length));
      exchange.sendResponseHeaders(status, -1);
      return;
    }
    exchange.sendResponseHeaders(status, bytes.length);
    try (var output = exchange.getResponseBody()) {
      output.write(bytes);
    }
  }
}
