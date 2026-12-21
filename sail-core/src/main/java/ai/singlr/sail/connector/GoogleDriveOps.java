/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import ai.singlr.sail.store.ArtifactKinds;
import java.io.ByteArrayInputStream;
import java.net.URI;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * Google Drive v3 search, export/download, resumable upload, and folder operations for {@link
 * GoogleWorkspaceProvider}.
 */
final class GoogleDriveOps {

  private static final String DRIVE_API = "https://www.googleapis.com/drive/v3/files";
  private static final String GOOGLE_DOC = "application/vnd.google-apps.document";
  private static final String GOOGLE_SHEET = "application/vnd.google-apps.spreadsheet";
  private static final String GOOGLE_SLIDES = "application/vnd.google-apps.presentation";
  private static final String GOOGLE_FOLDER = "application/vnd.google-apps.folder";
  private static final String LIST_FIELDS =
      "files(id,name,mimeType,modifiedTime,size,webViewLink,owners(emailAddress,displayName))";
  private static final Map<String, String> FORMAT_MIME =
      Map.of(
          "text", "text/plain",
          "markdown", "text/markdown",
          "csv", "text/csv",
          "docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
          "xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
          "pptx", "application/vnd.openxmlformats-officedocument.presentationml.presentation",
          "pdf", "application/pdf");

  private GoogleDriveOps() {}

  static void validateSearch(Map<String, Object> args) {
    ConnectorArgs.optionalSingleLine(args, "query", 256);
    ConnectorArgs.optionalId(args, "folder_id", null);
    ConnectorArgs.optionalSingleLine(args, "mime_type", 128);
    ConnectorArgs.optionalInt(args, "limit", 1, 50, 20);
  }

  static void validateExport(Map<String, Object> args) {
    ConnectorArgs.requireId(args, "file_id");
    var format = ConnectorArgs.optionalSingleLine(args, "format", 32);
    if (format != null && !FORMAT_MIME.containsKey(format.toLowerCase(Locale.ROOT))) {
      throw new IllegalArgumentException(
          "Unsupported export format '"
              + format
              + "'; supported: text, markdown, csv, docx, xlsx, pptx, pdf.");
    }
  }

  static void validateUpload(Map<String, Object> args) {
    validateFileName(ConnectorArgs.requireSingleLine(args, "name", 256));
    ConnectorArgs.optionalId(args, "folder_id", null);
    ConnectorArgs.optionalSingleLine(args, "mime_type", 128);
    optionalBoolean(args, "convert");
    ConnectorContentArgs.validateUploadPayloadOrStream(args);
  }

  static void validateListFolder(Map<String, Object> args) {
    ConnectorArgs.optionalId(args, "folder_id", "root");
    ConnectorArgs.optionalInt(args, "limit", 1, 50, 20);
  }

  static void validateCreateFolder(Map<String, Object> args) {
    validateFileName(ConnectorArgs.requireSingleLine(args, "name", 256));
    ConnectorArgs.optionalId(args, "parent_id", null);
  }

  static Map<String, Object> search(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var query = ConnectorArgs.optionalSingleLine(args, "query", 256);
    var folderId = ConnectorArgs.optionalId(args, "folder_id", null);
    var mimeType = ConnectorArgs.optionalSingleLine(args, "mime_type", 128);
    var limit = ConnectorArgs.optionalInt(args, "limit", 1, 50, 20);

    var clauses = new ArrayList<String>();
    clauses.add("trashed = false");
    if (query != null) {
      clauses.add("name contains '" + ConnectorArgs.escapeDriveQueryLiteral(query) + "'");
    }
    if (folderId != null) {
      clauses.add("'" + ConnectorArgs.escapeDriveQueryLiteral(folderId) + "' in parents");
    }
    if (mimeType != null) {
      clauses.add("mimeType = '" + ConnectorArgs.escapeDriveQueryLiteral(mimeType) + "'");
    }
    var url =
        DRIVE_API
            + "?q="
            + ConnectorArgs.encodeQuery(String.join(" and ", clauses))
            + "&pageSize="
            + limit
            + "&supportsAllDrives=true&includeItemsFromAllDrives=true&fields="
            + ConnectorArgs.encodeQuery(LIST_FIELDS);
    return collectFiles(api.jsonCall(connector, "GET", URI.create(url), Map.of(), null));
  }

