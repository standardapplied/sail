/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import java.net.URI;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * OneDrive, SharePoint, and Excel Workbook Graph v1.0 operations for {@link Microsoft365Provider}.
 */
final class Ms365DriveExcelOps {

  private static final String GRAPH_API = "https://graph.microsoft.com/v1.0";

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
    ConnectorContentArgs.requireUploadBytes(args);
    ConnectorArgs.optionalSiteId(args, "site_id");
  }

  static void validateExcelRead(Map<String, Object> args) {
    ConnectorArgs.requireId(args, "item_id");
    var sheet = ConnectorArgs.requireSingleLine(args, "worksheet", 128);
    rejectODataDelimiters("worksheet", sheet);
    var address = ConnectorContentArgs.requireSpreadsheetRange(args, "address");
    rejectODataDelimiters("address", address);
    ConnectorArgs.optionalSiteId(args, "site_id");
  }

  static void validateExcelWrite(Map<String, Object> args) {
    validateExcelRead(args);
    ConnectorContentArgs.requireGridValues(args, "values", true);
  }

  static Map<String, Object> driveSearch(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var query = ConnectorArgs.requireSingleLine(args, "query", 256);
    rejectODataDelimiters("query", query);
    var siteId = ConnectorArgs.optionalSiteId(args, "site_id");
    var limit = ConnectorArgs.optionalInt(args, "limit", 1, 50, 20);

    var escaped = ConnectorArgs.encodePathSegment(ConnectorArgs.escapeODataLiteral(query));
    var url =
        driveRoot(siteId)
            + "/root/search(q='"
            + escaped
            + "')?$top="
            + limit
            + "&$select=id,name,size,lastModifiedDateTime,webUrl,file,folder";
    var res = api.jsonCall(connector, "GET", URI.create(url), Map.of(), null);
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

  static Map<String, Object> driveUpload(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var path = ConnectorContentArgs.requireRelativePath(args, "path");
    var bytes = ConnectorContentArgs.requireUploadBytes(args);
    var siteId = ConnectorArgs.optionalSiteId(args, "site_id");
    var encodedPath = encodeRelativePath(path);
    var url = driveRoot(siteId) + "/root:/" + encodedPath + ":/content";
    var parsed =
        api.binaryJsonCall(
            connector,
            "PUT",
            URI.create(url),
            Map.of("Content-Type", "application/octet-stream"),
            bytes);
    var out = new LinkedHashMap<String, Object>();
    putIfPresent(out, "id", parsed.get("id"));
    putIfPresent(out, "name", parsed.get("name"));
    putIfPresent(out, "size", parsed.get("size"));
    putIfPresent(out, "web_url", parsed.get("webUrl"));
    out.put("uploaded_bytes", bytes.length);
    return out;
  }

  static Map<String, Object> excelReadRange(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var itemId = ConnectorArgs.requireId(args, "item_id");
    var worksheet = ConnectorArgs.requireSingleLine(args, "worksheet", 128);
    var address = ConnectorContentArgs.requireSpreadsheetRange(args, "address");
    var siteId = ConnectorArgs.optionalSiteId(args, "site_id");
    var url = excelRangeUrl(siteId, itemId, worksheet, address) + "?$select=address,values,text";
    var res = api.jsonCall(connector, "GET", URI.create(url), Map.of(), null);
    var out = new LinkedHashMap<String, Object>();
    out.put("item_id", itemId);
    out.put("worksheet", worksheet);
    out.put("address", res.getOrDefault("address", address));
    out.put("values", res.getOrDefault("values", List.of()));
    return out;
  }

  static Map<String, Object> excelWriteRange(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var itemId = ConnectorArgs.requireId(args, "item_id");
    var worksheet = ConnectorArgs.requireSingleLine(args, "worksheet", 128);
    var address = ConnectorContentArgs.requireSpreadsheetRange(args, "address");
    var values = ConnectorContentArgs.requireGridValues(args, "values", true);
    var siteId = ConnectorArgs.optionalSiteId(args, "site_id");
    var url = excelRangeUrl(siteId, itemId, worksheet, address);
    var res = api.jsonCall(connector, "PATCH", URI.create(url), Map.of(), Map.of("values", values));
    var out = new LinkedHashMap<String, Object>();
    out.put("item_id", itemId);
    out.put("worksheet", worksheet);
    out.put("address", res.getOrDefault("address", address));
    out.put("updated_rows", values.size());
    out.put("updated_columns", values.getFirst().size());
    return out;
  }

  private static String driveRoot(String siteId) {
    if (siteId != null) {
      return GRAPH_API + "/sites/" + ConnectorArgs.encodePathSegment(siteId) + "/drive";
    }
    return GRAPH_API + "/me/drive";
  }

  private static String excelRangeUrl(
      String siteId, String itemId, String worksheet, String address) {
    rejectODataDelimiters("worksheet", worksheet);
    rejectODataDelimiters("address", address);
    var encSheet = ConnectorArgs.encodePathSegment(ConnectorArgs.escapeODataLiteral(worksheet));
    var encAddr = ConnectorArgs.encodePathSegment(ConnectorArgs.escapeODataLiteral(address));
    return driveRoot(siteId)
        + "/items/"
        + ConnectorArgs.encodePathSegment(itemId)
        + "/workbook/worksheets('"
        + encSheet
        + "')/range(address='"
        + encAddr
        + "')";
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

  private static void rejectODataDelimiters(String key, String value) {
    if (value.indexOf('/') >= 0
        || value.indexOf('\\') >= 0
        || value.indexOf('?') >= 0
        || value.indexOf('#') >= 0
        || value.indexOf(')') >= 0) {
      throw new IllegalArgumentException("Argument '" + key + "' contains disallowed characters.");
    }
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
