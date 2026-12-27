/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.capability.CapabilityTypes.CreateIntegration;
import ai.singlr.sail.capability.CapabilityTypes.IntegrationKind;
import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.capability.IntegrationStore;
import ai.singlr.sail.capability.SkillRegistryStore;
import ai.singlr.sail.capability.TransportValidator;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.CapabilityMaterializer;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.CreateSpec;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.store.InboxItem;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class TurnPolicyApiTest {

  @TempDir Path tempDir;

  @Test
  void channelTurnPolicyEvaluatesMcpToolsRoutineApprovalPoliciesAndBudgetCaps() {
    try (var bench = new ThreadBench(tempDir)) {
      var db = bench.chat.db;
      var clock = bench.chat.clock;
      var routines = new RoutineStore(db, clock);
      var secrets = IntegrationSecrets.at(tempDir.resolve("secrets.key"));
      var integrations = new IntegrationStore(db, secrets, TransportValidator.strict(), clock);
      var channelId = bench.acmeChannel.id();
      var samId = bench.samId;

      integrations.create(
          samId,
          new CreateIntegration(
              "github",
              "GitHub",
              IntegrationKind.MCP_STDIO,
              true,
              Map.of("command", "npx"),
              Map.of(),
              Map.of(
                  "list_issues", ToolPolicy.AUTO,
                  "delete_*", ToolPolicy.DENY,
                  "default", ToolPolicy.ASK_INBOX),
              true));

      var policy =
          new ChannelTurnPolicy(db, routines, integrations, bench.stores.messages(), clock);

      var humanThread =
          bench
              .stores
              .threads()
              .createThread(
                  samId,
                  channelId,
                  "cl-human",
                  "Human thread",
                  "check github",
                  ThreadStore.Visibility.CHANNEL,
                  List.of(),
                  "claude-code")
              .value()
              .id();

      assertEquals(
          TurnPolicy.Decision.ALLOW,
          policy.decide(humanThread, mcpPermission("req-1", "mcp__github__list_issues")));
      assertEquals(
          TurnPolicy.Decision.DENY,
          policy.decide(humanThread, mcpPermission("req-2", "mcp__github__delete_repo")));
      assertEquals(
          TurnPolicy.Decision.ASK_INBOX,
          policy.decide(humanThread, mcpPermission("req-3", "mcp__github__create_issue")));
      assertEquals(
          TurnPolicy.Decision.ASK_INBOX,
          policy.decide(humanThread, mcpPermissionWords("req-4", "mcp__unknown__tool")));
      assertEquals(
          TurnPolicy.Decision.ASK_INBOX, policy.decide(humanThread, readPermission("req-5")));
      assertEquals(
          TurnPolicy.Decision.ASK_INBOX,
          policy.decide(humanThread, new ChatItem.Plan("req-6", "c6", "plan", false)));
      assertEquals(
          TurnPolicy.Decision.ASK_INBOX,
          policy.decide(humanThread, new ChatItem.Question("req-7", "c7", List.of())));

      assertRoutinePolicy(bench, routines, policy, ApprovalPolicy.ASK_OUTBOUND, "r-out", 10L);
      assertRoutinePolicy(bench, routines, policy, ApprovalPolicy.AUTO, "r-auto", 100L);
      assertRoutinePolicy(bench, routines, policy, ApprovalPolicy.ASK_ALL, "r-all", 100L);
      assertRoutinePolicy(bench, routines, policy, ApprovalPolicy.ASK_BLUEPRINT, "r-bp", 100L);

      TurnPolicy.DEFAULT.onAskOpened(humanThread);
      TurnPolicy.DEFAULT.onAskAnswered(humanThread);
      TurnPolicy.DEFAULT.onAskWithdrawn(humanThread);
      TurnPolicy.DEFAULT.onTurnClosed(humanThread, null);
      TurnPolicy.DEFAULT.onTurnFailed(humanThread, "err");
      assertFalse(TurnPolicy.DEFAULT.isChannelPaused(channelId));
      assertFalse(TurnPolicy.DEFAULT.prepareTurn(channelId, "acme-try", "claude-code", false));
      assertEquals(
          TurnPolicy.Decision.ASK_INBOX,
          TurnPolicy.DEFAULT.decide(humanThread, readPermission("r-def")));
      assertFalse(policy.prepareTurn(channelId, "acme-try", "claude-code", false));
      assertFalse(policy.isChannelPaused(channelId));
    }
  }

  private void assertRoutinePolicy(
      ThreadBench bench,
      RoutineStore routines,
      ChannelTurnPolicy policy,
      ApprovalPolicy approval,
      String slug,
      long budgetCents) {
    var samId = bench.samId;
    var channelId = bench.acmeChannel.id();
    var created =
        routines
            .create(
                samId,
                new CreateSpec(
                    slug,
                    slug,
                    null,
                    true,
                    TriggerKind.MANUAL,
                    null,
                    "UTC",
                    channelId,
                    samId,
                    "claude-code",
                    "go",
                    ThreadMode.NEW_THREAD,
                    budgetCents,
                    approval),
                true)
            .value()
            .routine();
    var claimed =
        routines
            .claimTriggered(created.id(), "manual", false, bench.chat.clock.instant())
            .orElseThrow();
    var tid =
        bench
            .stores
            .threads()
            .createThread(
                samId,
                channelId,
                "cl-" + slug,
                slug,
                "go",
                ThreadStore.Visibility.CHANNEL,
                List.of(),
                "claude-code")
            .value()
            .id();
    routines.attachThread(claimed.run().id(), created.id(), tid, false);

    switch (approval) {
      case ASK_OUTBOUND -> {
        assertEquals(TurnPolicy.Decision.ALLOW, policy.decide(tid, readPermission("p1")));
        assertEquals(TurnPolicy.Decision.ASK_INBOX, policy.decide(tid, webPermission("p2")));
        assertEquals(
            TurnPolicy.Decision.ASK_INBOX,
            policy.decide(tid, commandPermission("p-cmd")),
            "ASK_OUTBOUND routes shell commands to inbox approval");
        assertEquals(
            TurnPolicy.Decision.ASK_INBOX,
            policy.decide(tid, mcpPermission("p-mcp", "mcp__github__list_issues")));
        assertEquals(
            TurnPolicy.Decision.ASK_INBOX,
            policy.decide(tid, new ChatItem.Plan("p3", "c3", "bp", false)));
        policy.onAskOpened(tid);
        policy.onAskWithdrawn(tid);
        policy.onAskOpened(tid);
        policy.onAskAnswered(tid);
        policy.onTurnClosed(tid, new TurnStore.Usage(10L, 10L, 0.50, 100L));
        assertEquals(
            RunStatus.BUDGET_EXCEEDED,
            routines.listRunsForPerson(samId, created.id(), 1).getFirst().status());
      }
      case AUTO -> {
        assertEquals(TurnPolicy.Decision.ALLOW, policy.decide(tid, readPermission("p1")));
        assertEquals(
            TurnPolicy.Decision.ALLOW,
            policy.decide(tid, mcpPermission("p-mcp", "mcp__github__list_issues")));
        assertEquals(
            TurnPolicy.Decision.ALLOW,
            policy.decide(tid, new ChatItem.Plan("p3", "c3", "bp", false)));
        policy.onTurnClosed(tid, new TurnStore.Usage(10L, 10L, 0.05, 100L));
        assertEquals(
            RunStatus.COMPLETED,
            routines.listRunsForPerson(samId, created.id(), 1).getFirst().status());
      }
      case ASK_ALL -> {
        assertEquals(TurnPolicy.Decision.ASK_INBOX, policy.decide(tid, readPermission("p1")));
        assertEquals(
            TurnPolicy.Decision.ASK_INBOX,
            policy.decide(tid, mcpPermission("p-mcp", "mcp__github__list_issues")));
        policy.onTurnClosed(tid, null);
      }
      case ASK_BLUEPRINT -> {
        assertEquals(TurnPolicy.Decision.ALLOW, policy.decide(tid, readPermission("p1")));
        assertEquals(
            TurnPolicy.Decision.ASK_INBOX,
            policy.decide(tid, new ChatItem.Plan("p3", "c3", "bp", false)));
        policy.onTurnClosed(tid, null);
      }
    }
  }

  @Test
  void threadTurnTapAutoApprovesDeniesAndRoutesAskInboxToApprovalItem() {
    try (var bench = new ThreadBench(tempDir)) {
      var db = bench.chat.db;
      var clock = bench.chat.clock;
      var routines = new RoutineStore(db, clock);
      var secrets = IntegrationSecrets.at(tempDir.resolve("tap-secrets.key"));
      var integrations = new IntegrationStore(db, secrets, TransportValidator.strict(), clock);
      integrations.create(
          bench.samId,
          new CreateIntegration(
              "gh",
              "GH",
              IntegrationKind.MCP_STDIO,
              true,
              Map.of("command", "npx"),
              Map.of(),
              Map.of(
                  "read_pr", ToolPolicy.AUTO,
                  "drop_db", ToolPolicy.DENY,
                  "merge_pr", ToolPolicy.ASK_INBOX),
              true));
      var policy =
          new ChannelTurnPolicy(db, routines, integrations, bench.stores.messages(), clock);
      bench.turns.asks().usePolicy(policy);

      var thread =
          bench.createSharedThread(
              bench.samId,
              bench.acmeChannel.id(),
              "cl-tap",
              "MCP thread",
              "run mcp",
              List.of("claude-code"),
              "try");
      bench.executor.quiesce();

      var initLine = "{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"s-mcp\"}";
      var fake =
          bench.chat.says(
              initLine,
              mcpControlRequest("r-allow", "mcp__gh__read_pr"),
              mcpControlRequest("r-deny", "mcp__gh__drop_db"),
              mcpControlRequest("r-ask", "mcp__gh__merge_pr"));
      bench.executor.quiesce();

      var responses =
          fake.written.stream()
              .map(line -> YamlUtil.parseJsonLine(line, 1 << 20))
              .filter(map -> "control_response".equals(map.get("type")))
              .toList();
      assertEquals(2, responses.size());
      assertTrue(responses.get(0).toString().contains("r-allow"));
      assertTrue(responses.get(0).toString().contains("allow"));
      assertTrue(responses.get(1).toString().contains("r-deny"));
      assertTrue(responses.get(1).toString().contains("deny"));

      var inbox = bench.stores.inbox().page(bench.samId, null, 20).value().items();
      assertEquals(1, inbox.size());
      assertEquals(InboxItem.Kind.APPROVAL, inbox.getFirst().kind());
      assertThrows(
          MessagingConflictException.class,
          () -> bench.stores.inbox().done(bench.samId, inbox.getFirst().id()));

      var session = ThreadChatSessions.openOf(bench, thread.id()).id();
      assertFalse(
          bench
              .turns
              .asks()
              .autoAnswer(
                  session,
                  "no-such-request",
                  new ChatWire.Reply(ChatWire.Decision.ALLOW, null, List.of())));

      var failShell = new AtomicBoolean(false);
      var interruptShell = new AtomicBoolean(false);
      ShellExec stubShell =
          new ShellExec() {
            @Override
            public Result exec(List<String> command) throws IOException, InterruptedException {
              if (interruptShell.get()) {
                throw new InterruptedException("interrupted");
              }
              if (failShell.get()) {
                throw new IOException("container unreachable");
              }
              return new Result(0, "", "");
            }

            @Override
            public Result exec(List<String> command, Path workDir, Duration timeout)
                throws IOException, InterruptedException {
              return exec(command);
            }

            @Override
            public boolean isDryRun() {
              return false;
            }
          };
      var skills = new SkillRegistryStore(db, clock);
      var materializer =
          new CapabilityMaterializer(
              skills,
              integrations,
              Map.of("sail-company", "# Sail Company\n", "sail-office", "# Sail Office\n"));
      var matPolicy =
          new ChannelTurnPolicy(
              db, routines, integrations, bench.stores.messages(), clock, materializer, stubShell);
      assertFalse(matPolicy.prepareTurn(bench.acmeChannel.id(), "acme-try", "claude-code", true));
      assertTrue(materializer.hasMcpConfig("acme-try"));
      assertEquals(CapabilityMaterializer.MCP_JSON_PATH, materializer.mcpConfigPath("acme-try"));
      assertNull(materializer.mcpConfigPath("other-box"));
      bench.chat.host.getLaunch().useMcpConfig(materializer::mcpConfigPath);

      failShell.set(true);
      assertThrows(
          ApiException.class,
          () -> matPolicy.prepareTurn(bench.acmeChannel.id(), "acme-try", "claude-code", true));
      bench.turns.asks().usePolicy(matPolicy);
      var failedMatThread =
          bench.createSharedThread(
              bench.samId,
              bench.acmeChannel.id(),
              "cl-mat-fail",
              "Fail mat thread",
              "should fail materialize",
              List.of("claude-code"),
              "try");
      bench.executor.quiesce();
      assertFalse(
          bench.stores.threads().thread(bench.samId, failedMatThread.id()).value().turnOpen(),
          "failed capability materialization aborts turn cleanly");
      failShell.set(false);
      interruptShell.set(true);
      assertThrows(
          ApiException.class,
          () -> matPolicy.prepareTurn(bench.acmeChannel.id(), "acme-try", "claude-code", true));
      assertTrue(Thread.interrupted());
      interruptShell.set(false);
      bench.turns.asks().usePolicy(policy);

      bench.stores.channels().updateChannel(bench.samId, bench.acmeChannel.id(), false, null, true);
      var pausedThread =
          bench.createSharedThread(
              bench.samId,
              bench.acmeChannel.id(),
              "cl-paused",
              "Paused thread",
              "do not run",
              List.of("claude-code"),
              "try");
      bench.executor.quiesce();
      assertFalse(
          bench.stores.threads().thread(bench.samId, pausedThread.id()).value().turnOpen(),
          "paused channel skips starting regular thread turns");
      bench
          .stores
          .channels()
          .updateChannel(bench.samId, bench.acmeChannel.id(), false, null, false);

      var automation =
          new SailApiServer.Automation(
              routines,
              new RoutineTriggerStore(db, clock),
              skills,
              integrations,
              RateLimiter.perMinute(30, 10),
              null,
              null);
      var boxed =
          ThreadTurnsOnTheBox.open(
              bench.stores,
              bench.chat.host,
              db,
              new BoxInstances(bench.chat.incus),
              bench.computers.machines());
      boxed.close();
      var boxedWithShell =
          ThreadTurnsOnTheBox.open(
              bench.stores,
              bench.chat.host,
              db,
              new BoxInstances(bench.chat.incus),
              bench.computers.machines(),
              RunnerRegistry.defaultSinks(bench.stores.runners()::markOffline),
              automation,
              stubShell);
      boxedWithShell.close();
      matPolicy.onTurnFailed(thread.id(), "container failed");
    }
  }

  @Test
  void interactiveTurnsOnRoutineDeskAndRunThreadsInheritEnabledApprovalPolicy() {
    try (var bench = new ThreadBench(tempDir)) {
      var db = bench.chat.db;
      var clock = bench.chat.clock;
      var routines = new RoutineStore(db, clock);
      var secrets = IntegrationSecrets.at(tempDir.resolve("desk-secrets.key"));
      var integrations = new IntegrationStore(db, secrets, TransportValidator.strict(), clock);
      var policy =
          new ChannelTurnPolicy(db, routines, integrations, bench.stores.messages(), clock);
      var channelId = bench.acmeChannel.id();
      var samId = bench.samId;

      integrations.create(
          samId,
          new CreateIntegration(
              "linear",
              "Linear",
              IntegrationKind.MCP_STDIO,
              true,
              Map.of("command", "npx"),
              Map.of(),
              Map.of("list_issues", ToolPolicy.AUTO),
              true));

      assertTrue(
          ai.singlr.sail.routine.RoutineSummaries.approvalPolicyForThread(db, null).isEmpty());
      assertTrue(
          ai.singlr.sail.routine.RoutineSummaries.approvalPolicyForThread(db, "   ").isEmpty());

      var deskRoutine =
          routines
              .create(
                  samId,
                  new CreateSpec(
                      "chief-desk",
                      "Chief of Staff",
                      null,
                      true,
                      TriggerKind.MANUAL,
                      null,
                      "UTC",
                      channelId,
                      samId,
                      "claude-code",
                      "brief",
                      ThreadMode.REUSE_THREAD,
                      500L,
                      ApprovalPolicy.ASK_OUTBOUND),
                  true)
              .value()
              .routine();
      var deskThreadId = deskRoutine.threadId();

      assertEquals(
          TurnPolicy.Decision.ALLOW,
          policy.decide(deskThreadId, editPermission("edit-desk", "artifacts/hello-world.md")));
      assertEquals(
          TurnPolicy.Decision.ASK_INBOX,
          policy.decide(deskThreadId, commandPermission("cmd-desk")));
      assertEquals(
          TurnPolicy.Decision.ASK_INBOX, policy.decide(deskThreadId, webPermission("web-desk")));
      assertEquals(
          TurnPolicy.Decision.ASK_INBOX,
          policy.decide(deskThreadId, mcpPermission("mcp-desk", "mcp__linear__list_issues")));
      assertEquals(
          TurnPolicy.Decision.ASK_INBOX,
          policy.decide(deskThreadId, new ChatItem.Plan("plan-desk", "c-plan", "plan", false)));

      var newThreadRoutine =
          routines
              .create(
                  samId,
                  new CreateSpec(
                      "chief-new",
                      "Chief New",
                      null,
                      true,
                      TriggerKind.MANUAL,
                      null,
                      "UTC",
                      channelId,
                      samId,
                      "claude-code",
                      "brief",
                      ThreadMode.NEW_THREAD,
                      500L,
                      ApprovalPolicy.ASK_OUTBOUND),
                  true)
              .value()
              .routine();
      var claimed =
          routines
              .claimTriggered(newThreadRoutine.id(), "manual", false, clock.instant())
              .orElseThrow();
      var runThreadId =
          bench
              .stores
              .threads()
              .createThread(
                  samId,
                  channelId,
                  "cl-chief-new",
                  "Chief New",
                  "brief",
                  ThreadStore.Visibility.CHANNEL,
                  List.of(),
                  "claude-code")
              .value()
              .id();
      routines.attachThread(claimed.run().id(), newThreadRoutine.id(), runThreadId, false);
      policy.onTurnClosed(runThreadId, new TurnStore.Usage(5L, 5L, 0.01, 50L));
      assertTrue(routines.activeRunForThread(runThreadId).isEmpty());

      assertEquals(
          TurnPolicy.Decision.ALLOW,
          policy.decide(runThreadId, editPermission("edit-run", "artifacts/hello-world.md")));
      assertEquals(
          TurnPolicy.Decision.ASK_INBOX, policy.decide(runThreadId, commandPermission("cmd-run")));

      var disabledSpec =
          new ai.singlr.sail.routine.RoutineTypes.UpdateSpec(
              null, null, false, null, null, null, null, null, null, null, null, null, null);
      routines.update(samId, deskRoutine.id(), disabledSpec, true);
      routines.update(samId, newThreadRoutine.id(), disabledSpec, true);

      assertEquals(
          TurnPolicy.Decision.ASK_INBOX,
          policy.decide(deskThreadId, editPermission("edit-desk-off", "artifacts/hello-world.md")));
      assertEquals(
          TurnPolicy.Decision.ASK_INBOX,
          policy.decide(runThreadId, editPermission("edit-run-off", "artifacts/hello-world.md")));

      var autoDesk =
          routines
              .create(
                  samId,
                  new CreateSpec(
                      "auto-desk",
                      "Auto Desk",
                      null,
                      true,
                      TriggerKind.MANUAL,
                      null,
                      "UTC",
                      channelId,
                      samId,
                      "claude-code",
                      "auto",
                      ThreadMode.REUSE_THREAD,
                      500L,
                      ApprovalPolicy.AUTO),
                  true)
              .value()
              .routine();
      assertEquals(
          TurnPolicy.Decision.ALLOW,
          policy.decide(
              autoDesk.threadId(), editPermission("edit-auto", "artifacts/hello-world.md")));
      assertEquals(
          TurnPolicy.Decision.ALLOW,
          policy.decide(
              autoDesk.threadId(), mcpPermission("mcp-auto", "mcp__linear__list_issues")));
      assertEquals(
          TurnPolicy.Decision.ALLOW,
          policy.decide(
              autoDesk.threadId(), new ChatItem.Plan("plan-auto", "c-auto", "plan", false)));

      var movedChannel =
          bench.stores.channels().createChannel(samId, "ch-moved", "moved", "claude-code").value();
      var autoRun =
          routines.claimTriggered(autoDesk.id(), "manual", false, clock.instant()).orElseThrow();
      routines.attachThread(autoRun.run().id(), autoDesk.id(), autoDesk.threadId(), true);
      policy.onTurnClosed(autoDesk.threadId(), new TurnStore.Usage(1L, 1L, 0.01, 10L));
      var oldAutoDeskThreadId = autoDesk.threadId();
      routines.update(
          samId,
          autoDesk.id(),
          new ai.singlr.sail.routine.RoutineTypes.UpdateSpec(
              null,
              null,
              null,
              null,
              null,
              null,
              movedChannel.id(),
              null,
              null,
              null,
              null,
              null,
              null),
          true);
      assertEquals(
          TurnPolicy.Decision.ASK_INBOX,
          policy.decide(
              oldAutoDeskThreadId, editPermission("edit-detached", "artifacts/hello-world.md")),
          "detached desk thread must not continue inheriting moved routine policy");

      var askAllDesk =
          routines
              .create(
                  samId,
                  new CreateSpec(
                      "strict-desk",
                      "Strict Desk",
                      null,
                      true,
                      TriggerKind.MANUAL,
                      null,
                      "UTC",
                      channelId,
                      samId,
                      "claude-code",
                      "strict",
                      ThreadMode.REUSE_THREAD,
                      500L,
                      ApprovalPolicy.ASK_ALL),
                  true)
              .value()
              .routine();
      assertEquals(
          TurnPolicy.Decision.ASK_INBOX,
          policy.decide(
              askAllDesk.threadId(), editPermission("edit-strict", "artifacts/hello-world.md")));

      var mentionedThread =
          bench
              .stores
              .threads()
              .createThread(
                  samId,
                  channelId,
                  "cl-mention-human",
                  "Ordinary Human Thread",
                  "hi",
                  ThreadStore.Visibility.CHANNEL,
                  List.of(),
                  "claude-code")
              .value()
              .id();
      ai.singlr.sail.routine.RoutineSummaries.recordMentionRun(
          routines,
          autoDesk.id(),
          mentionedThread,
          RunStatus.COMPLETED,
          0L,
          "subscription",
          "ok",
          null,
          clock.instant(),
          clock.instant());
      assertEquals(
          TurnPolicy.Decision.ASK_INBOX,
          policy.decide(
              mentionedThread, editPermission("edit-mention-leak", "artifacts/hello-world.md")),
          "a past @mention ledger row must not leak routine approval policy onto a human thread");
    }
  }

  @Test
  void personalClaudeAiConnectorsAreDeniedAndSailCompanySkillIsWithheldWhenCliAbsentOrShared() {
    try (var bench = new ThreadBench(tempDir)) {
      var db = bench.chat.db;
      var clock = bench.chat.clock;
      var routines = new RoutineStore(db, clock);
      var secrets = IntegrationSecrets.at(tempDir.resolve("iso-secrets.key"));
      var integrations = new IntegrationStore(db, secrets, TransportValidator.strict(), clock);
      var skills = new SkillRegistryStore(db, clock);
      var materializer =
          new CapabilityMaterializer(
              skills,
              integrations,
              Map.of("sail-company", "# Sail Company\n", "sail-office", "# Sail Office\n"));

      var sailBinaryPresent = new AtomicBoolean(false);
      var pushedFiles = new java.util.ArrayList<String>();
      ShellExec stubShell =
          new ShellExec() {
            @Override
            public Result exec(List<String> command) {
              var joined = String.join(" ", command);
              if (joined.contains("test -x /usr/local/bin/sail")) {
                return sailBinaryPresent.get() ? new Result(0, "", "") : new Result(1, "", "");
              }
              pushedFiles.add(joined);
              return new Result(0, "", "");
            }

            @Override
            public Result exec(List<String> command, Path workDir, Duration timeout) {
              return exec(command);
            }

            @Override
            public boolean isDryRun() {
              return false;
            }
          };

      var policy =
          new ChannelTurnPolicy(
              db, routines, integrations, bench.stores.messages(), clock, materializer, stubShell);
      bench.turns.asks().usePolicy(policy);

      var autoDesk =
          routines
              .create(
                  bench.samId,
                  new CreateSpec(
                      "auto-iso-desk",
                      "Auto Iso Desk",
                      null,
                      true,
                      TriggerKind.MANUAL,
                      null,
                      "UTC",
                      bench.acmeChannel.id(),
                      bench.samId,
                      "claude-code",
                      "auto",
                      ThreadMode.REUSE_THREAD,
                      500L,
                      ApprovalPolicy.AUTO),
                  true)
              .value()
              .routine();

      assertEquals(
          TurnPolicy.Decision.DENY,
          policy.decide(autoDesk.threadId(), mcpPermission("p-doc", "mcp__claude_ai_Docs__create")),
          "personal claude.ai connector must be denied even under AUTO policy");
      assertEquals(
          TurnPolicy.Decision.DENY,
          policy.decide(
              autoDesk.threadId(), mcpPermissionWords("p-doc-words", "mcp__claude_ai_Docs__read")),
          "personal claude.ai connector must be denied via words fallback too");
      // M3: Non-MCP ToolKind (e.g. ToolKind.OTHER from uppercase or bare claude_ai_ names) MUST
      // also be hard-denied before ApprovalPolicy.AUTO allows it.
      for (var bypassName :
          List.of("claude_ai_Calendar", "MCP__CLAUDE_AI_Gmail__send", "  mcp__claude_ai_Docs  ")) {
        var otherKindPerm =
            new ChatItem.Permission(
                "p-bypass-" + bypassName.trim(),
                "call-bypass",
                null,
                ChatItem.ToolKind.OTHER,
                bypassName,
                null,
                new ChatItem.Detail.Other(bypassName, "{}", false),
                List.of(),
                false);
        assertEquals(
            TurnPolicy.Decision.DENY,
            policy.decide(autoDesk.threadId(), otherKindPerm),
            "personal claude.ai connector must be denied even when ToolKind is OTHER: "
                + bypassName);
      }

      // ThreadTurnTap denies personal claude.ai connectors with the explicit message.
      var thread =
          bench.createSharedThread(
              bench.samId,
              bench.acmeChannel.id(),
              "cl-iso-tap",
              "Iso thread",
              "publish report",
              List.of("claude-code"),
              "try");
      bench.executor.quiesce();
      var initLine = "{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"s-iso\"}";
      var fake =
          bench.chat.says(
              initLine, mcpControlRequest("r-personal-doc", "mcp__claude_ai_Docs__create"));
      bench.executor.quiesce();
      var denyLines =
          fake.written.stream().filter(line -> line.contains("r-personal-doc")).toList();
      assertEquals(1, denyLines.size());
      assertTrue(
          denyLines
              .getFirst()
              .contains("Personal account connectors are disabled in company threads."),
          "tap must return explicit personal-connector denial reason: " + denyLines.getFirst());

      // When /usr/local/bin/sail is absent, both sail-company and sail-office skills are withheld.
      pushedFiles.clear();
      sailBinaryPresent.set(false);
      policy.prepareTurn(
          autoDesk.threadId(), bench.acmeChannel.id(), "acme", "try", "claude-code", true);
      assertFalse(
          pushedFiles.stream()
              .anyMatch(cmd -> cmd.contains("/home/dev/.claude/skills/sail-company")),
          "sail-company skill must be withheld when /usr/local/bin/sail is absent: " + pushedFiles);
      assertFalse(
          pushedFiles.stream()
              .anyMatch(cmd -> cmd.contains("/home/dev/.claude/skills/sail-office")),
          "sail-office skill must be withheld when /usr/local/bin/sail is absent: " + pushedFiles);

      // When /usr/local/bin/sail is present on a non-shared thread, both skills are installed.
      pushedFiles.clear();
      sailBinaryPresent.set(true);
      policy.prepareTurn(
          autoDesk.threadId(), bench.acmeChannel.id(), "acme", "try", "claude-code", true);
      assertTrue(
          pushedFiles.stream()
              .anyMatch(cmd -> cmd.contains("/home/dev/.claude/skills/sail-company")),
          "sail-company skill must be materialized when /usr/local/bin/sail is present: "
              + pushedFiles);
      assertTrue(
          pushedFiles.stream()
              .anyMatch(cmd -> cmd.contains("/home/dev/.claude/skills/sail-office")),
          "sail-office skill must be materialized when /usr/local/bin/sail is present: "
              + pushedFiles);

      // On a shared=1 thread computer, both skills are withheld even when sail binary exists.
      pushedFiles.clear();
      policy.prepareTurn(thread.id(), bench.acmeChannel.id(), "acme", "try", "claude-code", true);
      assertFalse(
          pushedFiles.stream()
              .anyMatch(cmd -> cmd.contains("/home/dev/.claude/skills/sail-company")),
          "sail-company skill must be withheld on shared=1 thread computers: " + pushedFiles);
      assertFalse(
          pushedFiles.stream()
              .anyMatch(cmd -> cmd.contains("/home/dev/.claude/skills/sail-office")),
          "sail-office skill must be withheld on shared=1 thread computers: " + pushedFiles);
    }
  }

  private static ChatItem.Permission editPermission(String id, String path) {
    return new ChatItem.Permission(
        id,
        "call-" + id,
        null,
        ChatItem.ToolKind.EDIT,
        "Write " + path,
        null,
        new ChatItem.Detail.Edit(
            List.of(
                new ChatItem.Change(
                    ChatItem.ChangeKind.CHANGE, path, null, null, "# Hello\n", false, false))),
        List.of(),
        false);
  }

  private static String mcpControlRequest(String requestId, String toolName) {
    return "{\"type\":\"control_request\",\"request_id\":\""
        + requestId
        + "\",\"request\":{\"subtype\":\"can_use_tool\",\"tool_name\":\""
        + toolName
        + "\",\"display_name\":\""
        + toolName
        + "\",\"input\":{},\"tool_use_id\":\"toolu_"
        + requestId
        + "\"}}";
  }

  private static ChatItem.Permission mcpPermission(String id, String toolName) {
    return new ChatItem.Permission(
        id,
        "call-" + id,
        null,
        ChatItem.ToolKind.MCP,
        "call " + toolName,
        null,
        new ChatItem.Detail.Other(toolName, "{}", false),
        List.of(),
        false);
  }

  private static ChatItem.Permission mcpPermissionWords(String id, String words) {
    return new ChatItem.Permission(
        id,
        "call-" + id,
        null,
        ChatItem.ToolKind.MCP,
        words,
        null,
        new ChatItem.Detail.Read("/tmp/x", false),
        List.of(),
        false);
  }

  private static ChatItem.Permission readPermission(String id) {
    return new ChatItem.Permission(
        id,
        "call-" + id,
        null,
        ChatItem.ToolKind.READ,
        "read file",
        null,
        new ChatItem.Detail.Read("/tmp/x", false),
        List.of(),
        false);
  }

  private static ChatItem.Permission webPermission(String id) {
    return new ChatItem.Permission(
        id,
        "call-" + id,
        null,
        ChatItem.ToolKind.WEB,
        "fetch url",
        null,
        new ChatItem.Detail.Fetch("https://example.com", false),
        List.of(),
        false);
  }

  private static ChatItem.Permission commandPermission(String id) {
    return new ChatItem.Permission(
        id,
        "call-" + id,
        null,
        ChatItem.ToolKind.COMMAND,
        "curl https://example.com",
        null,
        new ChatItem.Detail.Command("curl https://example.com", false, false),
        List.of(),
        false);
  }
}
