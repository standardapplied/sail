/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import java.net.URI;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/** Google Docs v1 and Google Sheets v4 operations for {@link GoogleWorkspaceProvider}. */
final class GoogleDocsSheetsOps {

  private static final String DOCS_API = "https://docs.googleapis.com/v1/documents";
  private static final String SHEETS_API = "https://sheets.googleapis.com/v4/spreadsheets";

  private GoogleDocsSheetsOps() {}

  static void validateDocsRead(Map<String, Object> args) {
    ConnectorArgs.requireId(args, "document_id");
  }

  static void validateDocsCreate(Map<String, Object> args) {
    ConnectorArgs.requireSingleLine(args, "title", 256);
    ConnectorArgs.optionalString(args, "content", ConnectorArgs.MAX_TEXT_BODY);
  }

  static void validateDocsAppend(Map<String, Object> args) {
    ConnectorArgs.requireId(args, "document_id");
    ConnectorArgs.requireString(args, "content", ConnectorArgs.MAX_TEXT_BODY);
  }

  static void validateSheetsRead(Map<String, Object> args) {
    ConnectorArgs.requireId(args, "spreadsheet_id");
    ConnectorContentArgs.requireSpreadsheetRange(args, "range");
  }

  static void validateSheetsWrite(Map<String, Object> args) {
    ConnectorArgs.requireId(args, "spreadsheet_id");
    ConnectorContentArgs.requireSpreadsheetRange(args, "range");
    ConnectorContentArgs.requireGridValues(args, "values", false);
    var mode = ConnectorArgs.optionalSingleLine(args, "mode", 16);
    if (mode != null) {
      var lower = mode.toLowerCase(Locale.ROOT);
      if (!"overwrite".equals(lower) && !"append".equals(lower)) {
        throw new IllegalArgumentException(
            "Argument 'mode' must be 'overwrite' or 'append', got '" + mode + "'.");
      }
    }
    parseValueInputOption(args);
  }

  static Map<String, Object> docsRead(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var docId = ConnectorArgs.requireId(args, "document_id");
    var url = DOCS_API + "/" + ConnectorArgs.encodePathSegment(docId);
    var doc = api.jsonCall(connector, "GET", URI.create(url), Map.of(), null);
    var text = new StringBuilder();
    if (doc.get("body") instanceof Map<?, ?> body && body.get("content") instanceof List<?> elems) {
      extractStructuralElements(elems, text);
    }
    var out = new LinkedHashMap<String, Object>();
    out.put("document_id", doc.getOrDefault("documentId", docId));
    if (doc.get("title") != null) {
      out.put("title", doc.get("title"));
    }
    if (doc.get("revisionId") != null) {
      out.put("revision_id", doc.get("revisionId"));
    }
    out.put("text", text.toString());
    return out;
  }

  static Map<String, Object> docsCreate(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var title = ConnectorArgs.requireSingleLine(args, "title", 256);
    var content = ConnectorArgs.optionalString(args, "content", ConnectorArgs.MAX_TEXT_BODY);
    var created =
        api.jsonCall(connector, "POST", URI.create(DOCS_API), Map.of(), Map.of("title", title));
    var docId =
        created.get("documentId") instanceof String id && !id.isBlank()
            ? ConnectorArgs.validateId("documentId", id)
            : null;
    if (docId == null) {
      throw new IllegalStateException("Google Docs API did not return a valid documentId.");
    }
    var revisionId = created.get("revisionId");
    if (content != null) {
      var batchUrl = DOCS_API + "/" + ConnectorArgs.encodePathSegment(docId) + ":batchUpdate";
      var reqBody =
          Map.of(
              "requests",
              List.of(
                  Map.of("insertText", Map.of("location", Map.of("index", 1), "text", content))));
      var updated = api.jsonCall(connector, "POST", URI.create(batchUrl), Map.of(), reqBody);
      if (updated.get("writeControl") instanceof Map<?, ?> wc
          && wc.get("requiredRevisionId") != null) {
        revisionId = wc.get("requiredRevisionId");
      }
    }
    var out = new LinkedHashMap<String, Object>();
    out.put("document_id", docId);
    out.put("title", created.getOrDefault("title", title));
    if (revisionId != null) {
      out.put("revision_id", revisionId);
    }
    out.put(
        "web_url",
        "https://docs.google.com/document/d/" + ConnectorArgs.encodePathSegment(docId) + "/edit");
    return out;
  }

  static Map<String, Object> docsAppend(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var docId = ConnectorArgs.requireId(args, "document_id");
    var content = ConnectorArgs.requireString(args, "content", ConnectorArgs.MAX_TEXT_BODY);
    var batchUrl = DOCS_API + "/" + ConnectorArgs.encodePathSegment(docId) + ":batchUpdate";
    var reqBody =
        Map.of(
            "requests",
            List.of(
                Map.of("insertText", Map.of("endOfSegmentLocation", Map.of(), "text", content))));
    api.jsonCall(connector, "POST", URI.create(batchUrl), Map.of(), reqBody);
    return Map.of("document_id", docId, "appended_chars", content.length());
  }

