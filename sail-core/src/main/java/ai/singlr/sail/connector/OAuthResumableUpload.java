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
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;

/**
 * Bounded 50 MiB chunked resumable upload engine for Google Drive v3 ({@code uploadType=resumable},
 * 4 MiB chunks, {@code 308 Resume Incomplete} with {@code Range} progress verification and strict
 * {@code www.googleapis.com} session-origin enforcement).
 */
final class OAuthResumableUpload {

  static final int GOOGLE_CHUNK_BYTES = 4 * 1024 * 1024;
  private static final int MAX_NO_PROGRESS_RETRIES = 3;
  private static final String GOOGLE_UPLOAD_API =
      "https://www.googleapis.com/upload/drive/v3/files"
          + "?uploadType=resumable&supportsAllDrives=true&fields=id,name,mimeType,size,webViewLink";
  private static final String GOOGLE_FILES_API =
      "https://www.googleapis.com/drive/v3/files"
          + "?supportsAllDrives=true&fields=id,name,mimeType,size,webViewLink";

  private OAuthResumableUpload() {}

  static Map<String, Object> uploadGoogle(
      OAuthApiClient api,
      ConnectorRecord connector,
      Map<String, Object> metadata,
      InputStream stream,
      long sizeBytes,
      String sourceMimeType,
      int chunkSize) {
    if (sizeBytes == 0L) {
      return api.jsonCall(connector, "POST", URI.create(GOOGLE_FILES_API), Map.of(), metadata);
    }
    var sessionUri = initiateGoogleSession(api, connector, metadata, sizeBytes, sourceMimeType);
    var offset = 0L;
    while (offset < sizeBytes) {
      var len = (int) Math.min(chunkSize, sizeBytes - offset);
      var chunk = OAuthCallContext.readExact(stream, len);
      var result =
          sendGoogleChunk(api, connector, sessionUri, chunk, offset, sizeBytes, sourceMimeType);
      if (result != null) {
        return result;
      }
      offset += len;
    }
    throw new IllegalStateException("Google Drive resumable upload completed without response.");
  }

  private static URI initiateGoogleSession(
      OAuthApiClient api,
      ConnectorRecord connector,
      Map<String, Object> metadata,
      long sizeBytes,
      String sourceMimeType) {
    var initHeaders = new LinkedHashMap<String, String>();
    initHeaders.put("Accept", "application/json");
    initHeaders.put("Content-Type", "application/json; charset=UTF-8");
    initHeaders.put("X-Upload-Content-Type", sourceMimeType);
    initHeaders.put("X-Upload-Content-Length", Long.toString(sizeBytes));
    var metaBytes =
        YamlUtil.dumpJson(new LinkedHashMap<>(metadata)).getBytes(StandardCharsets.UTF_8);
    var init =
        api.rawAuthedCall(
            connector,
            "POST",
            URI.create(GOOGLE_UPLOAD_API),
            initHeaders,
            metaBytes,
            OAuthApiClient.MAX_JSON_BYTES);
    var initStatus = init.response().status();
    if (initStatus < 200 || initStatus >= 300) {
      throw api.upstreamError(init);
    }
    var location = OAuthCallContext.headerIgnoreCase(init.response().headers(), "location");
    if (Strings.isBlank(location)) {
      throw new IllegalStateException(
          "Google Drive resumable upload did not return a session Location header.");
    }
    var sessionUri = URI.create(location.trim());
    OAuthApiSupport.requireTrustedApiUri(sessionUri);
    if (!"www.googleapis.com".equalsIgnoreCase(sessionUri.getHost())) {
      throw new IllegalArgumentException(
          "Refusing Google Drive resumable upload session on unexpected host: "
              + sessionUri.getHost());
    }
    return sessionUri;
  }

  private static Map<String, Object> sendGoogleChunk(
      OAuthApiClient api,
      ConnectorRecord connector,
      URI sessionUri,
      byte[] chunk,
      long chunkBase,
      long sizeBytes,
      String sourceMimeType) {
    var chunkEnd = chunkBase + chunk.length;
    var sentFrom = 0;
    var retries = 0;
    while (chunkBase + sentFrom < chunkEnd) {
      var slice = sentFrom == 0 ? chunk : Arrays.copyOfRange(chunk, sentFrom, chunk.length);
      var start = chunkBase + sentFrom;
      var end = chunkEnd - 1L;
      var chunkHeaders = new LinkedHashMap<String, String>();
      chunkHeaders.put("Accept", "application/json");
      chunkHeaders.put("Content-Type", sourceMimeType);
      chunkHeaders.put("Content-Range", "bytes " + start + "-" + end + "/" + sizeBytes);
      var put =
          api.rawAuthedCall(
              connector, "PUT", sessionUri, chunkHeaders, slice, OAuthApiClient.MAX_JSON_BYTES);
      var status = put.response().status();
      if (status >= 200 && status < 300) {
        return api.parseAndScrubJson(put);
      }
      if (status != 308) {
        throw api.upstreamError(put);
      }
      var committed =
          parseCommittedEnd(OAuthCallContext.headerIgnoreCase(put.response().headers(), "range"));
      if (committed < 0L) {
        committed = start;
      } else if (committed > chunkEnd) {
        throw new IllegalStateException(
            "Google Drive resumable upload returned invalid Range end: " + committed);
      }
      if (committed == chunkEnd) {
        if (chunkEnd == sizeBytes) {
          throw new IllegalStateException(
              "Google Drive resumable upload returned HTTP 308 on final byte range.");
        }
        return null;
      }
      if (committed <= start && ++retries > MAX_NO_PROGRESS_RETRIES) {
        throw new IllegalStateException(
            "Google Drive resumable upload made no progress after retries.");
      }
      sentFrom = (int) Math.max(sentFrom, committed - chunkBase);
    }
    return null;
  }

  private static long parseCommittedEnd(String rangeHeader) {
    if (Strings.isBlank(rangeHeader)) {
      return -1L;
    }
    var trimmed = rangeHeader.strip();
    if (!trimmed.toLowerCase(Locale.ROOT).startsWith("bytes=")) {
      return -1L;
    }
    var spec = trimmed.substring("bytes=".length()).strip();
    var dash = spec.indexOf('-');
    if (dash < 0 || dash == spec.length() - 1) {
      return -1L;
    }
    try {
      var end = Long.parseLong(spec.substring(dash + 1).strip());
      return end >= 0L ? end + 1L : -1L;
    } catch (NumberFormatException bad) {
      return -1L;
    }
  }
}
