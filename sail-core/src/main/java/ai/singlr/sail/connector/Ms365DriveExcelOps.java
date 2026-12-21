/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import ai.singlr.sail.store.ArtifactKinds;
import java.io.ByteArrayInputStream;
import java.net.URI;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * OneDrive and SharePoint Drive Graph v1.0 operations (search, download, 50 MiB resumable upload,
 * folder listing/creation, PDF export) for {@link Microsoft365Provider}.
 */
final class Ms365DriveExcelOps {

  private static final String GRAPH_API = "https://graph.microsoft.com/v1.0";
  private static final String ITEM_SELECT =
      "$select=id,name,size,lastModifiedDateTime,webUrl,file,folder";

  private Ms365DriveExcelOps() {}

  static void validateDriveSearch(Map<String, Object> args) {
    var query = ConnectorArgs.requireSingleLine(args, "query", 256);
    rejectODataDelimiters("query", query);
    ConnectorArgs.optionalSiteId(args, "site_id");
    ConnectorArgs.optionalInt(args, "limit", 1, 50, 20);
  }

  static void validateDriveDownload(Map<String, Object> args) {
    ConnectorArgs.requireId(args, "item_id");
    ConnectorArgs.optionalSiteId(args, "site_id");
  }

  static void validateDriveUpload(Map<String, Object> args) {
    ConnectorContentArgs.requireRelativePath(args, "path");
    ConnectorContentArgs.validateUploadPayloadOrStream(args);
    ConnectorArgs.optionalSiteId(args, "site_id");
  }

  static void validateDriveListFolder(Map<String, Object> args) {
    var itemId = ConnectorArgs.optionalId(args, "item_id", null);
    var path = ConnectorArgs.optionalSingleLine(args, "path", 256);
    if (itemId != null && path != null) {
      throw new IllegalArgumentException("Specify either 'item_id' or 'path', not both.");
    }
    if (path != null) {
      ConnectorContentArgs.requireRelativePath(args, "path");
    }
    ConnectorArgs.optionalSiteId(args, "site_id");
    ConnectorArgs.optionalInt(args, "limit", 1, 50, 20);
  }

  static void validateDriveCreateFolder(Map<String, Object> args) {
    validateFolderName(ConnectorArgs.requireSingleLine(args, "name", 256));
    ConnectorArgs.optionalId(args, "parent_id", null);
    ConnectorArgs.optionalSiteId(args, "site_id");
  }

  static void validateDriveExportPdf(Map<String, Object> args) {
    ConnectorArgs.requireId(args, "item_id");
    ConnectorArgs.optionalSiteId(args, "site_id");
  }

  static Map<String, Object> driveSearch(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var query = ConnectorArgs.requireSingleLine(args, "query", 256);
    rejectODataDelimiters("query", query);
    var siteId = ConnectorArgs.optionalSiteId(args, "site_id");
    var limit = ConnectorArgs.optionalInt(args, "limit", 1, 50, 20);

    var escaped = ConnectorArgs.encodePathSegment(ConnectorArgs.escapeODataLiteral(query));
    var url =
        driveRoot(siteId) + "/root/search(q='" + escaped + "')?$top=" + limit + "&" + ITEM_SELECT;
    return collectDriveItems(api.jsonCall(connector, "GET", URI.create(url), Map.of(), null));
  }

  static Map<String, Object> driveListFolder(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var itemId = ConnectorArgs.optionalId(args, "item_id", null);
    var path = ConnectorArgs.optionalSingleLine(args, "path", 256);
    if (itemId != null && path != null) {
      throw new IllegalArgumentException("Specify either 'item_id' or 'path', not both.");
    }
    var siteId = ConnectorArgs.optionalSiteId(args, "site_id");
    var limit = ConnectorArgs.optionalInt(args, "limit", 1, 50, 20);
    String url;
    if (itemId != null) {
      url =
          driveRoot(siteId)
              + "/items/"
              + ConnectorArgs.encodePathSegment(itemId)
              + "/children?$top="
              + limit
              + "&"
              + ITEM_SELECT;
    } else if (path != null) {
      var safePath = ConnectorContentArgs.requireRelativePath(args, "path");
      url =
          driveRoot(siteId)
              + "/root:/"
              + encodeRelativePath(safePath)
              + ":/children?$top="
              + limit
              + "&"
              + ITEM_SELECT;
    } else {
      url = driveRoot(siteId) + "/root/children?$top=" + limit + "&" + ITEM_SELECT;
    }
    return collectDriveItems(api.jsonCall(connector, "GET", URI.create(url), Map.of(), null));
  }

