/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.store.AskStore;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.TaskBoard;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.time.InstantSource;
import java.util.Objects;

/** Real Sail store bundle shared across host-side company action scopes. */
public record CompanyStores(
    ChannelStore channels,
    ThreadStore threads,
    ThreadMessages messages,
    TaskStore tasks,
    TaskBoard taskBoard,
    InboxStore inbox,
    AskStore asks,
    InstantSource clock) {

  public CompanyStores {
    Objects.requireNonNull(channels, "channels");
    Objects.requireNonNull(threads, "threads");
    Objects.requireNonNull(messages, "messages");
    Objects.requireNonNull(tasks, "tasks");
    Objects.requireNonNull(taskBoard, "taskBoard");
    Objects.requireNonNull(inbox, "inbox");
    Objects.requireNonNull(asks, "asks");
    Objects.requireNonNull(clock, "clock");
  }
}