  static Map<String, Object> listFolder(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var folderId = ConnectorArgs.optionalId(args, "folder_id", "root");
    var limit = ConnectorArgs.optionalInt(args, "limit", 1, 50, 20);
    var query =
        "'" + ConnectorArgs.escapeDriveQueryLiteral(folderId) + "' in parents and trashed = false";
    var url =
        DRIVE_API
            + "?q="
            + ConnectorArgs.encodeQuery(query)
            + "&pageSize="
            + limit
            + "&orderBy=folder,name&supportsAllDrives=true&includeItemsFromAllDrives=true&fields="
            + ConnectorArgs.encodeQuery(LIST_FIELDS);
    var out =
        new LinkedHashMap<>(
            collectFiles(api.jsonCall(connector, "GET", URI.create(url), Map.of(), null)));
    out.put("folder_id", folderId);
    return out;
  }

  static Map<String, Object> createFolder(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var name = validateFileName(ConnectorArgs.requireSingleLine(args, "name", 256));
    var parentId = ConnectorArgs.optionalId(args, "parent_id", null);
    var metadata = new LinkedHashMap<String, Object>();
    metadata.put("name", name);
    metadata.put("mimeType", GOOGLE_FOLDER);
    if (parentId != null) {
      metadata.put("parents", List.of(parentId));
    }
    var url = DRIVE_API + "?supportsAllDrives=true&fields=id,name,mimeType,webViewLink";
    var res = api.jsonCall(connector, "POST", URI.create(url), Map.of(), metadata);
    var out = new LinkedHashMap<String, Object>();
    putIfPresent(out, "id", asString(res.get("id")));
    putIfPresent(out, "name", asString(res.get("name")));
    putIfPresent(out, "mime_type", asString(res.get("mimeType")));
    putIfPresent(out, "web_url", asString(res.get("webViewLink")));
    return out;
  }

  static Map<String, Object> upload(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    return upload(api, connector, args, OAuthResumableUpload.GOOGLE_CHUNK_BYTES);
  }

  static Map<String, Object> upload(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args, int chunkSize) {
    var name = validateFileName(ConnectorArgs.requireSingleLine(args, "name", 256));
    var folderId = ConnectorArgs.optionalId(args, "folder_id", null);
    var explicitMime = ConnectorArgs.optionalSingleLine(args, "mime_type", 128);
    var convert = optionalBoolean(args, "convert");

    var uploadSource = OAuthCallContext.currentUploadSource();
    var sizeBytes = 0L;
    String sourceMime;
    java.io.InputStream stream;
    if (uploadSource != null) {
      if (ConnectorContentArgs.hasInlineUploadPayload(args)) {
        throw new IllegalArgumentException(
            "Do not combine inline 'content'/'content_base64' with a streamed file/artifact upload.");
      }
      stream = uploadSource.stream();
      sizeBytes = uploadSource.sizeBytes();
      sourceMime =
          explicitMime != null
              ? ArtifactKinds.sanitizeMimeType(explicitMime, name)
              : ("application/octet-stream".equals(uploadSource.mimeType())
                  ? ArtifactKinds.inferMimeType(name)
                  : uploadSource.mimeType());
    } else {
      var bytes = ConnectorContentArgs.requireUploadBytes(args);
      stream = new ByteArrayInputStream(bytes);
      sizeBytes = bytes.length;
      sourceMime =
          explicitMime != null
              ? ArtifactKinds.sanitizeMimeType(explicitMime, name)
              : ArtifactKinds.inferMimeType(name);
    }

    var metadata = new LinkedHashMap<String, Object>();
    metadata.put("name", name);
    if (folderId != null) {
      metadata.put("parents", List.of(folderId));
    }
    var targetGoogleMime = convert ? resolveConvertTargetMime(name, sourceMime) : null;
    if (targetGoogleMime != null) {
      metadata.put("mimeType", targetGoogleMime);
    }
    var created =
        OAuthResumableUpload.uploadGoogle(
            api, connector, metadata, stream, sizeBytes, sourceMime, chunkSize);
    var out = new LinkedHashMap<String, Object>();
    putIfPresent(out, "id", asString(created.get("id")));
    putIfPresent(out, "name", asString(created.get("name")));
    putIfPresent(out, "mime_type", asString(created.get("mimeType")));
    putIfPresent(out, "size", asString(created.get("size")));
    putIfPresent(out, "web_url", asString(created.get("webViewLink")));
    out.put("uploaded_bytes", sizeBytes);
    out.put("converted", targetGoogleMime != null);
    return out;
  }