  static Map<String, Object> driveCreateFolder(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var name = validateFolderName(ConnectorArgs.requireSingleLine(args, "name", 256));
    var parentId = ConnectorArgs.optionalId(args, "parent_id", null);
    var siteId = ConnectorArgs.optionalSiteId(args, "site_id");
    var url =
        parentId != null
            ? driveRoot(siteId)
                + "/items/"
                + ConnectorArgs.encodePathSegment(parentId)
                + "/children"
            : driveRoot(siteId) + "/root/children";
    var body = new LinkedHashMap<String, Object>();
    body.put("name", name);
    body.put("folder", Map.of());
    body.put("@microsoft.graph.conflictBehavior", "fail");
    var res = api.jsonCall(connector, "POST", URI.create(url), Map.of(), body);
    return mapDriveItem(res);
  }

  static Map<String, Object> driveDownload(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var itemId = ConnectorArgs.requireId(args, "item_id");
    var siteId = ConnectorArgs.optionalSiteId(args, "site_id");
    var metaUrl =
        driveRoot(siteId)
            + "/items/"
            + ConnectorArgs.encodePathSegment(itemId)
            + "?$select=id,name,size,file,@microsoft.graph.downloadUrl";
    var meta = api.jsonCall(connector, "GET", URI.create(metaUrl), Map.of(), null);
    var downloadUrl =
        meta.get("@microsoft.graph.downloadUrl") instanceof String u ? u.trim() : null;
    if (downloadUrl == null || downloadUrl.isEmpty()) {
      throw new IllegalArgumentException(
          "Drive item '" + itemId + "' has no downloadable file content (it may be a folder).");
    }
    var name = meta.get("name") == null ? null : String.valueOf(meta.get("name"));
    var mimeType = "application/octet-stream";
    if (meta.get("file") instanceof Map<?, ?> fileMap
        && fileMap.get("mimeType") instanceof String m) {
      mimeType = m;
    }
    var downloaded = api.downloadUnauthenticated(downloadUrl);
    return OAuthApiSupport.buildDownloadResult("item_id", itemId, name, mimeType, downloaded);
  }

  static Map<String, Object> driveExportPdf(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var itemId = ConnectorArgs.requireId(args, "item_id");
    var siteId = ConnectorArgs.optionalSiteId(args, "site_id");
    var url =
        driveRoot(siteId)
            + "/items/"
            + ConnectorArgs.encodePathSegment(itemId)
            + "/content?format=pdf";
    var authed =
        api.rawAuthedCall(
            connector, "GET", URI.create(url), Map.of(), null, OAuthApiClient.MAX_DOWNLOAD_BYTES);
    var status = authed.response().status();
    OAuthApiClient.BinaryHttpTransport.BinaryResponse downloaded;
    if (status == 301 || status == 302 || status == 303 || status == 307) {
      var location = OAuthCallContext.headerIgnoreCase(authed.response().headers(), "location");
      if (Strings.isBlank(location)) {
        throw new IllegalStateException(
            "Microsoft Graph PDF export redirect did not include a Location header.");
      }
      downloaded = api.downloadUnauthenticated(location.trim());
    } else if (status >= 200 && status < 300) {
      downloaded = authed.response();
    } else {
      throw api.upstreamError(authed);
    }
    return OAuthApiSupport.buildDownloadResult(
        "item_id", itemId, null, "application/pdf", downloaded);
  }

  static Map<String, Object> driveUpload(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    return driveUpload(
        api,
        connector,
        args,
        Ms365ResumableUpload.MICROSOFT_SIMPLE_MAX_BYTES,
        Ms365ResumableUpload.MICROSOFT_CHUNK_BYTES);
  }

