/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import java.io.InputStream;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Bounded 50 MiB Microsoft Graph v1.0 resumable upload engine ({@code createUploadSession}, 5 MiB =
 * 16 &times; 320 KiB chunks, {@code 202 Accepted} with strictly zero {@code Authorization} header
 * on {@code uploadUrl}).
 */
final class Ms365ResumableUpload {

  static final int MICROSOFT_SIMPLE_MAX_BYTES = 4 * 1024 * 1024;
  static final int MICROSOFT_CHUNK_BYTES = 16 * 320 * 1024;

  private Ms365ResumableUpload() {}

  static Map<String, Object> upload(
      OAuthApiClient api,
      ConnectorRecord connector,
      String driveRoot,
      String encodedPath,
      InputStream stream,
      long sizeBytes,
      String sourceMimeType,
      int simpleMaxBytes,
      int chunkSize) {
    if (sizeBytes <= simpleMaxBytes) {
      var bytes =
          sizeBytes == 0L ? new byte[0] : OAuthCallContext.readExact(stream, (int) sizeBytes);
      var url = driveRoot + "/root:/" + encodedPath + ":/content";
      return api.binaryJsonCall(
          connector,
          "PUT",
          URI.create(url),
          Map.of(
              "Content-Type",
              Strings.isBlank(sourceMimeType) ? "application/octet-stream" : sourceMimeType),
          bytes);
    }
    var sessionUrl = driveRoot + "/root:/" + encodedPath + ":/createUploadSession";
    var session =
        api.jsonCall(
            connector,
            "POST",
            URI.create(sessionUrl),
            Map.of(),
            Map.of("item", Map.of("@microsoft.graph.conflictBehavior", "replace")));
    var uploadUrl = session.get("uploadUrl") instanceof String u && !u.isBlank() ? u.trim() : null;
    if (uploadUrl == null) {
      throw new IllegalStateException(
          "Microsoft Graph createUploadSession did not return an uploadUrl.");
    }

    var offset = 0L;
    while (offset < sizeBytes) {
      var len = (int) Math.min(chunkSize, sizeBytes - offset);
      var chunk = OAuthCallContext.readExact(stream, len);
      var end = offset + len - 1L;
      var headers = new LinkedHashMap<String, String>();
      headers.put("Accept", "application/json");
      headers.put("Content-Type", "application/octet-stream");
      headers.put("Content-Range", "bytes " + offset + "-" + end + "/" + sizeBytes);
      var res =
          api.sendUnauthenticated("PUT", uploadUrl, headers, chunk, OAuthApiClient.MAX_JSON_BYTES);
      var status = res.status();
      offset += len;
      if (offset < sizeBytes) {
        if (status != 202 && status != 200 && status != 201) {
          throw unauthChunkError(status, res.body());
        }
        if (status == 200 || status == 201) {
          return parseUnauthJson(res);
        }
      } else {
        if (status != 200 && status != 201) {
          throw unauthChunkError(status, res.body());
        }
        return parseUnauthJson(res);
      }
    }
    throw new IllegalStateException("Microsoft Graph resumable upload completed without response.");
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> parseUnauthJson(
      OAuthApiClient.BinaryHttpTransport.BinaryResponse res) {
    var text = new String(res.body(), StandardCharsets.UTF_8).trim();
    if (text.isEmpty()) {
      return Map.of();
    }
    try {
      var parsed = YamlUtil.parseMap(text);
      var tokens = OAuthApiSupport.currentTokenSink();
      return (Map<String, Object>)
          SecretScrubber.scrubObject(
              new LinkedHashMap<>(parsed), tokens == null ? List.of() : tokens);
    } catch (RuntimeException badJson) {
      throw new IllegalStateException(
          "Microsoft Graph upload session returned non-JSON response (" + res.status() + ").");
    }
  }

  private static IllegalStateException unauthChunkError(int status, byte[] body) {
    var detail = OAuthApiSupport.extractProviderError(body);
    var tokens = OAuthApiSupport.currentTokenSink();
    var scrubbed = SecretScrubber.scrub(detail, tokens == null ? List.of() : tokens);
    return new IllegalStateException(
        "Upload session chunk failed (HTTP "
            + status
            + ")"
            + (Strings.isBlank(scrubbed) ? "." : ": " + scrubbed));
  }
}
