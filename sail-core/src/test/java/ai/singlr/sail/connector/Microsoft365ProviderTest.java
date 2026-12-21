/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorScope;
import ai.singlr.sail.connector.ConnectorTypes.ToolEffect;
import ai.singlr.sail.connector.ConnectorTypes.UpdateConnector;
import ai.singlr.sail.connector.ConnectorTypes.UpsertOAuthApp;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.net.InetAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** End-to-end host tests for all 11 {@link Microsoft365Provider} Graph v1.0 tools and guards. */
class Microsoft365ProviderTest {

  @TempDir Path tempDir;
  private Sqlite db;
  private ConnectorStore store;
  private OAuthAppStore oauthApps;
  private ChannelStore channels;
  private AtomicReference<Instant> now;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    now = new AtomicReference<>(Instant.parse("2026-12-20T18:00:00Z"));
    var streamLog = new StreamLog(db, (e, a) -> {});
    var secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
    store = new ConnectorStore(db, secrets, now::get);
    oauthApps = new OAuthAppStore(db, secrets, now::get);
    channels = new ChannelStore(db, streamLog);
    db.execute(
        "INSERT INTO fdes (id, handle, display_name, email, role, status, created_at)"
            + " VALUES ('fde_ada', 'ada', 'Ada', 'ada@example.com', 'admin', 'active', 1)");
    oauthApps.upsertPositioned(
        "ada",
        ConnectorProviderKind.MICROSOFT_365,
        new UpsertOAuthApp(
            "ms-client",
            "ms-secret",
            false,
            "contoso.onmicrosoft.com",
            "https://sail.example.com"));
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void executesAllMicrosoft365ToolsEnforcesSsrfNoAuthDownloadAndAlwaysGate() throws Exception {
    var channelId = channels.createChannel("fde_ada", "c-ops", "ops").value().id();
    var seenUrls = new ArrayList<String>();
    var downloadAuthHeader = new AtomicReference<String>("sentinel");
    var downloadUrlToReturn =
        new AtomicReference<>("https://contoso.sharepoint.com/download/item123?tempauth=xyz");

    var oauthClient =
        new OAuthTokenClient(
            (method, uri, headers, body) ->
                new OAuthTokenClient.HttpTransport.Response(
                    200, "{\"access_token\":\"ms_rotated_tok_777\",\"expires_in\":3600}"),
            now::get);

    OAuthApiClient.BinaryHttpTransport apiTransport =
        (method, uri, headers, body, maxBytes) -> {
          seenUrls.add(method + " " + uri);
          var s = uri.toString();
          if (s.contains("/root/search(")) {
            return bin(
                200,
                """
                {"value":[{"id":"it1","name":"Budget.xlsx","size":4096,"lastModifiedDateTime":"2026-12-20T09:00:00Z","webUrl":"https://contoso.sharepoint.com/Budget.xlsx","file":{"mimeType":"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"}}]}""");
          }
          if (s.contains("/items/it1?$select=")) {
            return bin(
                200,
                "{\"id\":\"it1\",\"name\":\"Budget.xlsx\",\"size\":4,\"file\":{\"mimeType\":\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet\"},\"@microsoft.graph.downloadUrl\":\""
                    + downloadUrlToReturn.get()
                    + "\"}");
          }
          if (s.contains("/items/folder1?$select=")) {
            return bin(200, "{\"id\":\"folder1\",\"name\":\"Docs\"}");
          }
          if (s.contains("/root:/") && s.endsWith(":/content") && "PUT".equals(method)) {
            return bin(
                201,
                "{\"id\":\"up1\",\"name\":\"q4.md\",\"size\":"
                    + (body == null ? 0 : body.length)
                    + ",\"webUrl\":\"https://contoso.sharepoint.com/Reports/q4.md\"}");
          }
          if (s.contains("/workbook/worksheets(") && "GET".equals(method)) {
            return bin(
                200, "{\"address\":\"Sheet1!A1:B2\",\"values\":[[\"Q\",\"Val\"],[\"Q4\",42]]}");
          }
          if (s.contains("/workbook/worksheets(") && "PATCH".equals(method)) {
            return bin(200, "{\"address\":\"Sheet1!A2:B2\",\"values\":[[\"Q4\",99]]}");
          }
          if (s.contains("/me/messages?") && "GET".equals(method)) {
            return bin(
                200,
                """
                {"value":[{"id":"om1","conversationId":"c1","subject":"Renewal","from":{"emailAddress":{"address":"cfo@example.com"}},"toRecipients":[{"emailAddress":{"address":"ada@example.com"}}],"receivedDateTime":"2026-12-20T12:00:00Z","bodyPreview":"Looks good","isRead":false}]}""");
          }
          if (s.contains("/me/messages/om1?") && "GET".equals(method)) {
            assertEquals("outlook.body-content-type=\"text\"", headers.get("Prefer"));
            return bin(
                200,
                """
                {"id":"om1","conversationId":"c1","subject":"Renewal","from":{"emailAddress":{"address":"cfo@example.com"}},"toRecipients":[{"emailAddress":{"address":"ada@example.com"}}],"ccRecipients":[{"emailAddress":{"address":"legal@example.com"}}],"body":{"contentType":"text","content":"Approved for Q4"}}""");
          }
          if (s.endsWith("/me/messages") && "POST".equals(method)) {
            return bin(
                201,
                "{\"id\":\"od1\",\"conversationId\":\"c2\",\"subject\":\"Draft\",\"webLink\":\"https://outlook.office.com/od1\"}");
          }
          if (s.endsWith("/me/sendMail") && "POST".equals(method)) {
            return bin(202, "");
          }
          if (s.contains("/me/calendarView?") || s.contains("/me/events?")) {
            return bin(
                200,
                """
                {"value":[{"id":"mev1","subject":"Finance Review","start":{"dateTime":"2026-12-21T14:00:00"},"end":{"dateTime":"2026-12-21T15:00:00"},"location":{"displayName":"Room A"},"webLink":"https://outlook.office.com/mev1","isCancelled":false,"attendees":[{"emailAddress":{"address":"bob@example.com"}}]}]}""");
          }
          if (s.endsWith("/me/events") && "POST".equals(method)) {
            return bin(
                201,
                """
                {"id":"mev2","subject":"Kickoff","start":{"dateTime":"2026-12-23T10:00:00"},"end":{"dateTime":"2026-12-23T11:00:00"},"webLink":"https://outlook.office.com/mev2"}""");
          }
          return bin(500, "{\"error\":{\"message\":\"secret leak ms_access_tok_123\"}}");
        };

    var validator =
        TransportValidator.strict(
            host -> {
              if ("metadata.internal.test".equals(host)) {
                return new InetAddress[] {InetAddress.getByName("169.254.169.254")};
              }
              return new InetAddress[] {InetAddress.getByName("13.107.136.9")};
            });
    HttpApiConnectorProvider.HttpExecutor downloadExecutor =
        (method, uri, pinned, headers, body) -> {
          downloadAuthHeader.set(headers.get("Authorization"));
          return new HttpApiConnectorProvider.HttpExecutor.HttpResult(
              200, Map.of(), new byte[] {0x50, 0x4B, 0x05, 0x06}, false);
        };

    var api =
        new OAuthApiClient(
            store, oauthApps, oauthClient, validator, apiTransport, downloadExecutor);
    var provider = new Microsoft365Provider(api);
    var router = new ConnectorRouter(store, List.of(provider));

    var saved =
        store
            .saveOAuthConnectionPositioned(
                "ada",
                null,
                "ms365",
                "Ada MS365",
                ConnectorScope.PERSON,
                null,
                "fde_ada",
                ConnectorProviderKind.MICROSOFT_365,
                "ada@contoso.com",
                Map.of(
                    "access_token",
                    "ms_access_tok_123",
                    "refresh_token",
                    "ms_refresh_tok_456",
                    "expires_at",
                    Long.toString(now.get().plusSeconds(3600).getEpochSecond())),
                OAuthTokenClient.MICROSOFT_DEFAULT_SCOPES)
            .value();
    store.updatePositioned(
        "ada",
        saved.id(),
        true,
        "fde_ada",
        new UpdateConnector(null, null, null, null, Map.of("*", ToolPolicy.AUTO)));
    var rec = router.resolveVisible("fde_ada", channelId, true, "ms365");

    assertEquals(16, router.listVisible("fde_ada", channelId, true).getFirst().tools().size());
    // mail.send is always gated even with "*": AUTO!
    assertEquals(
        ToolPolicy.ASK_INBOX,
        router
            .evaluateCall(
                rec,
                "mail.send",
                Map.of("to", "bob@example.com", "subject", "Hi", "body", "Hello"),
                false)
            .policy());

    assertTrue(OAuthTokenClient.MICROSOFT_DEFAULT_SCOPES.contains("Mail.ReadWrite"));
    assertTrue(OAuthTokenClient.MICROSOFT_DEFAULT_SCOPES.contains("Files.ReadWrite.All"));

    // 1. drive.search with real composite comma-delimited SharePoint site_id + OData quote escape.
    var realSiteId =
        "contoso.sharepoint.com,130df549-1234-4abc-9def-000000000001,427124d7-5678-4abc-9def-000000000002";
    var search =
        router.call(
            rec, "drive.search", Map.of("query", "Q4's Budget", "site_id", realSiteId, "limit", 5));
    assertEquals(ToolEffect.READ, search.effect());
    assertTrue(seenUrls.getLast().contains("/sites/contoso.sharepoint.com%2C130df549-"));
    assertTrue(seenUrls.getLast().contains("Q4%27%27s"));
    assertEquals(1, ((List<?>) search.output().get("items")).size());

    // 2. drive.download sends ZERO Authorization header to pre-signed URL.
    var dl = router.call(rec, "drive.download", Map.of("item_id", "it1"));
    assertNull(downloadAuthHeader.get(), "Pre-signed download must NEVER send Authorization");
    assertArrayEquals(
        new byte[] {0x50, 0x4B, 0x05, 0x06},
        Base64.getDecoder().decode(dl.output().get("content_base64").toString()));
    // Folder without downloadUrl refused cleanly.
    assertThrows(
        IllegalArgumentException.class,
        () -> router.call(rec, "drive.download", Map.of("item_id", "folder1")));
    // SSRF pre-signed downloadUrl pointing to metadata IP is refused BEFORE connecting!
    downloadUrlToReturn.set("https://metadata.internal.test/latest/meta-data");
    assertThrows(
        IllegalArgumentException.class,
        () -> router.call(rec, "drive.download", Map.of("item_id", "it1")));

    // 3. drive.upload (text and base64) + path traversal refusal.
    var upText =
        router.call(rec, "drive.upload", Map.of("path", "Reports/q4.md", "content", "# Q4"));
    assertEquals(4L, upText.output().get("uploaded_bytes"));
    var upBin =
        router.call(
            rec,
            "drive.upload",
            Map.of(
                "path",
                "Reports/q4.bin",
                "content_base64",
                Base64.getEncoder().encodeToString(new byte[] {1, 2, 3})));
    assertEquals(3L, upBin.output().get("uploaded_bytes"));
    assertThrows(
        IllegalArgumentException.class,
        () -> router.call(rec, "drive.upload", Map.of("path", "../escape.txt", "content", "x")));

    // 4. excel.read_range + excel.write_range + OData delimiter refusal.
    var xlRead =
        router.call(
            rec,
            "excel.read_range",
            Map.of("item_id", "it1", "worksheet", "Sheet1", "address", "A1:B2"));
    assertEquals(2, ((List<?>) xlRead.output().get("values")).size());
    var xlWrite =
        router.call(
            rec,
            "excel.write_range",
            Map.of(
                "item_id",
                "it1",
                "worksheet",
                "Sheet1",
                "address",
                "A2:B2",
                "values",
                List.of(List.of("Q4", 99))));
    assertEquals(1, xlWrite.output().get("updated_rows"));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            router.call(
                rec,
                "excel.read_range",
                Map.of("item_id", "it1", "worksheet", "S1')/evil", "address", "A1:B2")));
    // Jagged non-rectangular values rejected before Graph call.
    assertThrows(
        IllegalArgumentException.class,
        () ->
            router.call(
                rec,
                "excel.write_range",
                Map.of(
                    "item_id",
                    "it1",
                    "worksheet",
                    "Sheet1",
                    "address",
                    "A1:B2",
                    "values",
                    List.of(List.of("A", "B"), List.of("C")))));

