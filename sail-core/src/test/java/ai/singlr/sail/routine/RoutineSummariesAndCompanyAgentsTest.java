/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.routine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.routine.RoutineTypes.ApprovalPolicy;
import ai.singlr.sail.routine.RoutineTypes.CloakMode;
import ai.singlr.sail.routine.RoutineTypes.CreateSpec;
import ai.singlr.sail.routine.RoutineTypes.CreateTriggerSpec;
import ai.singlr.sail.routine.RoutineTypes.RunStatus;
import ai.singlr.sail.routine.RoutineTypes.RuntimeKind;
import ai.singlr.sail.routine.RoutineTypes.ThreadMode;
import ai.singlr.sail.routine.RoutineTypes.TriggerKind;
import ai.singlr.sail.routine.RoutineTypes.TriggerRuleKind;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.DailySpend;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.UnsettledTurns;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;

/**
 * Unit tests for K4 store additions in {@code sail-core}: {@link RoutineSummaries}, {@link
 * DailySpend}, {@link DatabaseCatalog#agentsPaused()}, and visible Company Agent membership and
 * thread attachment ({@code VisibleCompanyAgents}).
 */
class RoutineSummariesAndCompanyAgentsTest {

  private static final Instant NOW = Instant.parse("2026-12-20T10:00:00Z");

