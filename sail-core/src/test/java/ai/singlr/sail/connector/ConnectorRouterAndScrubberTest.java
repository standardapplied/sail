/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorScope;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorStatus;
import ai.singlr.sail.connector.ConnectorTypes.CreateConnector;
import ai.singlr.sail.connector.ConnectorTypes.ToolEffect;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.net.InetAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Instant;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ConnectorRouterAndScrubberTest {

  @TempDir Path tempDir;
  private Sqlite db;
  private ConnectorStore store;
  private ChannelStore channels;

  @BeforeEach
  void setUp() {
    db = Sqlite.open(tempDir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    var secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
    var clock = Instant.parse("2026-12-01T12:00:00Z");
    store = new ConnectorStore(db, secrets, () -> clock);
    channels = new ChannelStore(db, new StreamLog(db, StreamLog.Listener.NONE));
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 1)");
  }

  @AfterEach
  void tearDown() {
    if (db != null) {
      db.close();
    }
  }

  @Test
  void secretScrubberRemovesRawUrlEncodedBase64AndReversedVariants() {
    var secret = "sk_live_SuperSecret+99=";
    var b64 = Base64.getEncoder().encodeToString(secret.getBytes(StandardCharsets.UTF_8));
    var b64Url =
        Base64.getUrlEncoder()
            .withoutPadding()
            .encodeToString(secret.getBytes(StandardCharsets.UTF_8));
    var reversed = new StringBuilder(secret).reverse().toString();
    var urlEncoded = "sk_live_SuperSecret%2B99%3D";

    var text =
        "raw="
            + secret
            + " url="
            + urlEncoded
            + " b64="
            + b64
            + " urlb64="
            + b64Url
            + " rev="
            + reversed;
    var scrubbed = SecretScrubber.scrub(text, List.of(secret, "tiny"));
    assertFalse(scrubbed.contains(secret));
    assertFalse(scrubbed.contains(b64));
    assertFalse(scrubbed.contains(b64Url));
    assertFalse(scrubbed.contains(reversed));
    assertFalse(scrubbed.contains(urlEncoded));
    assertEquals(
        "raw=[REDACTED] url=[REDACTED] b64=[REDACTED] urlb64=[REDACTED] rev=[REDACTED]", scrubbed);

    // Recursive object scrubbing preserves non-secrets and scrubs nested strings.
    @SuppressWarnings("unchecked")
    var nested =
        (Map<String, Object>)
            SecretScrubber.scrubObject(
                Map.of("safe", "hello", "items", List.of("leak:" + secret)), List.of(secret));
    assertEquals("hello", nested.get("safe"));
    assertEquals(List.of("leak:[REDACTED]"), nested.get("items"));
  }

  @Test
  void validatorEnforcesStrictAllowedHostsAndPreventsSuffixSpoofing() {
    assertTrue(ConnectorValidator.hostMatchesAllowed("api.stripe.com", List.of("api.stripe.com")));
    assertTrue(ConnectorValidator.hostMatchesAllowed("v2.api.stripe.com", List.of("*.stripe.com")));
    assertFalse(ConnectorValidator.hostMatchesAllowed("stripe.com", List.of("*.stripe.com")));
    assertFalse(ConnectorValidator.hostMatchesAllowed("evilstripe.com", List.of("*.stripe.com")));

    for (var badHost :
        List.of(
            "*",
            "*.com",
            "com",
            "localhost",
            "api.localhost",
            "svc.internal",
            "127.0.0.1",
            "https://api.stripe.com",
            "api.stripe.com:443",
            "api.stripe.com/v1")) {
      assertThrows(
          IllegalArgumentException.class,
          () ->
              ConnectorValidator.validateConfig(
                  ConnectorProviderKind.HTTP_API, Map.of("allowed_hosts", List.of(badHost))),
          "must reject allowed_hosts entry: " + badHost);
    }
  }

  @Test
  void httpApiProviderInjectsOpaqueSecretEnforcesAllowlistSsrfAndScrubsLeaks() throws Exception {
    var channelId = channels.createChannel("fde_ada", "c-ops", "ops").value().id();
    var secret = "sk_live_OpaqueSecretToken98765";
    var created =
        store
            .createPositioned(
                "ada",
                new CreateConnector(
                    "stripe",
                    "Stripe API",
                    ConnectorScope.COMPANY,
                    null,
                    null,
                    ConnectorProviderKind.HTTP_API,
                    null,
                    ConnectorStatus.CONNECTED,
                    Map.of(
                        "allowed_hosts",
                        List.of("api.stripe.com", "*.stripe.com"),
                        "auth_header",
                        "Authorization",
                        "auth_scheme",
                        "Bearer",
                        "default_headers",
                        Map.of("Stripe-Version", "2025-01-27")),
                    Map.of("token", secret),
                    List.of(),
                    Map.of()))
            .value();

    var capturedHeaders = new AtomicReference<Map<String, String>>();
    var capturedPinnedIp = new AtomicReference<InetAddress>();
    var dnsCalls = new AtomicInteger(0);
    var nextBody = new AtomicReference<>("{\"ok\":true,\"echo\":\"" + secret + "\"}");
    var failNext = new AtomicReference<String>();
    var validator =
        TransportValidator.strict(
            host -> {
              dnsCalls.incrementAndGet();
              if ("rebind.stripe.com".equals(host)) {
                return new InetAddress[] {InetAddress.getByName("169.254.169.254")};
              }
              return new InetAddress[] {InetAddress.getByName("93.184.216.34")};
            });
    var provider =
        new HttpApiConnectorProvider(
            validator,
            (method, uri, pinnedAddresses, headers, body) -> {
              capturedPinnedIp.set(pinnedAddresses[0]);
              capturedHeaders.set(new LinkedHashMap<>(headers));
              if (failNext.get() != null) {
                throw new IOException("upstream rejected " + secret);
              }
              return new HttpApiConnectorProvider.HttpExecutor.HttpResult(
                  200,
                  Map.of(
                      "Content-Type",
                      "application/json",
                      "X-Request-Id",
                      "req-" + secret,
                      "Set-Cookie",
                      "session=should-be-dropped"),
                  nextBody.get().getBytes(StandardCharsets.UTF_8),
                  false);
            });
    var router = new ConnectorRouter(store, List.of(provider));
    var rec = router.resolveVisible("fde_ada", channelId, true, "stripe");

    // GET is READ -> AUTO by default; escalates to ASK_INBOX under askAll.
    var readDecision =
        router.evaluateCall(
            rec,
            "request",
            Map.of("method", "GET", "url", "https://api.stripe.com/v1/charges"),
            false);
    assertEquals(ToolEffect.READ, readDecision.effect());
    assertEquals(ToolPolicy.AUTO, readDecision.policy());
    assertEquals(
        ToolPolicy.ASK_INBOX,
        router
            .evaluateCall(
                rec,
                "request",
                Map.of("method", "GET", "url", "https://api.stripe.com/v1/charges"),
                true)
            .policy());

    // POST is WRITE -> ASK_INBOX by default.
    var writeDecision =
        router.evaluateCall(
            rec,
            "request",
            Map.of("method", "POST", "url", "https://api.stripe.com/v1/refunds", "body", "{}"),
            false);
    assertEquals(ToolEffect.WRITE, writeDecision.effect());
    assertEquals(ToolPolicy.ASK_INBOX, writeDecision.policy());

    // Execute GET: host injects Bearer secret + default header; response body & headers scrubbed.
    var result =
        router.call(
            rec,
            "request",
            Map.of(
                "method",
                "GET",
                "url",
                "https://api.stripe.com/v1/charges",
                "headers",
                Map.of("Accept", "application/json")));
    assertEquals("Bearer " + secret, capturedHeaders.get().get("Authorization"));
    assertEquals("93.184.216.34", capturedPinnedIp.get().getHostAddress());
    assertEquals(1, dnsCalls.get(), "DNS must be resolved exactly once and IP-pinned");
    assertEquals("2025-01-27", capturedHeaders.get().get("Stripe-Version"));
    assertEquals("application/json", capturedHeaders.get().get("Accept"));
    assertEquals(200, result.output().get("status"));
    var bodyStr = result.output().get("body").toString();
    assertFalse(bodyStr.contains(secret));
    assertTrue(bodyStr.contains("[REDACTED]"));
    @SuppressWarnings("unchecked")
    var respHeaders = (Map<String, String>) result.output().get("headers");
    assertEquals("req-[REDACTED]", respHeaders.get("x-request-id"));
    assertFalse(respHeaders.containsKey("set-cookie"));

    // Transport error message is also scrubbed.
    failNext.set("boom");
    var err =
        assertThrows(
            IllegalStateException.class,
            () ->
                router.call(
                    rec,
                    "request",
                    Map.of("method", "GET", "url", "https://api.stripe.com/v1/charges")));
    assertFalse(err.getMessage().contains(secret));
    assertTrue(err.getMessage().contains("[REDACTED]"));
    failNext.set(null);

    // Security refusals: http://, host not allowlisted, SSRF metadata IP, auth header override, GET
    // body.
    assertThrows(
        IllegalArgumentException.class,
        () ->
            router.call(
                rec,
                "request",
                Map.of("method", "GET", "url", "http://api.stripe.com/v1/charges")));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            router.call(
                rec, "request", Map.of("method", "GET", "url", "https://evil.example.com/steal")));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            router.call(
                rec,
                "request",
                Map.of("method", "GET", "url", "https://rebind.stripe.com/latest/meta-data")));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            router.call(
                rec,
                "request",
                Map.of(
                    "method",
                    "GET",
                    "url",
                    "https://api.stripe.com/v1/charges",
                    "headers",
                    Map.of("Authorization", "Bearer spoof"))));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            router.call(
                rec,
                "request",
                Map.of(
                    "method", "GET", "url", "https://api.stripe.com/v1/charges", "body", "nope")));
    // Non-443 port rejected.
    assertThrows(
        IllegalArgumentException.class,
        () ->
            router.call(
                rec,
                "request",
                Map.of("method", "GET", "url", "https://api.stripe.com:8443/v1/charges")));
    assertEquals(created.id(), rec.summary().id());
  }

  @Test
  void pinnedHttp1ReaderHandlesContentLengthChunkedHeadAndTruncation() throws Exception {
    var plain =
        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 11\r\n\r\nhello world";
    var r1 =
        PinnedHttp1Reader.readResponse(
            new ByteArrayInputStream(plain.getBytes(StandardCharsets.ISO_8859_1)), "GET", 5);
    assertEquals(200, r1.status());
    assertEquals("hello", new String(r1.body(), StandardCharsets.UTF_8));
    assertTrue(r1.truncated());

    var chunked =
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n";
    var r2 =
        PinnedHttp1Reader.readResponse(
            new ByteArrayInputStream(chunked.getBytes(StandardCharsets.ISO_8859_1)), "GET", 1024);
    assertEquals("hello world", new String(r2.body(), StandardCharsets.UTF_8));
    assertFalse(r2.truncated());

    var head = "HTTP/1.1 200 OK\r\nContent-Length: 999\r\n\r\n";
    var r3 =
        PinnedHttp1Reader.readResponse(
            new ByteArrayInputStream(head.getBytes(StandardCharsets.ISO_8859_1)), "HEAD", 1024);
    assertEquals(0, r3.body().length);

    // 100 Continue interim response is skipped cleanly to the final 200 OK response.
    var interim = "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok";
    var r4 =
        PinnedHttp1Reader.readResponse(
            new ByteArrayInputStream(interim.getBytes(StandardCharsets.ISO_8859_1)), "POST", 1024);
    assertEquals(200, r4.status());
    assertEquals("ok", new String(r4.body(), StandardCharsets.UTF_8));

    // Malformed chunked hex (+5) and non-empty chunk terminator are rejected.
    var plusChunk = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n+5\r\nhello\r\n0\r\n\r\n";
    assertThrows(
        IOException.class,
        () ->
            PinnedHttp1Reader.readResponse(
                new ByteArrayInputStream(plusChunk.getBytes(StandardCharsets.ISO_8859_1)),
                "GET",
                1024));
    var badTerm = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhelloBAD\r\n0\r\n\r\n";
    assertThrows(
        IOException.class,
        () ->
            PinnedHttp1Reader.readResponse(
                new ByteArrayInputStream(badTerm.getBytes(StandardCharsets.ISO_8859_1)),
                "GET",
                1024));
  }

  @Test
  void routerRefusesAmbiguousBareSlugAcrossScopesAndRequiresQualification() {
    var channelId = channels.createChannel("fde_ada", "c-fin", "finance").value().id();
    var company =
        store
            .createPositioned(
                "ada",
                new CreateConnector(
                    "stripe",
                    "Company Stripe",
                    ConnectorScope.COMPANY,
                    null,
                    null,
                    ConnectorProviderKind.HTTP_API,
                    null,
                    ConnectorStatus.CONNECTED,
                    Map.of("allowed_hosts", List.of("api.stripe.com")),
                    Map.of("token", "sk_company_abcdef"),
                    List.of(),
                    Map.of()))
            .value();
    var personal =
        store
            .createPositioned(
                "ada",
                new CreateConnector(
                    "stripe",
                    "Ada Stripe",
                    ConnectorScope.PERSON,
                    null,
                    "fde_ada",
                    ConnectorProviderKind.HTTP_API,
                    null,
                    ConnectorStatus.CONNECTED,
                    Map.of("allowed_hosts", List.of("api.stripe.com")),
                    Map.of("token", "sk_personal_abcdef"),
                    List.of(),
                    Map.of()))
            .value();

    var router = new ConnectorRouter(store);
    var ambiguous =
        assertThrows(
            IllegalArgumentException.class,
            () -> router.resolveVisible("fde_ada", channelId, true, "stripe"));
    assertTrue(ambiguous.getMessage().contains("company:stripe"));
    assertTrue(ambiguous.getMessage().contains("person:stripe"));

    assertEquals(
        company.id(),
        router.resolveVisible("fde_ada", channelId, true, "company:stripe").summary().id());
    assertEquals(
        personal.id(),
        router.resolveVisible("fde_ada", channelId, true, "person:stripe").summary().id());
    assertEquals(
        personal.id(),
        router.resolveVisible("fde_ada", channelId, true, personal.id()).summary().id());

    // When personal connectors are disallowed (shared room prompted by non-owner), bare 'stripe'
    // resolves unambiguously to company:stripe and person:stripe is refused.
    assertEquals(
        company.id(), router.resolveVisible("fde_ada", channelId, false, "stripe").summary().id());
    assertThrows(
        IllegalArgumentException.class,
        () -> router.resolveVisible("fde_ada", channelId, false, "person:stripe"));
  }
}
