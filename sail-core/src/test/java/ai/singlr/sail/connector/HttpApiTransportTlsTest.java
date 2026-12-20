/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.net.InetAddress;
import java.net.SocketTimeoutException;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.KeyStore;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import javax.net.ssl.KeyManagerFactory;
import javax.net.ssl.SNIHostName;
import javax.net.ssl.SSLContext;
import javax.net.ssl.SSLHandshakeException;
import javax.net.ssl.SSLServerSocket;
import javax.net.ssl.SSLSocket;
import javax.net.ssl.TrustManagerFactory;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * End-to-end loopback TLS verification for {@link HttpApiTransport}: IP-pinned connection with
 * explicit {@code peerHost}, TLS SNI, RFC 2818 HTTPS hostname verification, interim {@code 100
 * Continue} skipping, and hard wall-clock deadline enforcement against slow-loris responses.
 */
class HttpApiTransportTlsTest {

  private static final char[] PASS = "changeit".toCharArray();

  @TempDir Path tempDir;

  @Test
  void pinnedTlsEnforcesSniHostnameVerificationInterim100AndHardDeadline() throws Exception {
    var sslContext = createLoopbackTlsContext(tempDir.resolve("api.p12"), "api.example.com");
    var capturedSni = new AtomicReference<String>();
    var mode = new AtomicReference<>("ok");

    try (var server =
        (SSLServerSocket)
            sslContext
                .getServerSocketFactory()
                .createServerSocket(0, 16, InetAddress.getLoopbackAddress())) {
      var port = server.getLocalPort();
      var worker = Thread.ofVirtual().start(() -> serveLoop(server, mode, capturedSni));
      try {
        var executor =
            HttpApiTransport.pinnedTlsExecutor(
                HttpApiConnectorProvider.MAX_RESPONSE_BYTES,
                sslContext.getSocketFactory(),
                port,
                2_000,
                2_000);

        // 1. Happy path: connects directly to 127.0.0.1 while verifying SNI & cert SAN for
        // api.example.com and skipping interim 100 Continue.
        var ok =
            executor.send(
                "POST",
                URI.create("https://api.example.com/v1/items"),
                new InetAddress[] {InetAddress.getLoopbackAddress()},
                Map.of("Authorization", "Bearer test-token-12345"),
                "{\"ok\":true}");
        assertEquals(200, ok.status());
        assertEquals("api.example.com", capturedSni.get());
        assertEquals("{\"saved\":true}", new String(ok.body(), StandardCharsets.UTF_8));

        // 2. Hostname mismatch: connecting to 127.0.0.1 for wrong.example.com fails HTTPS
        // certificate hostname verification!
        assertThrows(
            SSLHandshakeException.class,
            () ->
                executor.send(
                    "GET",
                    URI.create("https://wrong.example.com/v1/items"),
                    new InetAddress[] {InetAddress.getLoopbackAddress()},
                    Map.of(),
                    null));

        // 3. Slow-loris upstream dripping bytes past totalDeadlineMs is cut off by hard deadline.
        mode.set("slow");
        var shortDeadline =
            HttpApiTransport.pinnedTlsExecutor(
                HttpApiConnectorProvider.MAX_RESPONSE_BYTES,
                sslContext.getSocketFactory(),
                port,
                500,
                300);
        assertThrows(
            SocketTimeoutException.class,
            () ->
                shortDeadline.send(
                    "GET",
                    URI.create("https://api.example.com/v1/slow"),
                    new InetAddress[] {InetAddress.getLoopbackAddress()},
                    Map.of(),
                    null));
      } finally {
        server.close();
        worker.join(2_000);
      }
    }
  }

  private static void serveLoop(
      SSLServerSocket server, AtomicReference<String> mode, AtomicReference<String> capturedSni) {
    while (!server.isClosed()) {
      try (var client = (SSLSocket) server.accept()) {
        client.setSoTimeout(2_000);
        client.startHandshake();
        var sni =
            client.getSession() instanceof javax.net.ssl.ExtendedSSLSession ext
                ? ext.getRequestedServerNames()
                : List.<javax.net.ssl.SNIServerName>of();
        for (var name : sni) {
          if (name instanceof SNIHostName hostName) {
            capturedSni.set(hostName.getAsciiName());
          }
        }
        var reader =
            new BufferedReader(
                new InputStreamReader(client.getInputStream(), StandardCharsets.ISO_8859_1));
        String line;
        while ((line = reader.readLine()) != null && !line.isEmpty()) {
          // drain request headers
        }
        var out = client.getOutputStream();
        if ("slow".equals(mode.get())) {
          out.write(
              "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\na"
                  .getBytes(StandardCharsets.ISO_8859_1));
          out.flush();
          try {
            Thread.sleep(1_500);
          } catch (InterruptedException ignored) {
            Thread.currentThread().interrupt();
          }
        } else {
          var resp =
              "HTTP/1.1 100 Continue\r\n\r\n"
                  + "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 14\r\n\r\n"
                  + "{\"saved\":true}";
          out.write(resp.getBytes(StandardCharsets.ISO_8859_1));
          out.flush();
        }
      } catch (IOException ignored) {
        if (server.isClosed()) {
          return;
        }
      }
    }
  }

  private static SSLContext createLoopbackTlsContext(Path keystorePath, String sanDns)
      throws Exception {
    var keytool = Path.of(System.getProperty("java.home"), "bin", "keytool").toString();
    var proc =
        new ProcessBuilder(
                keytool,
                "-genkeypair",
                "-alias",
                "test",
                "-keyalg",
                "RSA",
                "-keysize",
                "2048",
                "-validity",
                "2",
                "-storetype",
                "PKCS12",
                "-keystore",
                keystorePath.toString(),
                "-storepass",
                new String(PASS),
                "-dname",
                "CN=" + sanDns,
                "-ext",
                "SAN=dns:" + sanDns)
            .redirectErrorStream(true)
            .start();
    var exit = proc.waitFor();
    assertTrue(exit == 0, "keytool exited with " + exit);

    var ks = KeyStore.getInstance("PKCS12");
    try (var in = Files.newInputStream(keystorePath)) {
      ks.load(in, PASS);
    }
    var kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());
    kmf.init(ks, PASS);
    var tmf = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm());
    tmf.init(ks);
    var ctx = SSLContext.getInstance("TLS");
    ctx.init(kmf.getKeyManagers(), tmf.getTrustManagers(), null);
    return ctx;
  }
}
