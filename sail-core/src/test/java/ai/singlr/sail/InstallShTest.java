/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assumptions.assumeTrue;

import ai.singlr.sail.engine.Child;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import com.sun.net.httpserver.HttpServer;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIf;
import org.junit.jupiter.api.condition.EnabledOnOs;
import org.junit.jupiter.api.condition.OS;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.junit.jupiter.params.provider.EnumSource;
import org.junit.jupiter.params.provider.ValueSource;

/**
 * A copy of {@code install.sh}, run by the system's {@code /bin/bash} (3.2 on a Mac) against a
 * loopback stand-in for the release host, scripted per asset: each request for an asset takes the
 * next of its answers, the last one repeating. The copy differs from the real script only in the
 * constants the test names, each found exactly once: the host, the install directory and, where a
 * case says so, the retry budget and the stall time. Its temporary files go to a directory of the
 * test's own, so a refusal can be shown to leave nothing behind.
 */
@EnabledIf("installsHere")
class InstallShTest {

  private static final Path SCRIPT = Path.of("..", "install.sh").toAbsolutePath();
  private static final boolean MAC = OS.MAC.isCurrentOs();
  private static final String ASSET = MAC ? "sail-darwin-arm64" : "sail-linux-amd64";
  private static final String BINARY_PATH = "/v9.9.9/" + ASSET;
  private static final String CHECKSUM_PATH = BINARY_PATH + ".sha256";
  private static final byte[] BINARY = binary();
  private static final Map<String, String> SHORT_BUDGET = Map.of("FETCH_SECONDS", "2");
  private static final Map<String, String> SHORT_STALL =
      Map.of("FETCH_SECONDS", "2", "STALL_SECONDS", "1");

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

  /** A host that stops sending: before its answer begins, or partway through the binary. */
  enum Stall {
    SILENT(0),
    PARTWAY(8);

    private final int bytes;

    Stall(int bytes) {
      this.bytes = bytes;
    }
  }

  @TempDir Path tempDir;
  private Path bin;
  private Path tmp;
  private HttpServer host;
  private final CountDownLatch released = new CountDownLatch(1);
  private final Map<String, List<HttpHandler>> answers = new ConcurrentHashMap<>();
  private final Map<String, AtomicInteger> asked = new ConcurrentHashMap<>();

  static boolean installsHere() {
    return MAC || (OS.LINUX.isCurrentOs() && "amd64".equals(System.getProperty("os.arch")));
  }

  @BeforeEach
  void startTheReleaseHost() throws IOException {
    bin = Files.createDirectory(tempDir.resolve("bin"));
    tmp = Files.createDirectory(tempDir.resolve("tmp"));
    host = HttpServer.create(new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 0);
    host.setExecutor(Executors.newVirtualThreadPerTaskExecutor());
    host.createContext("/", this::answer);
    host.start();
  }

