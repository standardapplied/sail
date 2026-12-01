/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.engine.Child;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.EnumSource;

/**
 * {@code install.sh} against a loopback stand-in for the release host, scripted per asset: each
 * request for an asset takes the next of its answers, the last one repeating. It installs into the
 * test's own directory and keeps its temporary files in another, so a refusal can be shown to leave
 * nothing behind.
 */
@EnabledOnOs(value = OS.LINUX, architectures = "amd64")
class InstallShTest {

  private static final Path SCRIPT = Path.of("..", "install.sh").toAbsolutePath();
  private static final String BINARY_PATH = "/v9.9.9/sail-linux-amd64";
  private static final String CHECKSUM_PATH = BINARY_PATH + ".sha256";
  private static final byte[] BINARY =
      "\u007fELF a stand-in for sail, long enough to be cut in two\n"
          .getBytes(StandardCharsets.UTF_8);

  /** A failure that may pass, as the release host gives it, and how curl names it. */
  enum Failure {
    UNAVAILABLE(status(503), "HTTP 503"),
    HUNG_UP(HttpExchange::close, "Empty reply from server");

    private final HttpHandler answer;
    private final String reason;

    Failure(HttpHandler answer, String reason) {
      this.answer = answer;
      this.reason = reason;
    }
  }

  @TempDir Path tempDir;
  private Path bin;
  private Path tmp;
  private HttpServer host;
  private final Map<String, List<HttpHandler>> answers = new ConcurrentHashMap<>();
  private final Map<String, AtomicInteger> asked = new ConcurrentHashMap<>();

  @BeforeEach
  void startTheReleaseHost() throws IOException {
    bin = Files.createDirectory(tempDir.resolve("bin"));
    tmp = Files.createDirectory(tempDir.resolve("tmp"));
    host = HttpServer.create(new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 0);
    host.createContext("/", this::answer);
    host.start();
  }

  @AfterEach
  void stopTheReleaseHost() {
    host.stop(0);
  }

  @ParameterizedTest
  @EnumSource(Failure.class)
  void aChecksumThatFailsTwiceThenAnswersIsInstalled(Failure failure) throws Exception {
    answers.put(BINARY_PATH, List.of(whole(BINARY)));
    answers.put(CHECKSUM_PATH, List.of(failure.answer, failure.answer, whole(checksum())));

    var ended = install(Map.of());

    assertEquals(0, ended.exit(), ended.stdout() + ended.stderr());
    assertEquals(3, asked(CHECKSUM_PATH));
    assertInstalled();
  }

  @ParameterizedTest
  @EnumSource(Failure.class)
  void aChecksumStillFailingPastTheBudgetIsRefusedWithItsUrlAndWhy(Failure failure)
      throws Exception {
    answers.put(BINARY_PATH, List.of(whole(BINARY)));
    answers.put(CHECKSUM_PATH, List.of(failure.answer));

    var ended = install(Map.of("SAIL_FETCH_SECONDS", "1"));

    assertEquals(1, ended.exit(), ended.stdout() + ended.stderr());
    assertTrue(
        ended
            .stderr()
            .contains("Could not download the checksum from " + url(CHECKSUM_PATH) + ": "),
        ended.stderr());
    assertTrue(ended.stderr().contains(failure.reason), ended.stderr());
    assertTrue(asked(CHECKSUM_PATH) > 1, "asked " + asked(CHECKSUM_PATH) + " times");
    assertNothingLeft();
  }

  @Test
  void aReleaseWithoutAChecksumIsRefusedAtOnce() throws Exception {
    answers.put(BINARY_PATH, List.of(whole(BINARY)));
    answers.put(CHECKSUM_PATH, List.of(status(404)));

    var ended = install(Map.of());

    assertEquals(1, ended.exit(), ended.stdout() + ended.stderr());
    assertTrue(
        ended.stderr().contains("Release v9.9.9 has no checksum for sail-linux-amd64."),
        ended.stderr());
    assertEquals(1, asked(CHECKSUM_PATH));
    assertNothingLeft();
  }