  static Map<String, Object> driveUpload(
      OAuthApiClient api,
      ConnectorRecord connector,
      Map<String, Object> args,
      int simpleMaxBytes,
      int chunkSize) {
    var path = ConnectorContentArgs.requireRelativePath(args, "path");
    var siteId = ConnectorArgs.optionalSiteId(args, "site_id");
    var encodedPath = encodeRelativePath(path);

    var uploadSource = OAuthCallContext.currentUploadSource();
    long sizeBytes;
    String mimeType;
    java.io.InputStream stream;
    if (uploadSource != null) {
      if (ConnectorContentArgs.hasInlineUploadPayload(args)) {
        throw new IllegalArgumentException(
            "Do not combine inline 'content'/'content_base64' with a streamed file/artifact upload.");
      }
      stream = uploadSource.stream();
      sizeBytes = uploadSource.sizeBytes();
      mimeType =
          "application/octet-stream".equals(uploadSource.mimeType())
              ? ArtifactKinds.inferMimeType(path)
              : uploadSource.mimeType();
    } else {
      var bytes = ConnectorContentArgs.requireUploadBytes(args);
      stream = new ByteArrayInputStream(bytes);
      sizeBytes = bytes.length;
      mimeType = ArtifactKinds.inferMimeType(path);
    }
    var parsed =
        Ms365ResumableUpload.upload(
            api,
            connector,
            driveRoot(siteId),
            encodedPath,
            stream,
            sizeBytes,
            mimeType,
            simpleMaxBytes,
            chunkSize);
    var out = new LinkedHashMap<String, Object>();
    putIfPresent(out, "id", parsed.get("id"));
    putIfPresent(out, "name", parsed.get("name"));
    putIfPresent(out, "size", parsed.get("size"));
    putIfPresent(out, "web_url", parsed.get("webUrl"));
    out.put("uploaded_bytes", sizeBytes);
    return out;
  }

  static String driveRoot(String siteId) {
    if (siteId != null) {
      return GRAPH_API + "/sites/" + ConnectorArgs.encodePathSegment(siteId) + "/drive";
    }
    return GRAPH_API + "/me/drive";
  }

  static void rejectODataDelimiters(String key, String value) {
    if (value.indexOf('/') >= 0
        || value.indexOf('\\') >= 0
        || value.indexOf('?') >= 0
        || value.indexOf('#') >= 0
        || value.indexOf(')') >= 0) {
      throw new IllegalArgumentException("Argument '" + key + "' contains disallowed characters.");
    }
  }

  private static String validateFolderName(String name) {
    if (name.indexOf('/') >= 0
        || name.indexOf('\\') >= 0
        || name.indexOf(':') >= 0
        || ".".equals(name)
        || "..".equals(name)) {
      throw new IllegalArgumentException("Invalid folder name: " + name);
    }
    return name;
  }

  private static String encodeRelativePath(String path) {
    var segments = path.split("/");
    var sb = new StringBuilder();
    for (var i = 0; i < segments.length; i++) {
      if (i > 0) {
        sb.append('/');
      }
      sb.append(ConnectorArgs.encodePathSegment(segments[i]));
    }
    return sb.toString();
  }

  private static Map<String, Object> collectDriveItems(Map<String, Object> res) {
    var items = new ArrayList<Map<String, Object>>();
    if (res.get("value") instanceof List<?> rawItems) {
      for (var item : rawItems) {
        if (item instanceof Map<?, ?> m) {
          items.add(mapDriveItem(m));
        }
      }
    }
    return Map.of("items", items);
  }

  private static Map<String, Object> mapDriveItem(Map<?, ?> item) {
    var out = new LinkedHashMap<String, Object>();
    putIfPresent(out, "id", item.get("id"));
    putIfPresent(out, "name", item.get("name"));
    putIfPresent(out, "size", item.get("size"));
    putIfPresent(out, "modified_at", item.get("lastModifiedDateTime"));
    putIfPresent(out, "web_url", item.get("webUrl"));
    if (item.get("file") instanceof Map<?, ?> fileMap) {
      putIfPresent(out, "mime_type", fileMap.get("mimeType"));
    }
    out.put("is_folder", item.get("folder") instanceof Map<?, ?>);
    return out;
  }

  private static void putIfPresent(Map<String, Object> map, String key, Object val) {
    if (val != null) {
      map.put(key, val);
    }
  }
}
