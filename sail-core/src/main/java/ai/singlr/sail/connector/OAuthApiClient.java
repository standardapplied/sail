/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import java.io.IOException;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * Shared host-side OAuth REST and bounded binary download client for first-class SaaS connectors.
 * Delegates trusted-origin validation and single-deadline IP-pinned TLS I/O to {@link
 * OAuthApiSupport}, enforces single-retry reactive refresh on {@code 401 Unauthorized}, records
 * every active/rotated access token in the per-call scrubber sink, and executes unauthenticated
 * IP-pinned downloads for Microsoft Graph pre-signed URLs.
 */
final class OAuthApiClient {

  static final int MAX_JSON_BYTES = 256 * 1024;
  static final int MAX_TEXT_DOWNLOAD_BYTES = 512 * 1024;
  static final int MAX_DOWNLOAD_BYTES = 2 * 1024 * 1024;

  /** Outbound binary HTTP seam so unit tests exercise every provider without network I/O. */
  @FunctionalInterface
  interface BinaryHttpTransport {
    BinaryResponse send(
        String method, URI uri, Map<String, String> headers, byte[] body, int maxResponseBytes)
        throws IOException, InterruptedException;

    record BinaryResponse(
        int status, Map<String, String> headers, byte[] body, boolean truncated) {}
  }

  private record AuthedResult(BinaryHttpTransport.BinaryResponse response, String activeToken) {}

  private final ConnectorStore connectorStore;
  private final OAuthAppStore oauthAppStore;
  private final OAuthTokenClient oauthClient;
  private final TransportValidator ssrfValidator;
  private final BinaryHttpTransport apiTransport;
  private final HttpApiConnectorProvider.HttpExecutor downloadExecutor;

  OAuthApiClient(
      ConnectorStore connectorStore, OAuthAppStore oauthAppStore, OAuthTokenClient oauthClient) {
    this(
        connectorStore,
        oauthAppStore,
        oauthClient,
        TransportValidator.strict(),
        OAuthApiSupport.pinnedApiTransport(TransportValidator.strict()),
        (method, uri, pinned, headers, body) ->
            HttpApiTransport.sendPinnedBytes(
                method,
                uri,
                pinned,
                headers,
                null,
                MAX_DOWNLOAD_BYTES,
                OAuthApiSupport.currentDeadlineNanos()));
  }

  OAuthApiClient(
      ConnectorStore connectorStore,
      OAuthAppStore oauthAppStore,
      OAuthTokenClient oauthClient,
      TransportValidator ssrfValidator,
      BinaryHttpTransport apiTransport,
      HttpApiConnectorProvider.HttpExecutor downloadExecutor) {
    this.connectorStore = Objects.requireNonNull(connectorStore, "connectorStore");
    this.oauthAppStore = Objects.requireNonNull(oauthAppStore, "oauthAppStore");
    this.oauthClient = Objects.requireNonNull(oauthClient, "oauthClient");
    this.ssrfValidator = Objects.requireNonNull(ssrfValidator, "ssrfValidator");
    this.apiTransport = Objects.requireNonNull(apiTransport, "apiTransport");
    this.downloadExecutor = Objects.requireNonNull(downloadExecutor, "downloadExecutor");
  }

  /** Performs an authenticated JSON API call and returns the scrubbed JSON object map. */
  Map<String, Object> jsonCall(
      ConnectorRecord connector,
      String method,
      URI uri,
      Map<String, String> extraHeaders,
      Map<String, ?> jsonBody) {
    var headers = new LinkedHashMap<String, String>();
    headers.put("Accept", "application/json");
    if (extraHeaders != null) {
      headers.putAll(extraHeaders);
    }
    byte[] bodyBytes = null;
    if (jsonBody != null) {
      headers.put("Content-Type", "application/json; charset=UTF-8");
      bodyBytes =
          YamlUtil.dumpJson(new LinkedHashMap<String, Object>(jsonBody))
              .getBytes(StandardCharsets.UTF_8);
    }
    var authed = executeAuthed(connector, method, uri, headers, bodyBytes, MAX_JSON_BYTES);
    return parseAndScrubJson(authed);
  }

  /** Performs an authenticated binary upload and parses/scrubs the JSON metadata response. */
  Map<String, Object> binaryJsonCall(
      ConnectorRecord connector,
      String method,
      URI uri,
      Map<String, String> extraHeaders,
      byte[] body) {
    var headers = new LinkedHashMap<String, String>();
    headers.put("Accept", "application/json");
    if (extraHeaders != null) {
      headers.putAll(extraHeaders);
    }
    var authed = executeAuthed(connector, method, uri, headers, body, MAX_JSON_BYTES);
    return parseAndScrubJson(authed);
  }

