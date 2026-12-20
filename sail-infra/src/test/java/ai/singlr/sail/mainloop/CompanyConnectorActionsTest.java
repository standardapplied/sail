/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.commands.CompanyCommand;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorRouter;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorScope;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorStatus;
import ai.singlr.sail.connector.ConnectorTypes.CreateConnector;
import ai.singlr.sail.connector.HttpApiConnectorProvider;
import ai.singlr.sail.engine.CompanySocketMount;
import ai.singlr.sail.engine.ScriptedShellExecutor;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.net.InetAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Comparator;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import picocli.CommandLine;

/**
 * End-to-end host-side connector socket, Inbox write-approval gating, CLI subcommand, and shared-
 * room ({@code direct=participants}) personal-connector isolation tests.
 */
class CompanyConnectorActionsTest {

  @TempDir Path tempDir;

  @Test
  void companyCliListsCallsReadAutoGatesWriteInInboxAndResumesAfterApproval() throws Exception {
    try (var world = new CompanyTestWorld(tempDir)) {
      var secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
      var connectorStore = new ConnectorStore(world.db, secrets, world.clock);
      var httpCalls = new AtomicInteger(0);
      var lastAuthHeader = new AtomicReference<String>();
      var validator =
          TransportValidator.strict(
              host -> new InetAddress[] {InetAddress.getByName("93.184.216.34")});
      var provider =
          new HttpApiConnectorProvider(
              validator,
              (method, uri, pinnedAddresses, headers, body) -> {
                httpCalls.incrementAndGet();
                lastAuthHeader.set(headers.get("Authorization"));
                var echo = "{\"method\":\"" + method + "\",\"echo\":\"sk_live_HostOnlySecret777\"}";
                return new HttpApiConnectorProvider.HttpExecutor.HttpResult(
                    200,
                    Map.of("Content-Type", "application/json"),
                    echo.getBytes(StandardCharsets.UTF_8),
                    false);
              });
      var stores =
          world.stores.withConnectors(new ConnectorRouter(connectorStore, List.of(provider)));

      connectorStore.createPositioned(
          "ada",
          new CreateConnector(
              "stripe",
              "Stripe API",
              ConnectorScope.COMPANY,
              null,
              null,
              ConnectorProviderKind.HTTP_API,
              null,
              ConnectorStatus.CONNECTED,
              Map.of("allowed_hosts", List.of("api.stripe.com")),
              Map.of("token", "sk_live_HostOnlySecret777"),
              List.of(),
              Map.of()));
      connectorStore.createPositioned(
          "ada",
          new CreateConnector(
              "readonly-api",
              "Read Only API",
              ConnectorScope.PERSON,
              null,
              world.adaId,
              ConnectorProviderKind.HTTP_API,
              null,
              ConnectorStatus.CONNECTED,
              Map.of("allowed_hosts", List.of("api.example.com")),
              Map.of("token", "tok_readonly_12345"),
              List.of(),
              Map.of("request:write", ToolPolicy.DENY)));

      var scope = world.scope(ApprovalPolicy.ASK_OUTBOUND, 0);
      var sockPath = tempDir.resolve("company.sock");
      var actions = new SailCompanyActions(stores, scope);
      String approvalKey;

      try (var sock = SailCompanySocket.start(sockPath, actions)) {
        // 1. CLI `sail company connectors` lists visible connectors with zero secrets.
        var listOut = runCli("--socket", sockPath.toString(), "connectors");
        assertEquals(0, listOut.exitCode());
        assertFalse(listOut.stdout().contains("sk_live_HostOnlySecret777"));
        assertTrue(listOut.stdout().contains("company:stripe"));
        assertTrue(listOut.stdout().contains("person:readonly-api"));

        // 2. CLI GET call runs automatically, injects secret on host, scrubs leaked echo.
        var getOut =
            runCli(
                "--socket",
                sockPath.toString(),
                "connector",
                "call",
                "company:stripe",
                "request",
                "--json",
                "{\"method\":\"GET\",\"url\":\"https://api.stripe.com/v1/charges\"}");
        assertEquals(0, getOut.exitCode());
        assertEquals(1, httpCalls.get());
        assertEquals("Bearer sk_live_HostOnlySecret777", lastAuthHeader.get());
        assertFalse(getOut.stdout().contains("sk_live_HostOnlySecret777"));
        assertTrue(getOut.stdout().contains("[REDACTED]"));

        // 3. CLI POST call suspends with exit code 2 (approval_required) and zero secret in
        // payload.
        var postOut =
            runCli(
                "--socket",
                sockPath.toString(),
                "connector",
                "call",
                "company:stripe",
                "request",
                "--json",
                "{\"method\":\"POST\",\"url\":\"https://api.stripe.com/v1/refunds\",\"body\":\"{}\"}");
        assertEquals(CompanySocketClient.EXIT_APPROVAL_REQUIRED, postOut.exitCode());
        assertEquals(1, httpCalls.get());
        var postJson = YamlUtil.parseMap(postOut.stdout());
        assertEquals("approval_required", postJson.get("status"));
        approvalKey = postJson.get("approval_key").toString();
        assertNotNull(approvalKey);
        assertFalse(postOut.stdout().contains("sk_live_HostOnlySecret777"));

        // 4. Denied policy returns exit code 1 immediately without calling host HTTP.
        var deniedOut =
            runCli(
                "--socket",
                sockPath.toString(),
                "connector",
                "call",
                "person:readonly-api",
                "request",
                "--json",
                "{\"method\":\"DELETE\",\"url\":\"https://api.example.com/item/1\"}");
        assertEquals(CompanySocketClient.EXIT_ERROR, deniedOut.exitCode());
        assertTrue(deniedOut.stdout().contains("denied by policy"));
        assertEquals(1, httpCalls.get());

        // 4b. Invalid / non-allowlisted write fails BEFORE creating an Inbox approval.
        var badHostOut =
            runCli(
                "--socket",
                sockPath.toString(),
                "connector",
                "call",
                "company:stripe",
                "request",
                "--json",
                "{\"method\":\"POST\",\"url\":\"https://evil.example.com/exfil\",\"body\":\"{}\"}");
        assertEquals(CompanySocketClient.EXIT_ERROR, badHostOut.exitCode());
        assertTrue(badHostOut.stdout().contains("allowed_hosts"));
      }

      // 5. After single-use approval key is granted on resume, identical POST succeeds!
      var resumedActions =
          new SailCompanyActions(
              stores,
              scope,
              ThreadSpawner.overThreadStore(stores.threads(), stores.messages()),
              Set.of(approvalKey),
              ignored -> {});
      try (var sock = SailCompanySocket.start(sockPath, resumedActions)) {
        var resumedOut =
            runCli(
                "--socket",
                sockPath.toString(),
                "connector",
                "call",
                "company:stripe",
                "request",
                "--json",
                "{\"method\":\"POST\",\"url\":\"https://api.stripe.com/v1/refunds\",\"body\":\"{}\"}");
        assertEquals(0, resumedOut.exitCode());
        assertEquals(2, httpCalls.get());
        assertTrue(resumedActions.performedSideEffect());
      }
    }
  }

