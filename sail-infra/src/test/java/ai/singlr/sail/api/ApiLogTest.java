/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.sun.net.httpserver.HttpServer;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;

/**
 * The diagnosability contract: an unexpected exception reaching the API's catch-alls leaves its
 * full stack trace on stderr before the wire response is reduced to a generic internal error.
 */
class ApiLogTest {

  @Test
  void writesContextAndFullStackTraceToStderr() {
    var original = System.err;
    var captured = new ByteArrayOutputStream();
    System.setErr(new PrintStream(captured, true, StandardCharsets.UTF_8));
    try {
      ApiLog.unexpected("GET /v1/boom", new IllegalStateException("kaput"));
    } finally {
      System.setErr(original);
    }

    var log = captured.toString(StandardCharsets.UTF_8);
    assertTrue(log.contains("Unexpected error handling GET /v1/boom"));
    assertTrue(log.contains("java.lang.IllegalStateException: kaput"));
    assertTrue(log.contains("at ai.singlr.sail.api.ApiLogTest"));
  }

  @Test
  void apiExchangeReturns500OnErrorsRethrowsVmErrorsAndSanitizesLogTokens() throws Exception {
    assertEquals("-", ApiLog.safeLogToken(null));
    assertEquals("-", ApiLog.safeLogToken(""));
    assertEquals("ab_cd_ef", ApiLog.safeLogToken("ab\ncd\ref"));
    assertEquals(64, ApiLog.safeLogToken("a".repeat(100)).length());

    var server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
    var oomRethrown = new CountDownLatch(1);
    var stackOverflowRethrown = new CountDownLatch(1);
    server.createContext(
        "/err",
        exchange ->
            ApiExchange.handle(
                exchange,
                () -> {
                  throw new AssertionError("boom-assert");
                }));
    server.createContext(
        "/oom",
        exchange -> {
          try {
            ApiExchange.handle(
                exchange,
                () -> {
                  throw new OutOfMemoryError("boom-oom");
                });
          } catch (OutOfMemoryError rethrown) {
            oomRethrown.countDown();
          }
        });
    server.createContext(
        "/so",
        exchange -> {
          try {
            ApiExchange.handle(
                exchange,
                () -> {
                  throw new StackOverflowError("boom-so");
                });
          } catch (StackOverflowError rethrown) {
            stackOverflowRethrown.countDown();
          }
        });
    server.start();
    try (var http = HttpClient.newHttpClient()) {
      var base = "http://127.0.0.1:" + server.getAddress().getPort();
      var res1 =
          http.send(
              HttpRequest.newBuilder(URI.create(base + "/err")).GET().build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(500, res1.statusCode());
      assertTrue(res1.body().contains("sail API request failed."));
      assertTrue(res1.body().contains(ApiExchange.INTERNAL_REMEDY));

      assertThrows(
          Exception.class,
          () ->
              http.send(
                  HttpRequest.newBuilder(URI.create(base + "/oom")).GET().build(),
                  HttpResponse.BodyHandlers.ofString()));
      assertTrue(oomRethrown.await(5, TimeUnit.SECONDS));

      var res3 =
          http.send(
              HttpRequest.newBuilder(URI.create(base + "/so")).GET().build(),
              HttpResponse.BodyHandlers.ofString());
      assertEquals(500, res3.statusCode());
      assertTrue(stackOverflowRethrown.await(5, TimeUnit.SECONDS));
    } finally {
      server.stop(0);
    }
  }
}
