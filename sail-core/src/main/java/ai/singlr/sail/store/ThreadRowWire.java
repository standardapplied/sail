/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Wire encoders for N1–N5 optional fields on thread rows ({@code turn}, {@code ask}, {@code
 * routine}, {@code computer}).
 */
final class ThreadRowWire {

  private ThreadRowWire() {}

  static void putTurnAndAsk(Map<String, Object> map, ThreadStore.Thread thread) {
    if (thread.turnOpen()) {
      map.put("turn", turn(thread));
    }
    if (thread.ask() != null) {
      map.put("ask", ask(thread.ask()));
    }
    var last = new LinkedHashMap<String, Object>();
    last.put("seq", thread.last().seq());
    last.put("author", thread.last().authorId());
    last.put("text", thread.last().text());
    last.put("at", DateTimeUtils.format(thread.last().at()));
    map.put("last", last);
  }

  static void putRoutine(Map<String, Object> map, ThreadStore.Thread thread) {
    if (thread.routine() != null) {
      map.put("routine", routine(thread.routine()));
    }
  }

  static Map<String, Object> turn(ThreadStore.Thread thread) {
    var map = new LinkedHashMap<String, Object>();
    map.put("turn_id", thread.id() + "." + thread.turn());
    map.put("agent", thread.turnAgent());
    map.put("since", DateTimeUtils.format(thread.turnSince()));
    if (thread.turnDoing() != null && !thread.turnDoing().isBlank()) {
      map.put("doing", thread.turnDoing());
    }
    return map;
  }

  static Map<String, Object> ask(ThreadStore.OpenAsk ask) {
    var map = new LinkedHashMap<String, Object>();
    map.put("message", ask.message().format());
    map.put("to", ask.to());
    if (ask.by() != null && !ask.by().isBlank()) {
      map.put("by", ask.by());
    }
    if (ask.summary() != null && !ask.summary().isBlank()) {
      map.put("summary", ask.summary());
    }
    return map;
  }

  static Map<String, Object> routine(ThreadStore.RoutineRef routine) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", routine.id());
    map.put("slug", routine.slug());
    map.put("name", routine.name());
    if (routine.lastRunStatus() != null
        && !routine.lastRunStatus().isBlank()
        && routine.lastRunAt() != null) {
      var run = new LinkedHashMap<String, Object>();
      run.put("status", routine.lastRunStatus());
      run.put("at", DateTimeUtils.format(routine.lastRunAt()));
      map.put("last_run", run);
    }
    if (routine.nextRunAt() != null) {
      map.put("next_run_at", DateTimeUtils.format(routine.nextRunAt()));
    }
    if (routine.quietBeforeCount() > 0 && routine.quietBeforeSince() != null) {
      var quiet = new LinkedHashMap<String, Object>();
      quiet.put("count", routine.quietBeforeCount());
      quiet.put("since", DateTimeUtils.format(routine.quietBeforeSince()));
      map.put("quiet_before", quiet);
    }
    return map;
  }

  /** Attaches O2–O5 optional member metadata (status, pause, desk, schedule, working, presence). */
  static void putMemberMeta(Map<String, Object> map, ChannelStore.Member member) {
    if (member.kind() == ChannelStore.MemberKind.PERSON) {
      if (!member.left() && member.lastActiveAt() != null) {
        map.put("last_active_at", member.lastActiveAt());
      }
      return;
    }
    if (member.kind() == ChannelStore.MemberKind.COMPANY_AGENT) {
      if (member.status() != null && !member.status().isBlank()) {
        map.put("status", member.status());
      }
      if (member.pausedReason() != null && !member.pausedReason().isBlank()) {
        map.put("paused_reason", member.pausedReason());
      }
      if (member.consecutiveFailures() > 0) {
        map.put("consecutive_failures", member.consecutiveFailures());
      }
      if (member.threadId() != null && !member.threadId().isBlank()) {
        map.put("thread_id", member.threadId());
      }
      if (member.nextRunAt() != null && !member.nextRunAt().isBlank()) {
        map.put("next_run_at", member.nextRunAt());
      }
    }
    if (member.workingThreads() > 0) {
      map.put("working_threads", member.workingThreads());
    }
  }

  static void putComputerChangedFiles(Map<String, Object> map, ThreadStore.Computer computer) {
    if (computer.changedFiles() > 0) {
      map.put("changed_files", computer.changedFiles());
    }
  }

  static void putMessageRefs(Map<String, Object> map, ThreadMessages.Message message) {
    if (!message.refs().isEmpty()) {
      map.put("refs", MessageRefs.toWire(message.refs()));
    }
  }
}