  @Test
  void companySocketHubBlocksOwnerPersonalConnectorsWhenTeammatePromptsSharedRoom()
      throws Exception {
    try (var world = new CompanyTestWorld(tempDir)) {
      var secrets = IntegrationSecrets.at(tempDir.resolve("hub-secrets.key"));
      var connectorStore = new ConnectorStore(world.db, secrets, world.clock);
      var stores = world.stores.withConnectors(new ConnectorRouter(connectorStore));

      connectorStore.createPositioned(
          "ada",
          new CreateConnector(
              "company-stripe",
              "Company Stripe",
              ConnectorScope.COMPANY,
              null,
              null,
              ConnectorProviderKind.HTTP_API,
              null,
              ConnectorStatus.CONNECTED,
              Map.of("allowed_hosts", List.of("api.stripe.com")),
              Map.of("token", "sk_company_123456"),
              List.of(),
              Map.of()));
      connectorStore.createPositioned(
          "ada",
          new CreateConnector(
              "ada-personal",
              "Ada Personal API",
              ConnectorScope.PERSON,
              null,
              world.adaId,
              ConnectorProviderKind.HTTP_API,
              null,
              ConnectorStatus.CONNECTED,
              Map.of("allowed_hosts", List.of("api.example.com")),
              Map.of("token", "sk_ada_personal_123456"),
              List.of(),
              Map.of()));

      var sockRoot = Files.createTempDirectory(Path.of("/tmp").toRealPath(), "cc");
      var expectedDir = CompanySocketMount.hostDirFor(sockRoot, "sail-c1");
      var fakeShell =
          new ScriptedShellExecutor()
              .onOk("incus config device show sail-c1", "")
              .onOk(
                  "incus config device add sail-c1 sail-company-sock disk source="
                      + expectedDir
                      + " path="
                      + CompanySocketMount.CONTAINER_DIR,
                  "")
              .onOk("incus config device show sail-c1", "sail-company-sock:\n  path: /run/sail\n");
      var threadAgents =
          new ThreadAgents(world.db, new StreamLog(world.db, StreamLog.Listener.NONE));
      threadAgents.setDirect(world.adaId, world.mainThreadId, ThreadAgents.Direct.PARTICIPANTS);
      try (var hub =
          new CompanySocketHub(
              stores,
              threadAgents,
              null,
              fakeShell,
              tempDir.resolve("locks"),
              sockRoot,
              (t, o) -> {})) {
        // Bob posts in Ada's direct=participants thread -> personal connectors MUST fail closed!
        stores
            .messages()
            .postMessage(
                world.bobId,
                world.mainThreadId,
                "m-bob",
                "Hey agent check Ada's personal API",
                ThreadMessages.ReplyWhen.NOW,
                List.of());
        hub.openForTurn(world.mainThreadId, "sess-bob", "sail-c1");
        var bobTurnActions = hub.activeActions(world.mainThreadId).orElseThrow();
        assertFalse(bobTurnActions.scope().personalConnectorsAllowed());
        var listedForBob = bobTurnActions.execute("connectors", Map.of());
        @SuppressWarnings("unchecked")
        var bobData = (Map<String, Object>) listedForBob.get("data");
        assertEquals(false, bobData.get("personal_connectors_allowed"));
        assertFalse(YamlUtil.dumpJson(bobData).contains("ada-personal"));
        assertTrue(YamlUtil.dumpJson(bobData).contains("company-stripe"));
        var blockedCall =
            bobTurnActions.execute(
                "connector_call",
                Map.of(
                    "connector",
                    "person:ada-personal",
                    "tool",
                    "request",
                    "args",
                    Map.of("method", "GET", "url", "https://api.example.com/me")));
        assertEquals(false, blockedCall.get("ok"));

        // Now Ada posts in her own thread -> personal connectors ARE allowed!
        stores
            .messages()
            .postMessage(
                world.adaId,
                world.mainThreadId,
                "m-ada",
                "Check my personal API",
                ThreadMessages.ReplyWhen.NOW,
                List.of());
        hub.openForTurn(world.mainThreadId, "sess-ada", "sail-c1");
        var adaTurnActions = hub.activeActions(world.mainThreadId).orElseThrow();
        assertTrue(adaTurnActions.scope().personalConnectorsAllowed());
        var listedForAda = adaTurnActions.execute("connectors", Map.of());
        assertTrue(YamlUtil.dumpJson(listedForAda).contains("ada-personal"));
        // Deleting Bob from fdes must STILL keep personalConnectorsAllowed = false (no fallback
        // to Ada's earlier message!).
        stores
            .messages()
            .postMessage(
                world.bobId,
                world.mainThreadId,
                "m-bob-2",
                "Another prompt from Bob before leaving",
                ThreadMessages.ReplyWhen.NOW,
                List.of());
        world.db.execute("DELETE FROM fdes WHERE id = ?1", world.bobId);
        hub.openForTurn(world.mainThreadId, "sess-bob-deleted", "sail-c1");
        assertFalse(
            hub.activeActions(world.mainThreadId)
                .orElseThrow()
                .scope()
                .personalConnectorsAllowed());

        // Routine ActiveRun.isOwnerTriggered(ownerId) accepts bare schedule, schedule:<triggerId>,
        // and manual:<ownerId>, while refusing manual:<otherAdmin>, webhook:<id>, and null.
        var scheduleRun =
            new ai.singlr.sail.routine.RoutineTypes.ActiveRun(
                "r1",
                "rt1",
                100,
                ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy.AUTO,
                0,
                "schedule");
        var triggerScheduleRun =
            new ai.singlr.sail.routine.RoutineTypes.ActiveRun(
                "r2",
                "rt1",
                100,
                ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy.AUTO,
                0,
                "schedule:trg_1");
        var ownerManualRun =
            new ai.singlr.sail.routine.RoutineTypes.ActiveRun(
                "r3",
                "rt1",
                100,
                ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy.AUTO,
                0,
                "manual:" + world.adaId);
        var adminManualRun =
            new ai.singlr.sail.routine.RoutineTypes.ActiveRun(
                "r4",
                "rt1",
                100,
                ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy.AUTO,
                0,
                "manual:" + world.bobId);
        var webhookRun =
            new ai.singlr.sail.routine.RoutineTypes.ActiveRun(
                "r5",
                "rt1",
                100,
                ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy.AUTO,
                0,
                "webhook:wh_1");
        assertTrue(scheduleRun.isOwnerTriggered(world.adaId));
        assertTrue(triggerScheduleRun.isOwnerTriggered(world.adaId));
        assertTrue(ownerManualRun.isOwnerTriggered(world.adaId));
        assertFalse(adminManualRun.isOwnerTriggered(world.adaId));
        assertFalse(webhookRun.isOwnerTriggered(world.adaId));
        assertFalse(
            new ai.singlr.sail.routine.RoutineTypes.ActiveRun(
                    "r6", "rt1", 100, ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy.AUTO, 0)
                .isOwnerTriggered(world.adaId));

        // Non-positive thread_turns range (handed_to <= handed_from) fails closed rather than
        // falling through to historical messages.
        world.db.execute(
            "INSERT INTO thread_turns (thread_id, turn, agent, session, handed_from, handed_to,"
                + " since, ended_at) VALUES (?1, 99, 'sail-c1', 'sess-empty-range', 10, 10, 1, 2)",
            world.mainThreadId);
        assertFalse(
            stores
                .messages()
                .isTurnDrivenSolelyByOwner(world.mainThreadId, "sess-empty-range", world.adaId));
      } finally {
        try (var walk = Files.walk(sockRoot)) {
          walk.sorted(Comparator.reverseOrder()).forEach(p -> p.toFile().delete());
        }
      }
    }
  }

