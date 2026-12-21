/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Plain-text and speaker-notes extraction helpers for Google Slides v1 responses. */
final class GoogleSlidesText {

  private GoogleSlidesText() {}

  static Map<String, Object> summarizeSlide(int index, Map<?, ?> slide) {
    var out = new LinkedHashMap<String, Object>();
    out.put("index", index);
    if (slide.get("objectId") instanceof String id) {
      out.put("object_id", id);
    }
    var text = new StringBuilder();
    if (slide.get("pageElements") instanceof List<?> elements) {
      extractElementsText(elements, text);
    }
    out.put("text", text.toString().trim());
    if (slide.get("slideProperties") instanceof Map<?, ?> props
        && props.get("notesPage") instanceof Map<?, ?> notesPage
        && notesPage.get("pageElements") instanceof List<?> notesElements) {
      var notes = new StringBuilder();
      extractElementsText(notesElements, notes);
      var trimmed = notes.toString().trim();
      if (!trimmed.isEmpty()) {
        out.put("speaker_notes", trimmed);
      }
    }
    return out;
  }

  private static void extractElementsText(List<?> elements, StringBuilder out) {
    for (var item : elements) {
      if (!(item instanceof Map<?, ?> el)) {
        continue;
      }
      if (el.get("shape") instanceof Map<?, ?> shape
          && shape.get("text") instanceof Map<?, ?> text
          && text.get("textElements") instanceof List<?> runs) {
        extractTextElements(runs, out);
      } else if (el.get("table") instanceof Map<?, ?> table
          && table.get("tableRows") instanceof List<?> rows) {
        extractTable(rows, out);
      }
    }
  }

  private static void extractTextElements(List<?> runs, StringBuilder out) {
    for (var runObj : runs) {
      if (runObj instanceof Map<?, ?> run
          && run.get("textRun") instanceof Map<?, ?> textRun
          && textRun.get("content") instanceof String content) {
        out.append(content);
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
        if (cellObj instanceof Map<?, ?> cell
            && cell.get("text") instanceof Map<?, ?> text
            && text.get("textElements") instanceof List<?> runs) {
          var cellBuf = new StringBuilder();
          extractTextElements(runs, cellBuf);
          out.append(cellBuf.toString().replaceAll("[\\r\\n]+", " ").trim());
        }
      }
      out.append('\n');
    }
  }
}