  @Test
  void aBinaryCutShortTwiceIsDownloadedWhole() throws Exception {
    answers.put(BINARY_PATH, List.of(cut(BINARY), cut(BINARY), whole(BINARY)));
    answers.put(CHECKSUM_PATH, List.of(whole(checksum())));

    var ended = install(Map.of());

    assertEquals(0, ended.exit(), ended.stdout() + ended.stderr());
    assertEquals(3, asked(BINARY_PATH));
    assertInstalled();
  }

  @Test
  void aBinaryCutShortPastTheBudgetLeavesNothingInPlace() throws Exception {
    answers.put(BINARY_PATH, List.of(cut(BINARY)));
    answers.put(CHECKSUM_PATH, List.of(whole(checksum())));

    var ended = install(Map.of("SAIL_FETCH_SECONDS", "1"));

    assertEquals(1, ended.exit(), ended.stdout() + ended.stderr());
    assertTrue(
        ended
            .stderr()
            .contains(
                "Could not download sail-linux-amd64 from "
                    + url(BINARY_PATH)
                    + ": curl: (18) transfer closed"),
        ended.stderr());
    assertTrue(asked(BINARY_PATH) > 1, "asked " + asked(BINARY_PATH) + " times");
    assertEquals(0, asked(CHECKSUM_PATH));
    assertNothingLeft();
  }

  private Child.Ended install(Map<String, String> settings) throws Exception {
    var builder = new ProcessBuilder("bash", SCRIPT.toString(), "9.9.9");
    var environment = builder.environment();
    environment.put("SAIL_RELEASES", url(""));
    environment.put("SAIL_INSTALL_DIR", bin.toString());
    environment.put("TMPDIR", tmp.toString());
    environment.putAll(settings);
    return Child.run(builder);
  }

  private void assertInstalled() throws IOException {
    var installed = bin.resolve("sail");
    assertArrayEquals(BINARY, Files.readAllBytes(installed));
    assertTrue(Files.isExecutable(installed));
    assertEquals(List.of(), listing(tmp));
  }

  private void assertNothingLeft() throws IOException {
    assertEquals(List.of(), listing(bin));
    assertEquals(List.of(), listing(tmp));
  }

  private static List<Path> listing(Path directory) throws IOException {
    try (Stream<Path> entries = Files.list(directory)) {
      return entries.toList();
    }
  }

  private void answer(HttpExchange exchange) throws IOException {
    var path = exchange.getRequestURI().getPath();
    var times = asked.computeIfAbsent(path, unused -> new AtomicInteger()).getAndIncrement();
    var scripted = answers.getOrDefault(path, List.of(status(404)));
    scripted.get(Math.min(times, scripted.size() - 1)).handle(exchange);
  }

  private int asked(String path) {
    return asked.getOrDefault(path, new AtomicInteger()).get();
  }

  private String url(String path) {
    return "http://127.0.0.1:" + host.getAddress().getPort() + path;
  }

  private static String checksum() throws NoSuchAlgorithmException {
    return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(BINARY))
        + "  sail-linux-amd64\n";
  }

  private static HttpHandler status(int code) {
    return exchange -> {
      exchange.sendResponseHeaders(code, -1);
      exchange.close();
    };
  }

  private static HttpHandler whole(String body) {
    return whole(body.getBytes(StandardCharsets.UTF_8));
  }

  private static HttpHandler whole(byte[] body) {
    return exchange -> {
      exchange.sendResponseHeaders(200, body.length);
      exchange.getResponseBody().write(body);
      exchange.close();
    };
  }

  /** Promises all of {@code body}, sends half and closes the connection. */
  private static HttpHandler cut(byte[] body) {
    return exchange -> {
      exchange.sendResponseHeaders(200, body.length);
      exchange.getResponseBody().write(body, 0, body.length / 2);
      exchange.getResponseBody().flush();
      exchange.close();
    };
  }
}
