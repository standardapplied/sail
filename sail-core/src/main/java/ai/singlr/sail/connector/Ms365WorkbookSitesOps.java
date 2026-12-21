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
 * Microsoft Graph v1.0 Excel Workbook and SharePoint Sites operations for {@link
 * Microsoft365Provider}.
 */
final class Ms365WorkbookSitesOps {

  private static final String GRAPH_API = "https://graph.microsoft.com/v1.0";

  private Ms365WorkbookSitesOps() {}

  static void validateExcelRead(Map<String, Object> args) {
    ConnectorArgs.requireId(args, "item_id");
    var sheet = ConnectorArgs.requireSingleLine(args, "worksheet", 128);
    Ms365DriveExcelOps.rejectODataDelimiters("worksheet", sheet);
    var address = ConnectorContentArgs.requireSpreadsheetRange(args, "address");
    Ms365DriveExcelOps.rejectODataDelimiters("address", address);
    ConnectorArgs.optionalSiteId(args, "site_id");
  }

  static void validateExcelWrite(Map<String, Object> args) {
    validateExcelRead(args);
    ConnectorContentArgs.requireGridValues(args, "values", true);
  }

  static void validateExcelListWorksheets(Map<String, Object> args) {
    ConnectorArgs.requireId(args, "item_id");
    ConnectorArgs.optionalSiteId(args, "site_id");
  }

  static void validateSitesSearch(Map<String, Object> args) {
    ConnectorArgs.requireSingleLine(args, "query", 256);
    ConnectorArgs.optionalInt(args, "limit", 1, 50, 20);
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

  static Map<String, Object> excelListWorksheets(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var itemId = ConnectorArgs.requireId(args, "item_id");
    var siteId = ConnectorArgs.optionalSiteId(args, "site_id");
    var url =
        Ms365DriveExcelOps.driveRoot(siteId)
            + "/items/"
            + ConnectorArgs.encodePathSegment(itemId)
            + "/workbook/worksheets?$select=id,name,position,visibility";
    var res = api.jsonCall(connector, "GET", URI.create(url), Map.of(), null);
    var worksheets = new ArrayList<Map<String, Object>>();
    if (res.get("value") instanceof List<?> raw) {
      for (var item : raw) {
        if (item instanceof Map<?, ?> ws) {
          var m = new LinkedHashMap<String, Object>();
          putIfPresent(m, "id", ws.get("id"));
          putIfPresent(m, "name", ws.get("name"));
          putIfPresent(m, "position", ws.get("position"));
          putIfPresent(m, "visibility", ws.get("visibility"));
          worksheets.add(m);
        }
      }
    }
    return Map.of("item_id", itemId, "worksheets", worksheets);
  }

  static Map<String, Object> sitesSearch(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var query = ConnectorArgs.requireSingleLine(args, "query", 256);
    var limit = ConnectorArgs.optionalInt(args, "limit", 1, 50, 20);
    var url =
        GRAPH_API
            + "/sites?search="
            + ConnectorArgs.encodeQuery(query)
            + "&$top="
            + limit
            + "&$select=id,name,displayName,webUrl,description";
    var res = api.jsonCall(connector, "GET", URI.create(url), Map.of(), null);
    var sites = new ArrayList<Map<String, Object>>();
    if (res.get("value") instanceof List<?> raw) {
      for (var item : raw) {
        if (item instanceof Map<?, ?> site) {
          var m = new LinkedHashMap<String, Object>();
          putIfPresent(m, "id", site.get("id"));
          putIfPresent(m, "name", site.get("name"));
          putIfPresent(m, "display_name", site.get("displayName"));
          putIfPresent(m, "web_url", site.get("webUrl"));
          putIfPresent(m, "description", site.get("description"));
          sites.add(m);
        }
      }
    }
    return Map.of("sites", sites);
  }

  private static String excelRangeUrl(
      String siteId, String itemId, String worksheet, String address) {
    Ms365DriveExcelOps.rejectODataDelimiters("worksheet", worksheet);
    Ms365DriveExcelOps.rejectODataDelimiters("address", address);
    var encSheet = ConnectorArgs.encodePathSegment(ConnectorArgs.escapeODataLiteral(worksheet));
    var encAddr = ConnectorArgs.encodePathSegment(ConnectorArgs.escapeODataLiteral(address));
    return Ms365DriveExcelOps.driveRoot(siteId)
        + "/items/"
        + ConnectorArgs.encodePathSegment(itemId)
        + "/workbook/worksheets('"
        + encSheet
        + "')/range(address='"
        + encAddr
        + "')";
  }

  private static void putIfPresent(Map<String, Object> map, String key, Object val) {
    if (val != null) {
      map.put(key, val);
    }
  }
}
