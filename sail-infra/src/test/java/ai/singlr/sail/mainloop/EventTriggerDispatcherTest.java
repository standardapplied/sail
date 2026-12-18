/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.helios.HeliosCloak;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.routine.RoutineRunner;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.routine.RoutineTypes;
import ai.singlr.sail.store.DefaultCompanyTemplate;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.Task;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.WakeStore;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

final class EventTriggerDispatcherTest {

  @TempDir Path tempDir;

  @Test
  void dispatchesMatchingEventTriggersBlocksSelfLoopsAndIsolatesRestrictedThreads()
      throws Exception {
    try (var world = new CompanyTestWorld(tempDir)) {
      var captured = new ArrayList<CapturedEvent>();
      var streamLog =
          new StreamLog(
              world.db, (event, audience) -> captured.add(new CapturedEvent(event, audience)));
      Actor.run(
          Actor.system(),
          () -> new ProjectStore(world.db).upsert(DefaultCompanyTemplate.definition()));
      DefaultCompanyTemplate.register(world.db, DefaultCompanyTemplate.PROJECT, "v1");
      var stores = CompanyStores.open(world.db, streamLog, world.clock);
      var routines = new RoutineStore(world.db, world.clock);
      var triggers = new RoutineTriggerStore(world.db, world.clock);
      var wakes = new WakeStore(world.db, world.clock);
      var runner =
          new RoutineRunner(
              routines,
              stores.threads(),
              stores.messages(),
              new ThreadAgents(world.db, streamLog),
              (t, a, n) -> {},
              wakes,
              world.clock);

      var routine =
          routines
              .create(
                  world.adaId,
                  new RoutineTypes.CreateSpec(
                      "intake-watcher",
                      "Intake Watcher",
                      "Watches intake threads",
                      true,
                      RoutineTypes.TriggerKind.MANUAL,
                      null,
                      "UTC",
                      world.opsChannelId,
                      world.adaId,
                      "claude-code",
                      "Triage the new thread.",
                      RoutineTypes.ThreadMode.REUSE_THREAD,
                      500L,
                      RoutineTypes.ApprovalPolicy.ASK_OUTBOUND,
                      null,
                      true,
                      RoutineTypes.RuntimeKind.HELIOS,
                      "anthropic:claude-opus-5-5",
                      RoutineTypes.CloakMode.ON,
                      "Be concise and never leak client names.",
                      1000L),
                  true)
              .value()
              .routine();

      var threadTrigger =
          triggers
              .create(
                  world.adaId,
                  routine.id(),
                  new RoutineTypes.CreateTriggerSpec(
                      RoutineTypes.TriggerRuleKind.EVENT,
                      true,
                      null,
                      null,
                      "thread.added",
                      world.opsChannelId,
                      null,
                      "test -f /tmp/work",
                      "Inspect intake event."),
                  true)
              .value()
              .trigger();
      var stageTrigger =
          triggers
              .create(
                  world.adaId,
                  routine.id(),
                  new RoutineTypes.CreateTriggerSpec(
                      RoutineTypes.TriggerRuleKind.EVENT,
                      true,
                      null,
                      null,
                      "task.changed",
                      world.opsChannelId,
                      "in_review",
                      null,
                      "Review task ready for QA."),
                  true)
              .value()
              .trigger();

      try (var dispatcher =
          new EventTriggerDispatcher(triggers, stores.threads(), runner, world.clock)) {
        captured.clear();
        var restricted =
            stores
                .threads()
                .createThread(
                    world.bobId,
                    world.opsChannelId,
                    "sec-1",
                    "Bob Private",
                    "Secret",
                    ThreadStore.Visibility.RESTRICTED,
                    List.of(),
                    null)
                .value();
        var restrictedEvent =
            findEvent(captured, StreamLog.EventType.THREAD_ADDED, restricted.id());
        assertEquals(
            0,
            dispatcher.processEvent(restrictedEvent.event(), restrictedEvent.audience()),
            "Restricted thread invisible to routine owner must never fire event trigger");

        captured.clear();
        var publicThread =
            stores
                .threads()
                .createThread(
                    world.bobId,
                    world.opsChannelId,
                    "pub-1",
                    "Client Intake",
                    "New request",
                    ThreadStore.Visibility.CHANNEL,
                    List.of(),
                    null)
                .value();
        var pubEvent = findEvent(captured, StreamLog.EventType.THREAD_ADDED, publicThread.id());
        assertEquals(1, dispatcher.processEvent(pubEvent.event(), pubEvent.audience()));

        var updatedRoutine = routines.findById(routine.id()).orElseThrow();
        var queued = wakes.listByThread(updatedRoutine.threadId());
        assertEquals(1, queued.size());
        var payload = WakeDispatch.parsePayload(queued.getFirst().payloadJson());
        assertEquals("helios", payload.get("runtime_kind"));
        assertEquals("anthropic:claude-opus-5-5", payload.get("model"));
        assertEquals("on", payload.get("cloak_mode"));
        assertEquals("Be concise and never leak client names.", payload.get("instructions_md"));
        assertEquals(threadTrigger.id(), payload.get("trigger_id"));
        assertFalse(
            payload.containsKey("precheck_command"),
            "Untrusted wake payload must never carry executable precheck_command");

        var run1 = routines.listRunsForPerson(world.adaId, routine.id(), 5).getFirst();
        routines.completeRun(
            run1.id(), RoutineTypes.RunStatus.COMPLETED, 0L, "done", null, world.clock.instant());

        captured.clear();
        var childOfRoutine =
            stores
                .threads()
                .createChild(
                    world.opsChannelId, updatedRoutine.threadId(), "Self Subthread", world.adaId);
        var childEvent = findEvent(captured, StreamLog.EventType.THREAD_ADDED, childOfRoutine.id());
        assertEquals(
            0,
            dispatcher.processEvent(childEvent.event(), childEvent.audience()),
            "Direct child of routine's own thread must not re-trigger the routine");

        captured.clear();
        stores
            .tasks()
            .put(
                world.adaId,
                publicThread.id(),
                new TaskStore.Change(Task.Stage.READY, null, null, null, null, null));
        var openEvent = findEvent(captured, StreamLog.EventType.TASK_CHANGED, publicThread.id());
        assertEquals(
            0,
            dispatcher.processEvent(openEvent.event(), openEvent.audience()),
            "Non-matching task stage must not fire stage-filtered trigger");

        var claimedTask =
            stores
                .tasks()
                .claim(world.adaId, publicThread.id(), "claim-1", false, TaskStore.Claimer.PERSON);
        captured.clear();
        stores
            .tasks()
            .put(
                world.adaId,
                publicThread.id(),
                new TaskStore.Change(
                    Task.Stage.IN_REVIEW, null, null, null, null, claimedTask.token()));
        var reviewEvent = findEvent(captured, StreamLog.EventType.TASK_CHANGED, publicThread.id());
        assertEquals(1, dispatcher.processEvent(reviewEvent.event(), reviewEvent.audience()));
        var queuedAfter = wakes.listByThread(updatedRoutine.threadId());
        assertEquals(2, queuedAfter.size());
        var reviewPayload = WakeDispatch.parsePayload(queuedAfter.getLast().payloadJson());
        assertEquals(stageTrigger.id(), reviewPayload.get("trigger_id"));

        var newThreadRoutine =
            routines
                .create(
                    world.adaId,
                    new RoutineTypes.CreateSpec(
                        "new-thread-watcher",
                        "New Thread Watcher",
                        "",
                        true,
                        RoutineTypes.TriggerKind.MANUAL,
                        null,
                        "UTC",
                        world.opsChannelId,
                        world.adaId,
                        "claude-code",
                        "Handle intake",
                        RoutineTypes.ThreadMode.NEW_THREAD,
                        500L,
                        RoutineTypes.ApprovalPolicy.ASK_OUTBOUND),
                    true)
                .value()
                .routine();
        triggers.create(
            world.adaId,
            newThreadRoutine.id(),
            new RoutineTypes.CreateTriggerSpec(
                RoutineTypes.TriggerRuleKind.EVENT,
                true,
                null,
                null,
                "thread.added",
                world.opsChannelId,
                null,
                null,
                null),
            true);
        captured.clear();
        var manualClaim =
            routines
                .claimManual(world.adaId, newThreadRoutine.id(), true, world.clock.instant())
                .orElseThrow();
        var spawnedByNewThreadRoutine = runner.execute(manualClaim, null);
        routines.completeRun(
            manualClaim.run().id(),
            RoutineTypes.RunStatus.COMPLETED,
            0L,
            "done",
            null,
            world.clock.instant());
        var selfEvent =
            findEvent(captured, StreamLog.EventType.THREAD_ADDED, spawnedByNewThreadRoutine);
        assertEquals(
            0,
            dispatcher.processEvent(selfEvent.event(), selfEvent.audience()),
            "NEW_THREAD routine's own created thread must never trigger an infinite loop");
      }
    }
  }