  @AfterEach
  void stopTheReleaseHost() {
    released.countDown();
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

    var ended = install(SHORT_BUDGET);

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
        ended
            .stderr()
            .contains(
                "Release v9.9.9 has no checksum for " + ASSET + " at " + url(CHECKSUM_PATH) + "."),
        ended.stderr());
    assertEquals(1, asked(CHECKSUM_PATH));
    assertNothingLeft();
  }

  @ParameterizedTest
  @ValueSource(
      strings = {"<!DOCTYPE html>\n<html><body>Sign in</body></html>\n", "deadbeef  sail\n", ""})
  void aChecksumThatIsNoSha256IsRefusedInOneSentence(String page) throws Exception {
    answers.put(BINARY_PATH, List.of(whole(BINARY)));
    answers.put(CHECKSUM_PATH, List.of(whole(page.getBytes(StandardCharsets.UTF_8))));

    var ended = install(Map.of());

    assertEquals(1, ended.exit(), ended.stdout() + ended.stderr());
    assertEquals(
        "The checksum at "
            + url(CHECKSUM_PATH)
            + " is not a SHA-256. Refusing to install an unverifiable binary.\n",
        ended.stderr());
    assertNothingLeft();
  }

  @Test
  void aChecksumIsReadFromItsFirstLine() throws Exception {
    answers.put(BINARY_PATH, List.of(whole(BINARY)));
    answers.put(
        CHECKSUM_PATH,
        List.of(whole((checksum() + "a second line\n").getBytes(StandardCharsets.UTF_8))));

    var ended = install(Map.of());

    assertEquals(0, ended.exit(), ended.stdout() + ended.stderr());
    assertInstalled();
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

    var ended = install(SHORT_BUDGET);

    assertEquals(1, ended.exit(), ended.stdout() + ended.stderr());
    assertTrue(
        ended
            .stderr()
            .contains(
                "Could not download " + ASSET + " from " + url(BINARY_PATH) + ": curl: (18) "),
        ended.stderr());
    assertTrue(asked(BINARY_PATH) > 1, "asked " + asked(BINARY_PATH) + " times");
    assertEquals(0, asked(CHECKSUM_PATH));
    assertNothingLeft();
  }

  /**
   * A stalled attempt is ended by the stall time, retried while the budget lasts, then refused:
   * without the stall time the budget never ends the attempt under way and the installer waits for
   * ever, which {@link Child#run} reports as a child still running.
   */
  @ParameterizedTest
  @EnumSource(Stall.class)
  void aDownloadThatStallsIsRefusedOnceTheBudgetIsSpent(Stall stall) throws Exception {
    answers.put(BINARY_PATH, List.of(stalling(stall.bytes)));
    answers.put(CHECKSUM_PATH, List.of(whole(checksum())));

    var ended = install(SHORT_STALL);

    assertEquals(1, ended.exit(), ended.stdout() + ended.stderr());
    assertTrue(
        ended
            .stderr()
            .contains(
                "Could not download " + ASSET + " from " + url(BINARY_PATH) + ": curl: (28) "),
        ended.stderr());
    assertEquals(0, asked(CHECKSUM_PATH));
    assertNothingLeft();
  }

  /**
   * A connection never made is given up after the connect time: a full accept queue makes Linux
   * drop the SYN, and the stall time does not cover the connect, so without it each attempt waits
   * out the kernel's SYN retries, over two minutes.
   */
  @Test
  @EnabledOnOs(value = OS.LINUX, disabledReason = "only Linux drops a SYN to a full accept queue")
  void aHostThatNeverTakesTheConnectionIsRefusedOnceTheBudgetIsSpent() throws Exception {
    var loopback = InetAddress.getLoopbackAddress();
    try (var full = new ServerSocket(0, 1, loopback);
        var first = new Socket(loopback, full.getLocalPort());
        var second = new Socket(loopback, full.getLocalPort())) {
      var releases = "http://127.0.0.1:" + full.getLocalPort();

      var ended =
          install(
              Map.of(
                  "RELEASES", "\"" + releases + "\"", "FETCH_SECONDS", "2", "CONNECT_SECONDS", "1"),
              "9.9.9");

      assertEquals(1, ended.exit(), ended.stdout() + ended.stderr());
      assertTrue(
          ended
              .stderr()
              .contains(
                  "Could not download "
                      + ASSET
                      + " from "
                      + releases
                      + BINARY_PATH
                      + ": curl: (28) Failed to connect"),
          ended.stderr());
      assertNothingLeft();
    }
  }

  /**
   * What is not a version could reach another repository's release, or wait out the budget. It is
   * shown with each character no version holds as a question mark, so the person's own escape
   * sequences never reach their terminal.
   */
  @ParameterizedTest
  @CsvSource({
    "'../../../../../../other/repo/releases/download/v1', '..?..?..?..?..?..?other?repo?releases?download?v1'",
    "'9.9 .9', '9.9?.9'",
    "'', ''",
    "'-K/etc/passwd', '-K?etc?passwd'",
    "'v9.9.9/../v1.0.0', 'v9.9.9?..?v1.0.0'",
    "'\u001b[31m9.9.9', '??31m9.9.9'",
    "'\\033[31m9.9.9\\c', '?033?31m9.9.9?c'"
  })
  void aVersionThatIsNotOneIsRefusedBeforeAnythingIsFetched(String version, String shown)
      throws Exception {
    answers.put(BINARY_PATH, List.of(whole(BINARY)));
    answers.put(CHECKSUM_PATH, List.of(whole(checksum())));

    var ended = install(Map.of(), version);

    assertEquals(1, ended.exit(), ended.stdout() + ended.stderr());
    assertEquals("", ended.stdout());
    assertEquals("Not a Sail version: \"" + shown + "\"\n", ended.stderr());
    assertEquals(Map.of(), Map.copyOf(asked));
    assertNothingLeft();
  }

  /** Under a UTF-8 locale bash's {@code [0-9]} can match another script's digits. */
  @Test
  void aVersionInAnotherScriptsDigitsIsRefusedBeforeAnythingIsFetched() throws Exception {
    var version = "١.٢.٣";
    var locale = Map.of("LC_ALL", "en_US.UTF-8");
    var probe = new ProcessBuilder("/bin/bash", "-c", "[[ $1 =~ ^[0-9.]+$ ]]", "_", version);
    probe.environment().putAll(locale);
    assumeTrue(Child.run(probe).exit() == 0, "no locale here in which [0-9] matches " + version);

    var ended = install(Map.of(), version, locale);

    assertEquals(1, ended.exit(), ended.stdout() + ended.stderr());
    assertTrue(ended.stderr().startsWith("Not a Sail version: \""), ended.stderr());
    assertEquals(Map.of(), Map.copyOf(asked));
    assertNothingLeft();
  }

  @ParameterizedTest
  @ValueSource(strings = {"v9.9.9", "9.9.9-rc.1"})
  void aVersionWithItsVOrAPreReleaseIsInstalled(String version) throws Exception {
    var tag = version.startsWith("v") ? version : "v" + version;
    var binaryPath = "/" + tag + "/" + ASSET;
    answers.put(binaryPath, List.of(whole(BINARY)));
    answers.put(binaryPath + ".sha256", List.of(whole(checksum())));

    var ended = install(Map.of(), version);

    assertEquals(0, ended.exit(), ended.stdout() + ended.stderr());
    assertInstalled();
  }

  private Child.Ended install(Map<String, String> constants) throws Exception {
    return install(constants, "9.9.9");
  }

  private Child.Ended install(Map<String, String> constants, String version) throws Exception {
    return install(constants, version, Map.of());
  }

  private Child.Ended install(
      Map<String, String> constants, String version, Map<String, String> env) throws Exception {
    var rewrites = new LinkedHashMap<String, String>();
    rewrites.put("RELEASES", "\"" + url("") + "\"");
    rewrites.put("INSTALL_DIR", "\"" + bin + "\"");
    rewrites.putAll(constants);
    var builder = new ProcessBuilder("/bin/bash", copyOfTheInstaller(rewrites).toString(), version);
    builder.environment().putAll(env);
    builder.environment().put("TMPDIR", tmp.toString());
    return Child.run(builder);
  }

  /** install.sh with each named constant's value replaced, each defined exactly once. */
  private Path copyOfTheInstaller(Map<String, String> rewrites) throws IOException {
    var script = Files.readString(SCRIPT);
    for (var rewrite : rewrites.entrySet()) {
      var line = Pattern.compile("^readonly " + rewrite.getKey() + "=.*$", Pattern.MULTILINE);
      var found = line.matcher(script).results().count();
      assertEquals(1, found, "install.sh defines " + rewrite.getKey() + " " + found + " times");
      script =
          line.matcher(script)
              .replaceFirst(
                  Matcher.quoteReplacement(
                      "readonly " + rewrite.getKey() + "=" + rewrite.getValue()));
    }
    return Files.writeString(tempDir.resolve("install.sh"), script);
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
    assertFalse(Files.exists(bin.resolve("sail")));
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

  /**
   * The stand-in binary: the platform's magic bytes, which the installer checks, then some text.
   */
  private static byte[] binary() {
    var magic =
        MAC
            ? new byte[] {(byte) 0xcf, (byte) 0xfa, (byte) 0xed, (byte) 0xfe}
            : new byte[] {0x7f, 'E', 'L', 'F'};
    var bytes = new ByteArrayOutputStream();
    bytes.writeBytes(magic);
    bytes.writeBytes(
        " a stand-in for sail, long enough to be cut in two\n".getBytes(StandardCharsets.UTF_8));
    return bytes.toByteArray();
  }

  private static String checksum() throws NoSuchAlgorithmException {
    return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(BINARY))
        + "  "
        + ASSET
        + "\n";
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
      exchange.sendResponseHeaders(200, body.length == 0 ? -1 : body.length);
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

  /**
   * Sends nothing, or the head of an answer promising the whole binary and its first {@code bytes},
   * then holds the connection open until the test ends.
   */
  private HttpHandler stalling(int bytes) {
    return exchange -> {
      if (bytes > 0) {
        exchange.sendResponseHeaders(200, BINARY.length);
        exchange.getResponseBody().write(BINARY, 0, bytes);
        exchange.getResponseBody().flush();
      }
      try {
        released.await();
      } catch (InterruptedException stopped) {
        Thread.currentThread().interrupt();
      }
      exchange.close();
    };
  }
}