  private static Map<String, Object> collectFiles(Map<String, Object> body) {
    var files = new ArrayList<Map<String, Object>>();
    if (body.get("files") instanceof List<?> rawFiles) {
      for (var item : rawFiles) {
        if (item instanceof Map<?, ?> f) {
          files.add(mapFileSummary(f));
        }
      }
    }
    return Map.of("files", files);
  }

  private static String validateFileName(String name) {
    if (name.indexOf('/') >= 0
        || name.indexOf('\\') >= 0
        || ".".equals(name)
        || "..".equals(name)) {
      throw new IllegalArgumentException(
          "Argument 'name' must be a single filename without paths.");
    }
    return name;
  }

  private static boolean optionalBoolean(Map<String, Object> args, String key) {
    if (args == null || !args.containsKey(key) || args.get(key) == null) {
      return false;
    }
    var raw = args.get(key);
    if (raw instanceof Boolean b) {
      return b;
    }
    if (raw instanceof String s) {
      if ("true".equalsIgnoreCase(s.trim())) {
        return true;
      }
      if ("false".equalsIgnoreCase(s.trim())) {
        return false;
      }
    }
    throw new IllegalArgumentException("Argument '" + key + "' must be a boolean.");
  }

  private static String resolveConvertTargetMime(String filename, String sourceMime) {
    var lower = filename.toLowerCase(Locale.ROOT);
    if (sourceMime.equals(FORMAT_MIME.get("docx"))
        || lower.endsWith(".docx")
        || lower.endsWith(".doc")
        || lower.endsWith(".md")
        || lower.endsWith(".markdown")
        || lower.endsWith(".txt")
        || lower.endsWith(".html")
        || lower.endsWith(".htm")
        || sourceMime.startsWith("text/plain")
        || sourceMime.startsWith("text/markdown")
        || sourceMime.startsWith("text/html")) {
      return GOOGLE_DOC;
    }
    if (sourceMime.equals(FORMAT_MIME.get("xlsx"))
        || lower.endsWith(".xlsx")
        || lower.endsWith(".xls")
        || lower.endsWith(".csv")
        || lower.endsWith(".tsv")
        || sourceMime.startsWith("text/csv")) {
      return GOOGLE_SHEET;
    }
    if (sourceMime.equals(FORMAT_MIME.get("pptx"))
        || lower.endsWith(".pptx")
        || lower.endsWith(".ppt")) {
      return GOOGLE_SLIDES;
    }
    return null;
  }

