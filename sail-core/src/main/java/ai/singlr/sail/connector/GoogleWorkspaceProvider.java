/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary;
import ai.singlr.sail.connector.ConnectorTypes.ToolEffect;
import ai.singlr.sail.connector.ConnectorTypes.ToolSpec;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * First-class host-side Google Workspace connector provider ({@code google_workspace}) backed by
 * Google Drive v3, Docs v1, Sheets v4, Gmail v1, and Calendar v3 REST APIs over {@link
 * OAuthApiClient}. Zero OAuth tokens ever leave the Sail host; {@code gmail.send} is always
 * Inbox-gated unless denied.
 */
public final class GoogleWorkspaceProvider implements ConnectorProvider {

  private static final List<ToolSpec> TOOLS =
      List.of(
          new ToolSpec(
              "drive.search",
              "Search files in Google Drive (including shared drives).",
              ToolEffect.READ,
              Map.of(
                  "query", "Optional filename substring filter",
                  "folder_id", "Optional parent folder id",
                  "mime_type", "Optional exact MIME type filter",
                  "limit", "Optional max results (1-50, default 20)")),
          new ToolSpec(
              "drive.export",
              "Export a Google Doc/Sheet/Slides or download a Drive file.",
              ToolEffect.READ,
              Map.of(
                  "file_id", "Google Drive file id",
                  "format", "Optional export format: text, markdown, csv, docx, xlsx, pptx, pdf")),
          new ToolSpec(
              "drive.upload",
              "Upload a file (up to 50 MiB streamed or 40 KiB inline) to Google Drive.",
              ToolEffect.WRITE,
              Map.of(
                  "name", "Target filename in Drive",
                  "folder_id", "Optional parent folder id",
                  "mime_type", "Optional MIME type override",
                  "convert",
                      "Optional boolean: convert docx/xlsx/pptx to native Google Doc/Sheet/Slides",
                  "content", "Optional inline UTF-8 text (if not streaming a file or artifact)",
                  "content_base64",
                      "Optional inline base64 bytes (if not streaming a file or artifact)")),
          new ToolSpec(
              "drive.list_folder",
              "List files and subfolders inside a Google Drive folder.",
              ToolEffect.READ,
              Map.of(
                  "folder_id", "Optional folder id (defaults to 'root')",
                  "limit", "Optional max items (1-50, default 20)")),
          new ToolSpec(
              "drive.create_folder",
              "Create a new folder in Google Drive.",
              ToolEffect.WRITE,
              Map.of(
                  "name", "Folder name",
                  "parent_id", "Optional parent folder id")),
          new ToolSpec(
              "docs.read",
              "Read plain text content and metadata of a Google Doc.",
              ToolEffect.READ,
              Map.of("document_id", "Google Docs document id")),
          new ToolSpec(
              "docs.create",
              "Create a new Google Doc with optional initial text.",
              ToolEffect.WRITE,
              Map.of(
                  "title", "Document title",
                  "content", "Optional initial UTF-8 text")),
          new ToolSpec(
              "docs.append",
              "Append text to the end of an existing Google Doc.",
              ToolEffect.WRITE,
              Map.of(
                  "document_id", "Google Docs document id",
                  "content", "UTF-8 text to append")),
          new ToolSpec(
              "sheets.read",
              "Read cell values from a Google Sheet A1 range.",
              ToolEffect.READ,
              Map.of(
                  "spreadsheet_id", "Google Sheets spreadsheet id",
                  "range", "A1 notation range (e.g. Sheet1!A1:F50)")),
          new ToolSpec(
              "sheets.write",
              "Write or append cell values in a Google Sheet A1 range.",
              ToolEffect.WRITE,
              Map.of(
                  "spreadsheet_id", "Google Sheets spreadsheet id",
                  "range", "A1 notation range",
                  "values", "2D array of cell values",
                  "mode", "Optional: overwrite (default) or append",
                  "value_input_option", "Optional: RAW (default, safe) or USER_ENTERED")),
          new ToolSpec(
              "sheets.list_tabs",
              "List worksheet tabs and grid dimensions in a Google Sheet.",
              ToolEffect.READ,
              Map.of("spreadsheet_id", "Google Sheets spreadsheet id")),
          new ToolSpec(
              "sheets.create",
              "Create a new Google Sheet with optional worksheet tab names.",
              ToolEffect.WRITE,
              Map.of(
                  "title", "Spreadsheet title",
                  "tabs", "Optional array of worksheet tab names (up to 20)")),
          new ToolSpec(
              "slides.read",
              "Read slide text and speaker notes from a Google Slides presentation.",
              ToolEffect.READ,
              Map.of("presentation_id", "Google Slides presentation id")),
          new ToolSpec(
              "slides.create",
              "Create a new Google Slides presentation with optional slides.",
              ToolEffect.WRITE,
              Map.of(
                  "title", "Presentation title",
                  "slides", "Optional array of {title, body} slide definitions (up to 50)")),
          new ToolSpec(
              "gmail.search",
              "Search Gmail messages and return metadata summaries.",
              ToolEffect.READ,
              Map.of(
                  "query", "Optional Gmail search query (e.g. from:alice is:unread)",
                  "limit", "Optional max messages (1-20, default 10)")),
          new ToolSpec(
              "gmail.read",
              "Read full headers and decoded text body of a Gmail message.",
              ToolEffect.READ,
              Map.of("message_id", "Gmail message id")),
          new ToolSpec(
              "gmail.draft",
              "Create a Gmail draft message.",
              ToolEffect.WRITE,
              Map.of(
                  "to", "Recipient email or list of emails",
                  "subject", "Email subject line",
                  "body", "Plain-text UTF-8 email body",
                  "cc", "Optional CC email(s)",
                  "bcc", "Optional BCC email(s)",
                  "thread_id", "Optional Gmail thread id to reply within")),
          new ToolSpec(
              "gmail.send",
              "Send an email via Gmail (always requires Inbox approval unless denied).",
              ToolEffect.WRITE,
              Map.of(
                  "to", "Recipient email or list of emails",
                  "subject", "Email subject line",
                  "body", "Plain-text UTF-8 email body",
                  "cc", "Optional CC email(s)",
                  "bcc", "Optional BCC email(s)",
                  "thread_id", "Optional Gmail thread id to reply within"),
              true),
          new ToolSpec(
              "calendar.list",
              "List Google Calendar events ordered by start time.",
              ToolEffect.READ,
              Map.of(
                  "calendar_id", "Optional calendar id (default 'primary')",
                  "time_min", "Optional ISO-8601 start bound",
                  "time_max", "Optional ISO-8601 end bound",
                  "query", "Optional free-text filter",
                  "limit", "Optional max events (1-50, default 20)")),
          new ToolSpec(
              "calendar.create",
              "Create a Google Calendar event.",
              ToolEffect.WRITE,
              Map.of(
                  "calendar_id", "Optional calendar id (default 'primary')",
                  "summary", "Event title",
                  "start", "ISO-8601 start timestamp with offset or Z",
                  "end", "ISO-8601 end timestamp with offset or Z",
                  "description", "Optional event description",
                  "location", "Optional event location",
                  "attendees", "Optional attendee email(s)")));