  /** Performs an authenticated binary download (e.g. Google Drive export/media). */
  BinaryHttpTransport.BinaryResponse binaryCall(
      ConnectorRecord connector,
      String method,
      URI uri,
      Map<String, String> extraHeaders,
      byte[] body,
      int maxResponseBytes) {
    var headers = new LinkedHashMap<String, String>();
    if (extraHeaders != null) {
      headers.putAll(extraHeaders);
    }
    return executeAuthed(connector, method, uri, headers, body, maxResponseBytes).response();
  }

  /**
   * Downloads a pre-signed URL strictly over HTTPS with single-DNS SSRF validation, IP-pinned TLS
   * under the active call deadline, zero redirects, and ZERO {@code Authorization} header. Note:
   * pre-signed SharePoint/OneDrive URLs may use customer vanity domains, so SSRF protection relies
   * on public-IP pinning + HTTPS cert verification + zero credentials sent.
   */
  BinaryHttpTransport.BinaryResponse downloadUnauthenticated(String rawUrl) {
    var uri = HttpApiRequestParser.parseHttpsUri(rawUrl);
    var pinned = ssrfValidator.resolveAndValidateHttpUrl(rawUrl);
    try {
      var result = downloadExecutor.send("GET", uri, pinned, Map.of(), null);
      if (result.status() < 200 || result.status() >= 300) {
        throw new IllegalStateException(
            "Pre-signed file download failed with HTTP " + result.status() + ".");
      }
      return new BinaryHttpTransport.BinaryResponse(
          result.status(), result.headers(), result.body(), result.truncated());
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw new IllegalStateException("File download interrupted.", interrupted);
    } catch (IllegalStateException e) {
      throw e;
    } catch (Exception e) {
      throw new IllegalStateException(
          "File download failed: " + OAuthApiSupport.safeErrorMessage(e));
    }
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> parseAndScrubJson(AuthedResult authed) {
    var text = new String(authed.response().body(), StandardCharsets.UTF_8).trim();
    if (text.isEmpty()) {
      return Map.of();
    }
    try {
      var parsed = YamlUtil.parseMap(text);
      return (Map<String, Object>)
          SecretScrubber.scrubObject(new LinkedHashMap<>(parsed), List.of(authed.activeToken()));
    } catch (RuntimeException badJson) {
      throw new IllegalStateException(
          "Upstream API returned unexpected non-JSON response ("
              + authed.response().status()
              + ").");
    }
  }

  private AuthedResult executeAuthed(
      ConnectorRecord connector,
      String method,
      URI uri,
      Map<String, String> headers,
      byte[] body,
      int maxResponseBytes) {
    OAuthApiSupport.requireTrustedApiUri(uri);
    var token = oauthClient.freshAccessToken(connectorStore, oauthAppStore, connector);
    OAuthApiSupport.recordActiveToken(token);
    var res = sendAuthed(method, uri, headers, body, maxResponseBytes, token);
    if (res.status() == 401) {
      token = oauthClient.forceRefreshAccessToken(connectorStore, oauthAppStore, connector, token);
      OAuthApiSupport.recordActiveToken(token);
      res = sendAuthed(method, uri, headers, body, maxResponseBytes, token);
      if (res.status() == 401) {
        connectorStore.markNeedsReauth(connector.summary().id());
        throw new OAuthTokenClient.ReauthRequiredException(
            "Connector '"
                + connector.summary().name()
                + "' authorization was rejected; reconnect it in Sail Settings.");
      }
    }
    if (res.status() < 200 || res.status() >= 300) {
      var detail = OAuthApiSupport.extractProviderError(res.body());
      var scrubbed = SecretScrubber.scrub(detail, List.of(token));
      throw new IllegalStateException(
          "Upstream API error (HTTP "
              + res.status()
              + ")"
              + (Strings.isBlank(scrubbed) ? "." : ": " + scrubbed));
    }
    return new AuthedResult(res, token);
  }

  private BinaryHttpTransport.BinaryResponse sendAuthed(
      String method,
      URI uri,
      Map<String, String> baseHeaders,
      byte[] body,
      int maxResponseBytes,
      String accessToken) {
    var headers = new LinkedHashMap<String, String>(baseHeaders);
    headers.put("Authorization", "Bearer " + accessToken);
    try {
      return apiTransport.send(method, uri, headers, body, maxResponseBytes);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw new IllegalStateException("Connector API request interrupted.", interrupted);
    } catch (Exception e) {
      throw new IllegalStateException(
          "Connector API request failed: "
              + SecretScrubber.scrub(OAuthApiSupport.safeErrorMessage(e), List.of(accessToken)));
    }
  }
}
