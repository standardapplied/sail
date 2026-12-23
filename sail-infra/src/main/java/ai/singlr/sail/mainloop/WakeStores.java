/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import ai.singlr.sail.store.WakeStore;
import ai.singlr.sail.traces.ColdTraceStore;
import java.time.InstantSource;
import java.util.Objects;

/** Store bundle wired into {@link WakeWorker}. */
public record WakeStores(
    WakeStore wakes,
    RoutineStore routines,
    RoutineTriggerStore triggers,
    ThreadStore threads,
    TurnStore turns,
    ChatStore chats,
    DatabaseCatalog catalog,
    ColdTraceStore traces,
    InboxStore inbox,
    InstantSource clock) {

  public WakeStores(
      WakeStore wakes,
      RoutineStore routines,
      ThreadStore threads,
      TurnStore turns,
      ChatStore chats,
      DatabaseCatalog catalog,
      ColdTraceStore traces,
      InboxStore inbox,
      InstantSource clock) {
    this(wakes, routines, null, threads, turns, chats, catalog, traces, inbox, clock);
  }

  public WakeStores {
    Objects.requireNonNull(wakes, "wakes");
    Objects.requireNonNull(threads, "threads");
    Objects.requireNonNull(turns, "turns");
    Objects.requireNonNull(chats, "chats");
    Objects.requireNonNull(catalog, "catalog");
    Objects.requireNonNull(clock, "clock");
  }

  static WakeStores open(
      Sqlite db,
      StreamLog streamLog,
      WakeStore wakes,
      RoutineStore routines,
      CompanyStores companyStores,
      ColdTraceStore traces,
      InstantSource clock) {
    return new WakeStores(
        wakes,
        routines,
        new RoutineTriggerStore(db, clock),
        companyStores.threads(),
        new TurnStore(db, streamLog),
        new ChatStore(db),
        new DatabaseCatalog(db),
        traces,
        companyStores.inbox(),
        clock);
  }
}
