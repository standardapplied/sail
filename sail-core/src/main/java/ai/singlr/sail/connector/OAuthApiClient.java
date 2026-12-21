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

  /**
   * Unauthenticated IP-pinned binary HTTP seam (used for pre-signed OneDrive/SharePoint downloads,
   * Graph {@code ?format=pdf} redirects, and resumable {@code uploadUrl} chunks with zero {@code
   * Authorization} header).
   */
  @FunctionalInterface
  interface UnauthenticatedBinaryExecutor {
    BinaryHttpTransport.BinaryResponse send(
        String method,
        URI uri,
        java.net.InetAddress[] pinnedAddresses,
        Map<String, String> headers,
        byte[] body,
        int maxResponseBytes)
        throws IOException, InterruptedException;
  }

  record AuthedResult(BinaryHttpTransport.BinaryResponse response, String activeToken) {}

  private final ConnectorStore connectorStore;
  private final OAuthAppStore oauthAppStore;
  private final OAuthTokenClient oauthClient;
  private final TransportValidator ssrfValidator;
  private final BinaryHttpTransport apiTransport;
  private final UnauthenticatedBinaryExecutor unauthExecutor;

  OAuthApiClient(
      ConnectorStore connectorStore, OAuthAppStore oauthAppStore, OAuthTokenClient oauthClient) {
    this(
        connectorStore,
        oauthAppStore,
        oauthClient,
        TransportValidator.strict(),
        OAuthApiSupport.pinnedApiTransport(TransportValidator.strict()),
        defaultUnauthExecutor());
  }

  OAuthApiClient(
      ConnectorStore connectorStore,
      OAuthAppStore oauthAppStore,
      OAuthTokenClient oauthClient,
      TransportValidator ssrfValidator,
      BinaryHttpTransport apiTransport,
      HttpApiConnectorProvider.HttpExecutor downloadExecutor) {
    this(
        connectorStore,
        oauthAppStore,
        oauthClient,
        ssrfValidator,
        apiTransport,
        wrapLegacyDownloadExecutor(Objects.requireNonNull(downloadExecutor, "downloadExecutor")));
  }

  OAuthApiClient(
      ConnectorStore connectorStore,
      OAuthAppStore oauthAppStore,
      OAuthTokenClient oauthClient,
      TransportValidator ssrfValidator,
      BinaryHttpTransport apiTransport,
      UnauthenticatedBinaryExecutor unauthExecutor) {
    this.connectorStore = Objects.requireNonNull(connectorStore, "connectorStore");
    this.oauthAppStore = Objects.requireNonNull(oauthAppStore, "oauthAppStore");
    this.oauthClient = Objects.requireNonNull(oauthClient, "oauthClient");
    this.ssrfValidator = Objects.requireNonNull(ssrfValidator, "ssrfValidator");
    this.apiTransport = Objects.requireNonNull(apiTransport, "apiTransport");
    this.unauthExecutor = Objects.requireNonNull(unauthExecutor, "unauthExecutor");
  }

  private static UnauthenticatedBinaryExecutor defaultUnauthExecutor() {
    return (method, uri, pinned, headers, body, maxResponseBytes) -> {
      var res =
          HttpApiTransport.sendPinnedBytes(
              method,
              uri,
              pinned,
              headers,
              body,
              maxResponseBytes,
              OAuthApiSupport.currentDeadlineNanos());
      return new BinaryHttpTransport.BinaryResponse(
          res.status(), res.headers(), res.body(), res.truncated());
    };
  }

  private static UnauthenticatedBinaryExecutor wrapLegacyDownloadExecutor(
      HttpApiConnectorProvider.HttpExecutor downloadExecutor) {
    return (method, uri, pinned, headers, body, maxResponseBytes) -> {
      var textBody = body == null ? null : new String(body, StandardCharsets.ISO_8859_1);
      var res = downloadExecutor.send(method, uri, pinned, headers, textBody);
      return new BinaryHttpTransport.BinaryResponse(
          res.status(), res.headers(), res.body(), res.truncated());
    };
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
    var result = sendUnauthenticated("GET", rawUrl, Map.of(), null, MAX_DOWNLOAD_BYTES);
    if (result.status() < 200 || result.status() >= 300) {
      throw new IllegalStateException(
          "Pre-signed file download failed with HTTP " + result.status() + ".");
    }
    return result;
  }

  /**
   * Executes an unauthenticated HTTPS request strictly with single-DNS SSRF validation, IP-pinned
   * TLS under the active call deadline, zero redirects, and ZERO {@code Authorization} header. Used
   * for OneDrive/SharePoint pre-signed downloads, PDF redirects, and resumable {@code uploadUrl}
   * chunk PUTs.
   */
  BinaryHttpTransport.BinaryResponse sendUnauthenticated(
      String method,
      String rawUrl,
      Map<String, String> headers,
      byte[] body,
      int maxResponseBytes) {
    var uri = HttpApiRequestParser.parseHttpsUri(rawUrl);
    var pinned = ssrfValidator.resolveAndValidateHttpUrl(rawUrl);
    var safeHeaders = new LinkedHashMap<String, String>();
    if (headers != null) {
      for (var entry : headers.entrySet()) {
        if (entry.getKey() != null && !"authorization".equalsIgnoreCase(entry.getKey())) {
          safeHeaders.put(entry.getKey(), entry.getValue());
        }
      }
    }
    try {
      return unauthExecutor.send(method, uri, pinned, safeHeaders, body, maxResponseBytes);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw new IllegalStateException("File transfer interrupted.", interrupted);
    } catch (IllegalStateException e) {
      throw e;
    } catch (Exception e) {
      throw new IllegalStateException(
          "File transfer failed: " + OAuthApiSupport.safeErrorMessage(e));
    }
  }

  /**
   * Executes an authenticated call to a trusted provider URI with reactive 401 token refresh,
   * returning the raw response regardless of status (used for {@code 308 Resume Incomplete} upload
   * chunks and {@code 302} Graph PDF export redirects).
   */
  AuthedResult rawAuthedCall(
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
    return new AuthedResult(res, token);
  }

  IllegalStateException upstreamError(AuthedResult authed) {
    var detail = OAuthApiSupport.extractProviderError(authed.response().body());
    var scrubbed = SecretScrubber.scrub(detail, List.of(authed.activeToken()));
    return new IllegalStateException(
        "Upstream API error (HTTP "
            + authed.response().status()
            + ")"
            + (Strings.isBlank(scrubbed) ? "." : ": " + scrubbed));
  }

  @SuppressWarnings("unchecked")
  Map<String, Object> parseAndScrubJson(AuthedResult authed) {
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
    var authed = rawAuthedCall(connector, method, uri, headers, body, maxResponseBytes);
    var status = authed.response().status();
    if (status < 200 || status >= 300) {
      throw upstreamError(authed);
    }
    return authed;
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