    // 5. mail.search (with query, quote-only fallback, and without query), mail.read, draft, send.
    assertEquals(
        1,
        ((List<?>)
                router
                    .call(rec, "mail.search", Map.of("query", "Renewal"))
                    .output()
                    .get("messages"))
            .size());
    assertEquals(
        1,
        ((List<?>)
                router.call(rec, "mail.search", Map.of("query", "\"\"")).output().get("messages"))
            .size());
    assertFalse(seenUrls.getLast().contains("$search="));
    assertEquals(
        1, ((List<?>) router.call(rec, "mail.search", Map.of()).output().get("messages")).size());
    var mailRead = router.call(rec, "mail.read", Map.of("message_id", "om1"));
    assertEquals("Approved for Q4", mailRead.output().get("body_text"));
    var draft =
        router.call(
            rec,
            "mail.draft",
            Map.of("to", "bob@example.com", "subject", "Draft", "body", "Review this"));
    assertEquals("od1", draft.output().get("id"));
    var sent =
        router.call(
            rec,
            "mail.send",
            Map.of("to", List.of("bob@example.com"), "subject", "Sent", "body", "Done"));
    assertEquals(true, sent.output().get("sent"));

    // 6. calendar.list (range + no range) + calendar.create.
    assertEquals(
        1,
        ((List<?>)
                router
                    .call(
                        rec,
                        "calendar.list",
                        Map.of(
                            "time_min", "2026-12-20T00:00:00Z", "time_max", "2026-12-25T00:00:00Z"))
                    .output()
                    .get("events"))
            .size());
    assertEquals(
        1,
        ((List<?>)
                router
                    .call(rec, "calendar.list", Map.of("time_min", "2026-12-20T00:00:00Z"))
                    .output()
                    .get("events"))
            .size());
    var evCreated =
        router.call(
            rec,
            "calendar.create",
            Map.of(
                "summary",
                "Kickoff",
                "start",
                "2026-12-23T10:00:00Z",
                "end",
                "2026-12-23T11:00:00Z",
                "location",
                "Room B",
                "attendees",
                List.of("bob@example.com")));
    assertEquals("mev2", evCreated.output().get("id"));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            router.call(
                rec,
                "calendar.create",
                Map.of(
                    "summary",
                    "Bad",
                    "start",
                    "2026-12-23T11:00:00Z",
                    "end",
                    "2026-12-23T10:00:00Z")));

    // 7. Upstream error containing access token is scrubbed cleanly.
    var err =
        assertThrows(
            IllegalStateException.class,
            () -> router.call(rec, "mail.read", Map.of("message_id", "trigger_500")));
    assertFalse(err.getMessage().contains("ms_access_tok_123"));
    assertTrue(err.getMessage().contains("[REDACTED]"));
  }

  @Test
  void executesResumableUploadFoldersPdfExportExcelWorksheetsAndSitesSearch() throws Exception {
    var channelId = channels.createChannel("fde_ada", "c-ms-office", "ms-office").value().id();
    var uploadChunkRanges = new ArrayList<String>();
    var uploadChunkAuthHeaders = new ArrayList<String>();
    var pdfRedirectUrl =
        new AtomicReference<>("https://contoso.sharepoint.com/pdf/converted.pdf?tempauth=ok");
    var uploadSessionUrl =
        new AtomicReference<>("https://contoso.sharepoint.com/upload/session/123");

    var oauthClient =
        new OAuthTokenClient(
            (m, u, h, b) ->
                new OAuthTokenClient.HttpTransport.Response(
                    200, "{\"access_token\":\"ms_tok\",\"expires_in\":3600}"),
            now::get);

    OAuthApiClient.BinaryHttpTransport apiTransport =
        (method, uri, headers, body, maxBytes) -> {
          var s = uri.toString();
          if (s.endsWith(":/createUploadSession") && "POST".equals(method)) {
            return bin(200, "{\"uploadUrl\":\"" + uploadSessionUrl.get() + "\"}");
          }
          if (s.contains("/children?") && "GET".equals(method)) {
            return bin(
                200,
                "{\"value\":[{\"id\":\"c1\",\"name\":\"Report.docx\",\"size\":1024,\"file\":{\"mimeType\":\"application/vnd.openxmlformats-officedocument.wordprocessingml.document\"}}]}");
          }
          if (s.endsWith("/children") && "POST".equals(method)) {
            return bin(
                201,
                "{\"id\":\"f_new\",\"name\":\"Q4\",\"folder\":{},\"webUrl\":\"https://contoso.sharepoint.com/Q4\"}");
          }
          if (s.endsWith("/content?format=pdf") && "GET".equals(method)) {
            return new OAuthApiClient.BinaryHttpTransport.BinaryResponse(
                302, Map.of("Location", pdfRedirectUrl.get()), new byte[0], false);
          }
          if (s.contains("/workbook/worksheets?")) {
            return bin(
                200,
                "{\"value\":[{\"id\":\"ws1\",\"name\":\"Summary\",\"position\":0,\"visibility\":\"Visible\"}]}");
          }
          if (s.startsWith("https://graph.microsoft.com/v1.0/sites?search=")) {
            return bin(
                200,
                "{\"value\":[{\"id\":\"contoso.sharepoint.com,1,2\",\"name\":\"finance\",\"displayName\":\"Finance\",\"webUrl\":\"https://contoso.sharepoint.com/sites/finance\"}]}");
          }
          return bin(404, "{\"error\":{\"message\":\"Unexpected " + method + " " + s + "\"}}");
        };

    var validator =
        TransportValidator.strict(
            host -> {
              if ("metadata.internal.test".equals(host)) {
                return new InetAddress[] {InetAddress.getByName("169.254.169.254")};
              }
              return new InetAddress[] {InetAddress.getByName("13.107.136.9")};
            });

    OAuthApiClient.UnauthenticatedBinaryExecutor unauthExec =
        (method, uri, pinned, headers, body, maxBytes) -> {
          if ("PUT".equals(method)) {
            uploadChunkAuthHeaders.add(headers.get("Authorization"));
            uploadChunkRanges.add(headers.get("Content-Range"));
            if (uploadChunkRanges.size() < 3) {
              return bin(202, "{\"expirationDateTime\":\"2026-12-21T00:00:00Z\"}");
            }
            return bin(
                201,
                "{\"id\":\"up_big\",\"name\":\"deck.pptx\",\"size\":25,\"webUrl\":\"https://contoso.sharepoint.com/deck.pptx\"}");
          }
          assertNull(
              headers.get("Authorization"),
              "PDF redirect download must NEVER carry Authorization header");
          return new OAuthApiClient.BinaryHttpTransport.BinaryResponse(
              200, Map.of(), "%PDF-1.7".getBytes(StandardCharsets.US_ASCII), false);
        };

    var api =
        new OAuthApiClient(store, oauthApps, oauthClient, validator, apiTransport, unauthExec);
    var router = new ConnectorRouter(store, List.of(new Microsoft365Provider(api)));
    store.saveOAuthConnectionPositioned(
        "ada",
        null,
        "ms-office",
        "Ada MS Office",
        ConnectorScope.PERSON,
        null,
        "fde_ada",
        ConnectorProviderKind.MICROSOFT_365,
        "ada@contoso.com",
        Map.of(
            "access_token",
            "ms_tok",
            "refresh_token",
            "ms_ref",
            "expires_at",
            Long.toString(now.get().plusSeconds(3600).getEpochSecond())),
        OAuthTokenClient.MICROSOFT_DEFAULT_SCOPES);
    var rec = router.resolveVisible("fde_ada", channelId, true, "ms-office");

    assertTrue(OAuthTokenClient.MICROSOFT_DEFAULT_SCOPES.contains("Sites.Read.All"));

    // 1. Multi-chunk 202 resumable upload with ZERO Authorization on uploadUrl.
    var payload = "0123456789abcdefghijklmno".getBytes(StandardCharsets.UTF_8);
    OAuthApiSupport.beginCallContext(
        java.util.concurrent.ConcurrentHashMap.newKeySet(),
        new ConnectorRouter.UploadSource(
            new java.io.ByteArrayInputStream(payload),
            payload.length,
            "application/vnd.openxmlformats-officedocument.presentationml.presentation"));
    Map<String, Object> up;
    try {
      up = Ms365DriveExcelOps.driveUpload(api, rec, Map.of("path", "Decks/deck.pptx"), 10, 10);
    } finally {
      OAuthApiSupport.endCallContext();
    }
    assertEquals("up_big", up.get("id"));
    assertEquals(25L, up.get("uploaded_bytes"));
    assertEquals(List.of("bytes 0-9/25", "bytes 10-19/25", "bytes 20-24/25"), uploadChunkRanges);
    assertTrue(uploadChunkAuthHeaders.stream().allMatch(java.util.Objects::isNull));

    // SSRF uploadUrl rejected before connecting!
    uploadSessionUrl.set("https://metadata.internal.test/upload");
    OAuthApiSupport.beginCallContext(
        java.util.concurrent.ConcurrentHashMap.newKeySet(),
        new ConnectorRouter.UploadSource(
            new java.io.ByteArrayInputStream(payload), payload.length, "application/octet-stream"));
    try {
      assertThrows(
          IllegalArgumentException.class,
          () -> Ms365DriveExcelOps.driveUpload(api, rec, Map.of("path", "Decks/bad.bin"), 10, 10));
    } finally {
      OAuthApiSupport.endCallContext();
    }

    // 2. drive.list_folder (root, item_id, path, and mutual-exclusion check) + create_folder.
    assertEquals(
        1,
        ((List<?>) router.call(rec, "drive.list_folder", Map.of()).output().get("items")).size());
    assertEquals(
        1,
        ((List<?>)
                router
                    .call(rec, "drive.list_folder", Map.of("item_id", "fld_1"))
                    .output()
                    .get("items"))
            .size());
    assertEquals(
        1,
        ((List<?>)
                router
                    .call(rec, "drive.list_folder", Map.of("path", "Reports/2026"))
                    .output()
                    .get("items"))
            .size());
    assertThrows(
        IllegalArgumentException.class,
        () -> router.call(rec, "drive.list_folder", Map.of("item_id", "f1", "path", "Reports")));
    var createdFld = router.call(rec, "drive.create_folder", Map.of("name", "Q4"));
    assertEquals("f_new", createdFld.output().get("id"));
    assertEquals(true, createdFld.output().get("is_folder"));

    // 3. drive.export_pdf follows 302 with zero Authorization + blocks SSRF redirect!
    var pdf = router.call(rec, "drive.export_pdf", Map.of("item_id", "doc1"));
    assertEquals("application/pdf", pdf.output().get("mime_type"));
    assertArrayEquals(
        "%PDF-1.7".getBytes(StandardCharsets.US_ASCII),
        Base64.getDecoder().decode(pdf.output().get("content_base64").toString()));
    pdfRedirectUrl.set("https://metadata.internal.test/secret.pdf");
    assertThrows(
        IllegalArgumentException.class,
        () -> router.call(rec, "drive.export_pdf", Map.of("item_id", "doc1")));

    // 4. excel.list_worksheets + sites.search.
    var sheets = router.call(rec, "excel.list_worksheets", Map.of("item_id", "wb1"));
    assertEquals(1, ((List<?>) sheets.output().get("worksheets")).size());
    var sites = router.call(rec, "sites.search", Map.of("query", "Finance"));
    assertEquals(1, ((List<?>) sites.output().get("sites")).size());
  }

  private static OAuthApiClient.BinaryHttpTransport.BinaryResponse bin(int status, String body) {
    return new OAuthApiClient.BinaryHttpTransport.BinaryResponse(
        status,
        Map.of("content-type", "application/json"),
        body.getBytes(StandardCharsets.UTF_8),
        false);
  }
}
