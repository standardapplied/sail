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
 * First-class host-side Microsoft 365 connector provider ({@code microsoft_365}) over Microsoft
 * Graph v1.0 (OneDrive, SharePoint, Excel workbooks, Outlook Mail, and Calendar). Zero OAuth tokens
 * ever leave the Sail host; {@code mail.send} is always Inbox-gated unless denied.
 */
public final class Microsoft365Provider implements ConnectorProvider {

  private static final List<ToolSpec> TOOLS =
      List.of(
          new ToolSpec(
              "drive.search",
              "Search files in OneDrive or a SharePoint team site.",
              ToolEffect.READ,
              Map.of(
                  "query", "Search text",
                  "site_id", "Optional SharePoint site id (defaults to personal OneDrive)",
                  "limit", "Optional max items (1-50, default 20)")),
          new ToolSpec(
              "drive.download",
              "Download a file from OneDrive or SharePoint.",
              ToolEffect.READ,
              Map.of(
                  "item_id", "Microsoft Graph drive item id",
                  "site_id", "Optional SharePoint site id")),
          new ToolSpec(
              "drive.upload",
              "Upload a file (up to 50 MiB via --file/--artifact or 40 KiB inline) to OneDrive or SharePoint.",
              ToolEffect.WRITE,
              Map.of(
                  "path", "Relative path (e.g. Reports/summary.md)",
                  "content", "UTF-8 text content (if not using --file/--artifact)",
                  "content_base64",
                      "Base64-encoded binary content (if not using --file/--artifact)",
                  "site_id", "Optional SharePoint site id")),
          new ToolSpec(
              "drive.list_folder",
              "List items inside a OneDrive or SharePoint folder.",
              ToolEffect.READ,
              Map.of(
                  "item_id", "Optional folder item id (mutually exclusive with path)",
                  "path", "Optional relative folder path (defaults to root when omitted)",
                  "site_id", "Optional SharePoint site id",
                  "limit", "Optional max items (1-50, default 20)")),
          new ToolSpec(
              "drive.create_folder",
              "Create a new folder in OneDrive or SharePoint.",
              ToolEffect.WRITE,
              Map.of(
                  "name", "Folder name",
                  "parent_id", "Optional parent folder item id (defaults to root)",
                  "site_id", "Optional SharePoint site id")),
          new ToolSpec(
              "drive.export_pdf",
              "Convert and download a OneDrive/SharePoint Office document as PDF.",
              ToolEffect.READ,
              Map.of(
                  "item_id", "Microsoft Graph drive item id",
                  "site_id", "Optional SharePoint site id")),
          new ToolSpec(
              "excel.read_range",
              "Read cell values from an Excel workbook worksheet range.",
              ToolEffect.READ,
              Map.of(
                  "item_id", "Drive item id of the .xlsx workbook",
                  "worksheet", "Worksheet name (e.g. Sheet1)",
                  "address", "A1 notation range (e.g. A1:F50)",
                  "site_id", "Optional SharePoint site id")),
          new ToolSpec(
              "excel.write_range",
              "Write cell values to an Excel workbook worksheet range.",
              ToolEffect.WRITE,
              Map.of(
                  "item_id", "Drive item id of the .xlsx workbook",
                  "worksheet", "Worksheet name",
                  "address", "A1 notation range matching values dimensions",
                  "values", "2D array of cell values",
                  "site_id", "Optional SharePoint site id")),
          new ToolSpec(
              "excel.list_worksheets",
              "List worksheets in an Excel workbook.",
              ToolEffect.READ,
              Map.of(
                  "item_id", "Drive item id of the .xlsx workbook",
                  "site_id", "Optional SharePoint site id")),
          new ToolSpec(
              "sites.search",
              "Search SharePoint sites to discover site_id values.",
              ToolEffect.READ,
              Map.of(
                  "query", "Search text",
                  "limit", "Optional max sites (1-50, default 20)")),
          new ToolSpec(
              "mail.search",
              "Search or list Outlook mail messages.",
              ToolEffect.READ,
              Map.of(
                  "query", "Optional Graph $search query string",
                  "limit", "Optional max messages (1-20, default 10)")),
          new ToolSpec(
              "mail.read",
              "Read full headers and plain-text body of an Outlook message.",
              ToolEffect.READ,
              Map.of("message_id", "Outlook message id")),
          new ToolSpec(
              "mail.draft",
              "Create an Outlook draft message.",
              ToolEffect.WRITE,
              Map.of(
                  "to", "Recipient email or list of emails",
                  "subject", "Email subject line",
                  "body", "Plain-text UTF-8 email body",
                  "cc", "Optional CC email(s)",
                  "bcc", "Optional BCC email(s)")),
          new ToolSpec(
              "mail.send",
              "Send an email via Outlook (always requires Inbox approval unless denied).",
              ToolEffect.WRITE,
              Map.of(
                  "to", "Recipient email or list of emails",
                  "subject", "Email subject line",
                  "body", "Plain-text UTF-8 email body",
                  "cc", "Optional CC email(s)",
                  "bcc", "Optional BCC email(s)"),
              true),
          new ToolSpec(
              "calendar.list",
              "List Outlook calendar events.",
              ToolEffect.READ,
              Map.of(
                  "time_min", "Optional ISO-8601 start bound",
                  "time_max", "Optional ISO-8601 end bound",
                  "limit", "Optional max events (1-50, default 20)")),
          new ToolSpec(
              "calendar.create",
              "Create an Outlook calendar event.",
              ToolEffect.WRITE,
              Map.of(
                  "summary", "Event subject/title",
                  "start", "ISO-8601 start timestamp with offset or Z",
                  "end", "ISO-8601 end timestamp with offset or Z",
                  "description", "Optional event body",
                  "location", "Optional event location",
                  "attendees", "Optional attendee email(s)")));