  static Map<String, Object> sheetsRead(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var spreadsheetId = ConnectorArgs.requireId(args, "spreadsheet_id");
    var range = ConnectorContentArgs.requireSpreadsheetRange(args, "range");
    var url =
        SHEETS_API
            + "/"
            + ConnectorArgs.encodePathSegment(spreadsheetId)
            + "/values/"
            + ConnectorArgs.encodePathSegment(range);
    var res = api.jsonCall(connector, "GET", URI.create(url), Map.of(), null);
    var out = new LinkedHashMap<String, Object>();
    out.put("spreadsheet_id", spreadsheetId);
    out.put("range", res.getOrDefault("range", range));
    out.put("major_dimension", res.getOrDefault("majorDimension", "ROWS"));
    out.put("values", res.getOrDefault("values", List.of()));
    return out;
  }

  static Map<String, Object> sheetsWrite(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var spreadsheetId = ConnectorArgs.requireId(args, "spreadsheet_id");
    var range = ConnectorContentArgs.requireSpreadsheetRange(args, "range");
    var values = ConnectorContentArgs.requireGridValues(args, "values", false);
    var mode = ConnectorArgs.optionalSingleLine(args, "mode", 16);
    var append = mode != null && "append".equalsIgnoreCase(mode);
    var valueInputOption = parseValueInputOption(args);

    Map<String, Object> res;
    if (append) {
      var url =
          SHEETS_API
              + "/"
              + ConnectorArgs.encodePathSegment(spreadsheetId)
              + "/values/"
              + ConnectorArgs.encodePathSegment(range)
              + ":append?valueInputOption="
              + valueInputOption
              + "&insertDataOption=INSERT_ROWS";
      res = api.jsonCall(connector, "POST", URI.create(url), Map.of(), Map.of("values", values));
    } else {
      var url =
          SHEETS_API
              + "/"
              + ConnectorArgs.encodePathSegment(spreadsheetId)
              + "/values/"
              + ConnectorArgs.encodePathSegment(range)
              + "?valueInputOption="
              + valueInputOption;
      res =
          api.jsonCall(
              connector,
              "PUT",
              URI.create(url),
              Map.of(),
              Map.of("range", range, "majorDimension", "ROWS", "values", values));
    }
    var stats = res.get("updates") instanceof Map<?, ?> updates ? updates : res;
    var out = new LinkedHashMap<String, Object>();
    out.put("spreadsheet_id", spreadsheetId);
    out.put("updated_range", stats.get("updatedRange") != null ? stats.get("updatedRange") : range);
    if (stats.get("updatedRows") != null) {
      out.put("updated_rows", stats.get("updatedRows"));
    }
    if (stats.get("updatedColumns") != null) {
      out.put("updated_columns", stats.get("updatedColumns"));
    }
    if (stats.get("updatedCells") != null) {
      out.put("updated_cells", stats.get("updatedCells"));
    }
    return out;
  }

  private static String parseValueInputOption(Map<String, Object> args) {
    var raw = ConnectorArgs.optionalSingleLine(args, "value_input_option", 16);
    if (raw == null || "RAW".equalsIgnoreCase(raw)) {
      return "RAW";
    }
    if ("USER_ENTERED".equalsIgnoreCase(raw)) {
      return "USER_ENTERED";
    }
    throw new IllegalArgumentException(
        "Argument 'value_input_option' must be 'RAW' (default) or 'USER_ENTERED'.");
  }

  private static void extractStructuralElements(List<?> elements, StringBuilder out) {
    for (var item : elements) {
      if (!(item instanceof Map<?, ?> el)) {
        continue;
      }
      if (el.get("paragraph") instanceof Map<?, ?> para
          && para.get("elements") instanceof List<?> runs) {
        for (var runObj : runs) {
          if (runObj instanceof Map<?, ?> run
              && run.get("textRun") instanceof Map<?, ?> textRun
              && textRun.get("content") instanceof String s) {
            out.append(s);
          }
        }
      } else if (el.get("table") instanceof Map<?, ?> table
          && table.get("tableRows") instanceof List<?> rows) {
        extractTable(rows, out);
      }
    }
  }

  private static void extractTable(List<?> rows, StringBuilder out) {
    for (var rowObj : rows) {
      if (!(rowObj instanceof Map<?, ?> row) || !(row.get("tableCells") instanceof List<?> cells)) {
        continue;
      }
      var first = true;
      for (var cellObj : cells) {
        if (!first) {
          out.append('\t');
        }
        first = false;
        if (cellObj instanceof Map<?, ?> cell && cell.get("content") instanceof List<?> content) {
          var cellText = new StringBuilder();
          extractStructuralElements(content, cellText);
          out.append(cellText.toString().replaceAll("[\\r\\n]+", " ").trim());
        }
      }
      out.append('\n');
    }
  }
}