  static Map<String, Object> export(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var fileId = ConnectorArgs.requireId(args, "file_id");
    var format = ConnectorArgs.optionalSingleLine(args, "format", 32);
    var metaUrl =
        DRIVE_API
            + "/"
            + ConnectorArgs.encodePathSegment(fileId)
            + "?supportsAllDrives=true&fields=id,name,mimeType,size";
    var meta = api.jsonCall(connector, "GET", URI.create(metaUrl), Map.of(), null);
    var name = asString(meta.get("name"));
    var sourceMime = asString(meta.get("mimeType"));

    OAuthApiClient.BinaryHttpTransport.BinaryResponse downloaded;
    String effectiveMime;
    if (sourceMime != null && sourceMime.startsWith("application/vnd.google-apps.")) {
      effectiveMime = resolveExportMime(sourceMime, format);
      var maxBytes =
          OAuthApiSupport.isTextMime(effectiveMime)
              ? OAuthApiClient.MAX_TEXT_DOWNLOAD_BYTES
              : OAuthApiClient.MAX_DOWNLOAD_BYTES;
      var exportUrl =
          DRIVE_API
              + "/"
              + ConnectorArgs.encodePathSegment(fileId)
              + "/export?mimeType="
              + ConnectorArgs.encodeQuery(effectiveMime);
      downloaded =
          api.binaryCall(connector, "GET", URI.create(exportUrl), Map.of(), null, maxBytes);
    } else {
      effectiveMime = sourceMime != null ? sourceMime : "application/octet-stream";
      var maxBytes =
          OAuthApiSupport.isTextMime(effectiveMime)
              ? OAuthApiClient.MAX_TEXT_DOWNLOAD_BYTES
              : OAuthApiClient.MAX_DOWNLOAD_BYTES;
      var mediaUrl =
          DRIVE_API
              + "/"
              + ConnectorArgs.encodePathSegment(fileId)
              + "?alt=media&supportsAllDrives=true";
      downloaded = api.binaryCall(connector, "GET", URI.create(mediaUrl), Map.of(), null, maxBytes);
    }
    return OAuthApiSupport.buildDownloadResult("file_id", fileId, name, effectiveMime, downloaded);
  }

  private static String resolveExportMime(String sourceMime, String format) {
    if ("application/vnd.google-apps.folder".equals(sourceMime)
        || "application/vnd.google-apps.shortcut".equals(sourceMime)) {
      throw new IllegalArgumentException(
          "Google Drive folders and shortcuts cannot be exported as files.");
    }
    if (format != null) {
      var mapped = FORMAT_MIME.get(format.toLowerCase(Locale.ROOT));
      if (mapped == null) {
        throw new IllegalArgumentException("Unsupported export format: " + format);
      }
      return mapped;
    }
    return switch (sourceMime) {
      case GOOGLE_DOC -> "text/markdown";
      case GOOGLE_SHEET -> "text/csv";
      case GOOGLE_SLIDES -> "text/plain";
      default -> "application/pdf";
    };
  }

  private static Map<String, Object> mapFileSummary(Map<?, ?> f) {
    var out = new LinkedHashMap<String, Object>();
    putIfPresent(out, "id", asString(f.get("id")));
    putIfPresent(out, "name", asString(f.get("name")));
    putIfPresent(out, "mime_type", asString(f.get("mimeType")));
    putIfPresent(out, "modified_at", asString(f.get("modifiedTime")));
    putIfPresent(out, "size", asString(f.get("size")));
    putIfPresent(out, "web_url", asString(f.get("webViewLink")));
    if (f.get("owners") instanceof List<?> owners && !owners.isEmpty()) {
      var emails = new ArrayList<String>();
      for (var o : owners) {
        if (o instanceof Map<?, ?> om) {
          var email = asString(om.get("emailAddress"));
          if (email != null) {
            emails.add(email);
          }
        }
      }
      if (!emails.isEmpty()) {
        out.put("owners", emails);
      }
    }
    return out;
  }

  private static void putIfPresent(Map<String, Object> map, String key, Object val) {
    if (val != null) {
      map.put(key, val);
    }
  }

  private static String asString(Object raw) {
    return raw == null ? null : String.valueOf(raw);
  }
}