  private final OAuthApiClient api;

  public GoogleWorkspaceProvider(
      ConnectorStore connectorStore, OAuthAppStore oauthAppStore, OAuthTokenClient oauthClient) {
    this(new OAuthApiClient(connectorStore, oauthAppStore, oauthClient));
  }

  GoogleWorkspaceProvider(OAuthApiClient api) {
    this.api = Objects.requireNonNull(api, "api");
  }

  @Override
  public ConnectorProviderKind kind() {
    return ConnectorProviderKind.GOOGLE_WORKSPACE;
  }

  @Override
  public List<ToolSpec> tools(ConnectorSummary connector) {
    return TOOLS;
  }

  @Override
  public ToolEffect classifyEffect(
      ConnectorSummary connector, String toolName, Map<String, Object> args) {
    var safeArgs = args == null ? Map.<String, Object>of() : args;
    return switch (toolName) {
      case "drive.search" -> {
        GoogleDriveOps.validateSearch(safeArgs);
        yield ToolEffect.READ;
      }
      case "drive.export" -> {
        GoogleDriveOps.validateExport(safeArgs);
        yield ToolEffect.READ;
      }
      case "drive.upload" -> {
        GoogleDriveOps.validateUpload(safeArgs);
        yield ToolEffect.WRITE;
      }
      case "drive.list_folder" -> {
        GoogleDriveOps.validateListFolder(safeArgs);
        yield ToolEffect.READ;
      }
      case "drive.create_folder" -> {
        GoogleDriveOps.validateCreateFolder(safeArgs);
        yield ToolEffect.WRITE;
      }
      case "docs.read" -> {
        GoogleDocsSheetsOps.validateDocsRead(safeArgs);
        yield ToolEffect.READ;
      }
      case "docs.create" -> {
        GoogleDocsSheetsOps.validateDocsCreate(safeArgs);
        yield ToolEffect.WRITE;
      }
      case "docs.append" -> {
        GoogleDocsSheetsOps.validateDocsAppend(safeArgs);
        yield ToolEffect.WRITE;
      }
      case "sheets.read" -> {
        GoogleDocsSheetsOps.validateSheetsRead(safeArgs);
        yield ToolEffect.READ;
      }
      case "sheets.write" -> {
        GoogleDocsSheetsOps.validateSheetsWrite(safeArgs);
        yield ToolEffect.WRITE;
      }
      case "sheets.list_tabs" -> {
        GoogleDocsSheetsOps.validateSheetsListTabs(safeArgs);
        yield ToolEffect.READ;
      }
      case "sheets.create" -> {
        GoogleDocsSheetsOps.validateSheetsCreate(safeArgs);
        yield ToolEffect.WRITE;
      }
      case "slides.read" -> {
        GoogleSlidesOps.validateSlidesRead(safeArgs);
        yield ToolEffect.READ;
      }
      case "slides.create" -> {
        GoogleSlidesOps.validateSlidesCreate(safeArgs);
        yield ToolEffect.WRITE;
      }
      case "gmail.search" -> {
        GoogleGmailCalendarOps.validateGmailSearch(safeArgs);
        yield ToolEffect.READ;
      }
      case "gmail.read" -> {
        GoogleGmailCalendarOps.validateGmailRead(safeArgs);
        yield ToolEffect.READ;
      }
      case "gmail.draft", "gmail.send" -> {
        GoogleGmailCalendarOps.validateGmailCompose(safeArgs);
        yield ToolEffect.WRITE;
      }
      case "calendar.list" -> {
        GoogleGmailCalendarOps.validateCalendarList(safeArgs);
        yield ToolEffect.READ;
      }
      case "calendar.create" -> {
        GoogleGmailCalendarOps.validateCalendarCreate(safeArgs);
        yield ToolEffect.WRITE;
      }
      default ->
          throw new IllegalArgumentException("Unknown google_workspace tool '" + toolName + "'.");
    };
  }