  private final OAuthApiClient api;

  public Microsoft365Provider(
      ConnectorStore connectorStore, OAuthAppStore oauthAppStore, OAuthTokenClient oauthClient) {
    this(new OAuthApiClient(connectorStore, oauthAppStore, oauthClient));
  }

  Microsoft365Provider(OAuthApiClient api) {
    this.api = Objects.requireNonNull(api, "api");
  }

  @Override
  public ConnectorProviderKind kind() {
    return ConnectorProviderKind.MICROSOFT_365;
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
        Ms365DriveExcelOps.validateDriveSearch(safeArgs);
        yield ToolEffect.READ;
      }
      case "drive.download" -> {
        Ms365DriveExcelOps.validateDriveDownload(safeArgs);
        yield ToolEffect.READ;
      }
      case "drive.upload" -> {
        Ms365DriveExcelOps.validateDriveUpload(safeArgs);
        yield ToolEffect.WRITE;
      }
      case "drive.list_folder" -> {
        Ms365DriveExcelOps.validateDriveListFolder(safeArgs);
        yield ToolEffect.READ;
      }
      case "drive.create_folder" -> {
        Ms365DriveExcelOps.validateDriveCreateFolder(safeArgs);
        yield ToolEffect.WRITE;
      }
      case "drive.export_pdf" -> {
        Ms365DriveExcelOps.validateDriveExportPdf(safeArgs);
        yield ToolEffect.READ;
      }
      case "excel.read_range" -> {
        Ms365WorkbookSitesOps.validateExcelRead(safeArgs);
        yield ToolEffect.READ;
      }
      case "excel.write_range" -> {
        Ms365WorkbookSitesOps.validateExcelWrite(safeArgs);
        yield ToolEffect.WRITE;
      }
      case "excel.list_worksheets" -> {
        Ms365WorkbookSitesOps.validateExcelListWorksheets(safeArgs);
        yield ToolEffect.READ;
      }
      case "sites.search" -> {
        Ms365WorkbookSitesOps.validateSitesSearch(safeArgs);
        yield ToolEffect.READ;
      }
      case "mail.search" -> {
        Ms365MailOps.validateSearch(safeArgs);
        yield ToolEffect.READ;
      }
      case "mail.read" -> {
        Ms365MailOps.validateRead(safeArgs);
        yield ToolEffect.READ;
      }
      case "mail.draft", "mail.send" -> {
        Ms365MailOps.validateCompose(safeArgs);
        yield ToolEffect.WRITE;
      }
      case "calendar.list" -> {
        Ms365CalendarOps.validateList(safeArgs);
        yield ToolEffect.READ;
      }
      case "calendar.create" -> {
        Ms365CalendarOps.validateCreate(safeArgs);
        yield ToolEffect.WRITE;
      }
      default ->
          throw new IllegalArgumentException("Unknown microsoft_365 tool '" + toolName + "'.");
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
      case "drive.search" -> Ms365DriveExcelOps.driveSearch(api, connector, safeArgs);
      case "drive.download" -> Ms365DriveExcelOps.driveDownload(api, connector, safeArgs);
      case "drive.upload" -> Ms365DriveExcelOps.driveUpload(api, connector, safeArgs);
      case "drive.list_folder" -> Ms365DriveExcelOps.driveListFolder(api, connector, safeArgs);
      case "drive.create_folder" -> Ms365DriveExcelOps.driveCreateFolder(api, connector, safeArgs);
      case "drive.export_pdf" -> Ms365DriveExcelOps.driveExportPdf(api, connector, safeArgs);
      case "excel.read_range" -> Ms365WorkbookSitesOps.excelReadRange(api, connector, safeArgs);
      case "excel.write_range" -> Ms365WorkbookSitesOps.excelWriteRange(api, connector, safeArgs);
      case "excel.list_worksheets" ->
          Ms365WorkbookSitesOps.excelListWorksheets(api, connector, safeArgs);
      case "sites.search" -> Ms365WorkbookSitesOps.sitesSearch(api, connector, safeArgs);
      case "mail.search" -> Ms365MailOps.search(api, connector, safeArgs);
      case "mail.read" -> Ms365MailOps.read(api, connector, safeArgs);
      case "mail.draft" -> Ms365MailOps.draft(api, connector, safeArgs);
      case "mail.send" -> Ms365MailOps.send(api, connector, safeArgs);
      case "calendar.list" -> Ms365CalendarOps.list(api, connector, safeArgs);
      case "calendar.create" -> Ms365CalendarOps.create(api, connector, safeArgs);
      default ->
          throw new IllegalArgumentException("Unknown microsoft_365 tool '" + toolName + "'.");
    };
  }
}