  @Test
  void cloakPrecedenceIsFailSafeThreadOverrideOverRoutineModeOverCompanyDefault() {
    assertTrue(HeliosCloak.isEnabled(false, "off", Boolean.TRUE));
    assertFalse(HeliosCloak.isEnabled(true, "on", Boolean.FALSE));
    assertTrue(HeliosCloak.isEnabled(false, "on", null));
    assertFalse(HeliosCloak.isEnabled(true, "off", null));
    assertTrue(HeliosCloak.isEnabled(true, "inherit", null));
    assertFalse(HeliosCloak.isEnabled(false, null, null));

    assertTrue(ThreadStore.effectiveCloak(false, "off", Boolean.TRUE));
    assertFalse(ThreadStore.effectiveCloak(true, "on", Boolean.FALSE));
    assertTrue(ThreadStore.effectiveCloak(false, "on", null));
    assertFalse(ThreadStore.effectiveCloak(true, "off", null));
    assertTrue(ThreadStore.effectiveCloak(true, "inherit", null));
  }

  private static CapturedEvent findEvent(
      List<CapturedEvent> events, StreamLog.EventType type, String threadId) {
    return events.stream()
        .filter(e -> e.event().type() == type && threadId.equals(e.audience().threadId()))
        .findFirst()
        .orElseThrow();
  }

  private record CapturedEvent(StreamLog.Event event, StreamLog.Audience audience) {}
}