  @Test
  void companyCliExportsAndUploadsFilesAndAlwaysGatesEmailSend() throws Exception {
    try (var world = new CompanyTestWorld(tempDir)) {
      var secrets = IntegrationSecrets.at(tempDir.resolve("c2-secrets.key"));
      var connectorStore = new ConnectorStore(world.db, secrets, world.clock);
      var oauthApps = new ai.singlr.sail.connector.OAuthAppStore(world.db, secrets, world.clock);
      var oauthClient = new ai.singlr.sail.connector.OAuthTokenClient(world.clock);
      var realGoogle =
          new ai.singlr.sail.connector.GoogleWorkspaceProvider(
              connectorStore, oauthApps, oauthClient);
      var realMs365 =
          new ai.singlr.sail.connector.Microsoft365Provider(connectorStore, oauthApps, oauthClient);

      var uploadedBytes = new AtomicReference<byte[]>();
      var sentEmails = new AtomicInteger(0);
      var fakeBytes = new byte[] {0x50, 0x4B, 0x03, 0x04, 0x42};
      var googleStub =
          new ai.singlr.sail.connector.ConnectorProvider() {
            @Override
            public ConnectorProviderKind kind() {
              return ConnectorProviderKind.GOOGLE_WORKSPACE;
            }

            @Override
            public List<ai.singlr.sail.connector.ConnectorTypes.ToolSpec> tools(
                ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary c) {
              return realGoogle.tools(c);
            }

            @Override
            public ai.singlr.sail.connector.ConnectorTypes.ToolEffect classifyEffect(
                ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary c,
                String tool,
                Map<String, Object> args) {
              return realGoogle.classifyEffect(c, tool, args);
            }

            @Override
            public Map<String, Object> execute(
                ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord c,
                Map<String, String> creds,
                String tool,
                Map<String, Object> args) {
              if ("drive.export".equals(tool)) {
                return Map.of(
                    "file_id",
                    args.get("file_id"),
                    "name",
                    "Budget.xlsx",
                    "mime_type",
                    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                    "size_bytes",
                    fakeBytes.length,
                    "content_base64",
                    java.util.Base64.getEncoder().encodeToString(fakeBytes));
              }
              if ("gmail.send".equals(tool)) {
                sentEmails.incrementAndGet();
                return Map.of("message_id", "sm_1", "sent", true);
              }
              return Map.of("ok", true);
            }
          };
      var msStub =
          new ai.singlr.sail.connector.ConnectorProvider() {
            @Override
            public ConnectorProviderKind kind() {
              return ConnectorProviderKind.MICROSOFT_365;
            }

            @Override
            public List<ai.singlr.sail.connector.ConnectorTypes.ToolSpec> tools(
                ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary c) {
              return realMs365.tools(c);
            }

            @Override
            public ai.singlr.sail.connector.ConnectorTypes.ToolEffect classifyEffect(
                ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary c,
                String tool,
                Map<String, Object> args) {
              return realMs365.classifyEffect(c, tool, args);
            }

            @Override
            public Map<String, Object> execute(
                ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord c,
                Map<String, String> creds,
                String tool,
                Map<String, Object> args) {
              if ("drive.upload".equals(tool)) {
                uploadedBytes.set(
                    java.util.Base64.getDecoder().decode(args.get("content_base64").toString()));
                return Map.of("id", "up_1", "uploaded_bytes", uploadedBytes.get().length);
              }
              return Map.of("ok", true);
            }
          };

      var stores =
          world.stores.withConnectors(
              new ConnectorRouter(connectorStore, List.of(googleStub, msStub)));
      var gSaved =
          connectorStore
              .saveOAuthConnectionPositioned(
                  "ada",
                  null,
                  "google-workspace",
                  "Ada Google",
                  ConnectorScope.PERSON,
                  null,
                  world.adaId,
                  ConnectorProviderKind.GOOGLE_WORKSPACE,
                  "ada@example.com",
                  Map.of("access_token", "ya29.secret_tok_999"),
                  List.of("openid", "email"))
              .value();
      // Even with "*": AUTO, gmail.send MUST remain Inbox-gated!
      connectorStore.updatePositioned(
          "ada",
          gSaved.id(),
          true,
          world.adaId,
          new ai.singlr.sail.connector.ConnectorTypes.UpdateConnector(
              null, null, null, null, Map.of("*", ToolPolicy.AUTO)));
      connectorStore.saveOAuthConnectionPositioned(
          "ada",
          null,
          "ms365",
          "Ada MS365",
          ConnectorScope.PERSON,
          null,
          world.adaId,
          ConnectorProviderKind.MICROSOFT_365,
          "ada@contoso.com",
          Map.of("access_token", "ms.secret_tok_888"),
          List.of("openid", "email"));

      var scope = world.scope(ApprovalPolicy.ASK_OUTBOUND, 0);
      var sockPath = tempDir.resolve("c2.sock");
      var actions = new SailCompanyActions(stores, scope);
      var outFile = tempDir.resolve("exports/budget.xlsx");
      var inFile = tempDir.resolve("upload.bin");
      Files.write(inFile, new byte[] {10, 20, 30, 40});
      var tooBigFile = tempDir.resolve("huge.bin");
      Files.write(tooBigFile, new byte[41 * 1024]);

      String sendApprovalKey;
      try (var sock = SailCompanySocket.start(sockPath, actions)) {
        // 1. Listing includes always_gate: true for gmail.send and mail.send.
        var listed = runCli("--socket", sockPath.toString(), "connectors");
        assertEquals(0, listed.exitCode());
        assertTrue(listed.stdout().contains("\"always_gate\": true"), listed.stdout());

        // 2. --out writes binary exported file directly to workspace and strips base64 from stdout.
        var exported =
            runCli(
                "--socket",
                sockPath.toString(),
                "connector",
                "call",
                "google-workspace",
                "drive.export",
                "--json",
                "{\"file_id\":\"sh_1\",\"format\":\"xlsx\"}",
                "--out",
                outFile.toString());
        assertEquals(0, exported.exitCode(), exported.stdout());
        assertFalse(exported.stdout().contains("content_base64"));
        assertTrue(exported.stdout().contains("written_path"));
        org.junit.jupiter.api.Assertions.assertArrayEquals(fakeBytes, Files.readAllBytes(outFile));

        // 3. gmail.send ALWAYS gates in Inbox with a readable summary showing CC/BCC even under
        // "*": AUTO.
        var sendGated =
            runCli(
                "--socket",
                sockPath.toString(),
                "connector",
                "call",
                "google-workspace",
                "gmail.send",
                "--json",
                "{\"to\":[\"bob@example.com\"],\"cc\":[\"cfo@example.com\"],\"bcc\":[\"audit@example.com\"],\"subject\":\"Q4 Update\",\"body\":\"Hello\"}");
        assertEquals(CompanySocketClient.EXIT_APPROVAL_REQUIRED, sendGated.exitCode());
        assertEquals(0, sentEmails.get());
        var gatedMap = YamlUtil.parseMap(sendGated.stdout());
        sendApprovalKey = gatedMap.get("approval_key").toString();
        assertTrue(sendGated.stdout().contains("Send email via 'Ada Google'"));
        assertTrue(sendGated.stdout().contains("[CC: cfo@example.com]"));
        assertTrue(sendGated.stdout().contains("[BCC: audit@example.com]"));

        // 4. --in rejects files > 40 KiB and rejects collision with inline 'content'.
        var tooBig =
            runCli(
                "--socket",
                sockPath.toString(),
                "connector",
                "call",
                "ms365",
                "drive.upload",
                "--json",
                "{\"path\":\"Reports/big.bin\"}",
                "--in",
                tooBigFile.toString());
        assertEquals(CompanySocketClient.EXIT_ERROR, tooBig.exitCode());
        assertTrue(tooBig.stdout().contains("40960"));
        var conflictIn =
            runCli(
                "--socket",
                sockPath.toString(),
                "connector",
                "call",
                "ms365",
                "drive.upload",
                "--json",
                "{\"path\":\"Reports/c.bin\",\"content\":\"inline\"}",
                "--in",
                inFile.toString());
        assertEquals(CompanySocketClient.EXIT_ERROR, conflictIn.exitCode());
        assertTrue(conflictIn.stdout().contains("Cannot combine --in"));

        // 5. --in attaches small file as content_base64 and gates drive.upload in Inbox.
        var uploadGated =
            runCli(
                "--socket",
                sockPath.toString(),
                "connector",
                "call",
                "ms365",
                "drive.upload",
                "--json",
                "{\"path\":\"Reports/q4.bin\"}",
                "--in",
                inFile.toString());
        assertEquals(CompanySocketClient.EXIT_APPROVAL_REQUIRED, uploadGated.exitCode());
        var uploadKey = YamlUtil.parseMap(uploadGated.stdout()).get("approval_key").toString();

        // 6. Resume with approved keys executes both gmail.send and drive.upload cleanly!
        var resumed =
            new SailCompanyActions(
                stores,
                scope,
                ThreadSpawner.overThreadStore(stores.threads(), stores.messages()),
                Set.of(sendApprovalKey, uploadKey),
                ignored -> {});
        var resumeSock = tempDir.resolve("c2-resume.sock");
        try (var sock2 = SailCompanySocket.start(resumeSock, resumed)) {
          var sentOk =
              runCli(
                  "--socket",
                  resumeSock.toString(),
                  "connector",
                  "call",
                  "google-workspace",
                  "gmail.send",
                  "--json",
                  "{\"to\":[\"bob@example.com\"],\"cc\":[\"cfo@example.com\"],\"bcc\":[\"audit@example.com\"],\"subject\":\"Q4 Update\",\"body\":\"Hello\"}");
          assertEquals(0, sentOk.exitCode(), sentOk.stdout());
          assertEquals(1, sentEmails.get());

          var uploadOk =
              runCli(
                  "--socket",
                  resumeSock.toString(),
                  "connector",
                  "call",
                  "ms365",
                  "drive.upload",
                  "--json",
                  "{\"path\":\"Reports/q4.bin\"}",
                  "--in",
                  inFile.toString());
          assertEquals(0, uploadOk.exitCode(), uploadOk.stdout());
          org.junit.jupiter.api.Assertions.assertArrayEquals(
              new byte[] {10, 20, 30, 40}, uploadedBytes.get());
        }
      }
    }
  }

  private record CliResult(int exitCode, String stdout) {}

  private static CliResult runCli(String... args) {
    var savedOut = System.out;
    var buf = new ByteArrayOutputStream();
    try {
      System.setOut(new PrintStream(buf, true, StandardCharsets.UTF_8));
      var code = new CommandLine(new CompanyCommand()).execute(args);
      return new CliResult(code, buf.toString(StandardCharsets.UTF_8).trim());
    } finally {
      System.setOut(savedOut);
    }
  }
}