  @Override
  public Map<String, Object> execute(
      ConnectorRecord connector,
      Map<String, String> credentials,
      String toolName,
      Map<String, Object> args) {
    var safeArgs = args == null ? Map.<String, Object>of() : args;
    return switch (toolName) {
      case "drive.search" -> GoogleDriveOps.search(api, connector, safeArgs);
      case "drive.export" -> GoogleDriveOps.export(api, connector, safeArgs);
      case "drive.upload" -> GoogleDriveOps.upload(api, connector, safeArgs);
      case "drive.list_folder" -> GoogleDriveOps.listFolder(api, connector, safeArgs);
      case "drive.create_folder" -> GoogleDriveOps.createFolder(api, connector, safeArgs);
      case "docs.read" -> GoogleDocsSheetsOps.docsRead(api, connector, safeArgs);
      case "docs.create" -> GoogleDocsSheetsOps.docsCreate(api, connector, safeArgs);
      case "docs.append" -> GoogleDocsSheetsOps.docsAppend(api, connector, safeArgs);
      case "sheets.read" -> GoogleDocsSheetsOps.sheetsRead(api, connector, safeArgs);
      case "sheets.write" -> GoogleDocsSheetsOps.sheetsWrite(api, connector, safeArgs);
      case "sheets.list_tabs" -> GoogleDocsSheetsOps.sheetsListTabs(api, connector, safeArgs);
      case "sheets.create" -> GoogleDocsSheetsOps.sheetsCreate(api, connector, safeArgs);
      case "slides.read" -> GoogleSlidesOps.slidesRead(api, connector, safeArgs);
      case "slides.create" -> GoogleSlidesOps.slidesCreate(api, connector, safeArgs);
      case "gmail.search" -> GoogleGmailCalendarOps.gmailSearch(api, connector, safeArgs);
      case "gmail.read" -> GoogleGmailCalendarOps.gmailRead(api, connector, safeArgs);
      case "gmail.draft" -> GoogleGmailCalendarOps.gmailDraft(api, connector, safeArgs);
      case "gmail.send" -> GoogleGmailCalendarOps.gmailSend(api, connector, safeArgs);
      case "calendar.list" -> GoogleGmailCalendarOps.calendarList(api, connector, safeArgs);
      case "calendar.create" -> GoogleGmailCalendarOps.calendarCreate(api, connector, safeArgs);
      default ->
          throw new IllegalArgumentException("Unknown google_workspace tool '" + toolName + "'.");
    };
  }
}