  @Test
  void routineSummariesDailySpendAndCompanyAgentVisibilityWorkInCore() {
    try (var db = Sqlite.openMemory()) {
      new SchemaManager(db).migrate();
      var streamLog = new StreamLog(db, (event, audience) -> {});
      var fdes = new FdeStore(db);
      var ada = fdes.add("ada", "Ada", "ada@standardapplied.com", "admin").id();
      var bob = fdes.add("bob", "Bob", "bob@standardapplied.com", "member").id();
      var channels = new ChannelStore(db, streamLog);
      var threads = new ThreadStore(db, streamLog);
      var agents = new ThreadAgents(db, streamLog);
      var messages = new ThreadMessages(db, streamLog);
      var routines = new RoutineStore(db, () -> NOW);
      var triggers = new RoutineTriggerStore(db, () -> NOW);

      var opsCh = channels.createChannel(ada, "ch-ops", "ops").value().id();
      var privCh = channels.createChannel(bob, "ch-priv", "priv").value().id();

      assertTrue(RoutineSummaries.listForPerson(db, ada, NOW).value().isEmpty());

      var heliosRoutine =
          routines
              .create(
                  ada,
                  new CreateSpec(
                      "rev-ops",
                      "Rev Ops",
                      null,
                      true,
                      TriggerKind.MANUAL,
                      null,
                      "UTC",
                      opsCh,
                      ada,
                      "claude-code",
                      "Review deals.",
                      ThreadMode.NEW_THREAD,
                      0L,
                      ApprovalPolicy.ASK_OUTBOUND,
                      null,
                      true,
                      RuntimeKind.HELIOS,
                      "anthropic/claude-sonnet-4-6",
                      CloakMode.INHERIT,
                      "Be concise.",
                      100L),
                  true)
              .value()
              .routine();
      var pausedRoutine =
          routines
              .create(
                  ada,
                  new CreateSpec(
                      "paused-ops",
                      "Paused Ops",
                      null,
                      false,
                      TriggerKind.MANUAL,
                      null,
                      "UTC",
                      opsCh,
                      ada,
                      "claude-code",
                      "Paused.",
                      ThreadMode.NEW_THREAD,
                      0L,
                      ApprovalPolicy.ASK_OUTBOUND),
                  true)
              .value()
              .routine();
      var privateRoutine =
          routines
              .create(
                  bob,
                  new CreateSpec(
                      "secret-ops",
                      "Secret Ops",
                      null,
                      true,
                      TriggerKind.MANUAL,
                      null,
                      "UTC",
                      privCh,
                      bob,
                      "claude-code",
                      "Secret.",
                      ThreadMode.NEW_THREAD,
                      0L,
                      ApprovalPolicy.ASK_OUTBOUND),
                  true)
              .value()
              .routine();

      triggers.create(
          ada,
          heliosRoutine.id(),
          new CreateTriggerSpec(
              TriggerRuleKind.SCHEDULE, true, "0 9 * * *", "UTC", null, null, null, null, null),
          true);

      // Record yesterday's run (ignored) + two runs today summing to 120 cents (> 100 cap).
      var yest = NOW.minus(Duration.ofDays(1));
      var rOld = routines.claimManual(ada, heliosRoutine.id(), true, yest).orElseThrow();
      routines.completeRun(rOld.run().id(), RunStatus.COMPLETED, 500L, "Old", null, yest);
      var r1 = routines.claimManual(ada, heliosRoutine.id(), true, NOW).orElseThrow();
      routines.completeRun(r1.run().id(), RunStatus.COMPLETED, 70L, "One", null, NOW);
      var r2 = routines.claimManual(ada, heliosRoutine.id(), true, NOW).orElseThrow();
      routines.completeRun(r2.run().id(), RunStatus.COMPLETED, 50L, "Two", null, NOW);

      assertEquals(120L, DailySpend.companyDailySpentCents(db, NOW));
      assertEquals(
          Map.of(heliosRoutine.id(), 120L),
          db.read(() -> DailySpend.dailySpentByRoutineInTx(db, NOW)));
      assertTrue(RoutineSummaries.checkDailyBudgetExceeded(db, heliosRoutine, NOW).isPresent());

      var summaries = RoutineSummaries.listForPerson(db, ada, NOW).value();
      assertEquals(2, summaries.size());
      var revSummary =
          summaries.stream()
              .filter(s -> s.routine().id().equals(heliosRoutine.id()))
              .findFirst()
              .orElseThrow();
      assertEquals(1, revSummary.triggers().size());
      assertEquals(120L, revSummary.dailySpentCents());

      // Visible enabled and paused Company Agents appear in channel members (K4e, O2); private
      // channel routines remain hidden.
      var members = channels.members(ada, opsCh).value();
      var companyMembers =
          members.stream().filter(m -> m.kind() == ChannelStore.MemberKind.COMPANY_AGENT).toList();
      assertEquals(2, companyMembers.size());
      var revMember =
          companyMembers.stream()
              .filter(m -> heliosRoutine.id().equals(m.id()))
              .findFirst()
              .orElseThrow();
      assertEquals("rev-ops", revMember.handle());
      assertNull(revMember.harness());
      assertEquals("idle", revMember.status());
      var pausedMember =
          companyMembers.stream()
              .filter(m -> !heliosRoutine.id().equals(m.id()))
              .findFirst()
              .orElseThrow();
      assertEquals("paused", pausedMember.status());

      // Thread add/remove/advanceHanded & mention resolution for visible Company Agents.
      var thread =
          threads
              .createThread(
                  ada,
                  opsCh,
                  "th-k4-core",
                  "Deal",
                  "Open.",
                  ThreadStore.Visibility.CHANNEL,
                  List.of())
              .value();
      var added = agents.addAgent(ada, thread.id(), "rev-ops").value();
      assertEquals(List.of(heliosRoutine.id()), added.agents());
      agents.advanceHanded(thread.id(), heliosRoutine.id(), 1L);
      assertTrue(agents.removeAgent(ada, thread.id(), "rev-ops").value().agents().isEmpty());

      assertThrows(
          IllegalArgumentException.class,
          () -> agents.addAgent(ada, thread.id(), pausedRoutine.slug()));
      assertThrows(
          IllegalArgumentException.class,
          () -> agents.addAgent(ada, thread.id(), privateRoutine.slug()));

      var posted =
          messages
              .postMessage(
                  ada,
                  thread.id(),
                  "m-k4-core",
                  "Hi <@rev-ops>",
                  ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
                  List.of("rev-ops"))
              .value();
      assertEquals(List.of("rev-ops"), posted.mentions());

      // Company-wide agents_paused toggle via DatabaseCatalog.
      var catalog = new DatabaseCatalog(db);
      assertFalse(catalog.agentsPaused());
      catalog.updateSettings(false, null, null, null, null, true, streamLog, () -> NOW);
      assertTrue(catalog.agentsPaused());
      assertTrue(routines.isCompanyPaused());
      assertTrue(routines.isChannelPaused(opsCh));

      // Reserved harness names cannot be used as routine slugs.
      assertThrows(
          IllegalArgumentException.class,
          () ->
              routines.create(
                  ada,
                  new CreateSpec(
                      "claude-code",
                      "Shadow Claude",
                      null,
                      true,
                      TriggerKind.MANUAL,
                      null,
                      "UTC",
                      opsCh,
                      ada,
                      "claude-code",
                      "Shadow.",
                      ThreadMode.NEW_THREAD,
                      0L,
                      ApprovalPolicy.ASK_OUTBOUND),
                  true));

      // Subscription rows never count toward daily spend or daily budget even with non-zero cost.
      db.execute(
          "INSERT INTO routine_runs (id, routine_id, trigger_source, status, cost_cents,"
              + " started_at, ended_at, billing_source)"
              + " VALUES ('sub-leak', ?1, 'manual', 'failed', 999, ?2, ?2, 'subscription')",
          pausedRoutine.id(),
          NOW);
      assertEquals(120L, DailySpend.companyDailySpentCents(db, NOW));
      assertNull(
          db.read(() -> DailySpend.dailySpentByRoutineInTx(db, NOW)).get(pausedRoutine.id()));

      // Session isolation: interactive claude-code and Company Agent share (thread, harness)
      // safely.
      var chats = new ChatStore(db);
      var turns = new TurnStore(db, streamLog);
      var unsettled = new UnsettledTurns(db);
      agents.addAgent(ada, thread.id(), heliosRoutine.id());
      db.execute(
          "INSERT INTO thread_agents (thread_id, agent, handed, joined_at)"
              + " VALUES (?1, 'claude-code', 0, 1)",
          thread.id());
      chats.open(
          new ChatStore.Chat(
              "sess-interactive",
              ada,
              "acme",
              "main",
              "claude-code",
              "default",
              false,
              null,
              false,
              false,
              0L,
              NOW,
              null,
              thread.id(),
              null));
      chats.open(
          new ChatStore.Chat(
              "sess-company-agent",
              ada,
              "acme",
              "main",
              "claude-code",
              "default",
              false,
              null,
              false,
              false,
              0L,
              NOW,
              null,
              thread.id(),
              heliosRoutine.id()));
      assertEquals(
          "sess-interactive",
          ChatStore.ThreadSessions.openFor(chats, thread.id(), "claude-code").orElseThrow().id());
      assertEquals(
          "sess-company-agent",
          ChatStore.ThreadSessions.openFor(chats, thread.id(), heliosRoutine.id())
              .orElseThrow()
              .id());
      assertEquals(
          heliosRoutine.id(), turns.asks().sessionAgent("sess-company-agent").orElseThrow());
      assertEquals("claude-code", turns.asks().sessionAgent("sess-interactive").orElseThrow());
      assertTrue(
          unsettled.unowned().isEmpty(),
          "both interactive and Company Agent sessions remain owned while attached");

      // advanceHanded preserves priority_at when newer messages exist and clears it at tail.
      db.execute(
          "UPDATE thread_agents SET priority_at = 555 WHERE thread_id = ?1 AND agent = ?2",
          thread.id(),
          heliosRoutine.id());
      var tailSeq = threads.thread(ada, thread.id()).value().last().seq();
      agents.advanceHanded(thread.id(), heliosRoutine.id(), tailSeq - 1L);
      assertEquals(
          555L,
          db.queryOne(
                  "SELECT priority_at FROM thread_agents WHERE thread_id = ?1 AND agent = ?2",
                  row -> row.integer(0),
                  thread.id(),
                  heliosRoutine.id())
              .orElseThrow());
      agents.advanceHanded(thread.id(), heliosRoutine.id(), tailSeq);
      assertTrue(
          db.queryOne(
                  "SELECT priority_at FROM thread_agents WHERE thread_id = ?1 AND agent = ?2",
                  row -> row.isNull(0),
                  thread.id(),
                  heliosRoutine.id())
              .orElseThrow());

      // Deleting a routine detaches it from thread_agents and renders its session unowned.
      routines.delete(ada, heliosRoutine.id(), true);
      assertFalse(agents.participating(thread.id(), heliosRoutine.id()));
      assertEquals(
          List.of("sess-company-agent"),
          unsettled.unowned().stream().map(UnsettledTurns.Unowned::session).toList());
    }
  }
}
