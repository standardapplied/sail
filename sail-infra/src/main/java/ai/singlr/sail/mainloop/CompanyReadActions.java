/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.Task;
import ai.singlr.sail.store.ThreadStore;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * Permission-scoped read-only Sail company queries and JSON argument helpers. Every read executes
 * under {@link CompanyActionScope#actingPersonId()} against the real Sail stores, failing closed on
 * restricted channels and restricted threads.
 */
final class CompanyReadActions {

  private static final int DEFAULT_THREADS_LIMIT = 50;
  private static final int DEFAULT_MESSAGES_LIMIT = 25;
  private static final int DEFAULT_TASKS_LIMIT = 50;
  private static final int DEFAULT_INBOX_LIMIT = 50;
  private static final int MAX_PAGE_LIMIT = 100;

  private CompanyReadActions() {}

  static Map<String, Object> listChannels(CompanyStores stores, CompanyActionScope scope) {
    var me = stores.channels().me(scope.actingPersonId()).value();
    var items =
        me.channels().stream()
            .filter(ch -> scope.crossChannelAllowed() || scope.channelId().equals(ch.id()))
            .map(
                ch -> {
                  var m = new LinkedHashMap<String, Object>();
                  m.put("id", ch.id());
                  m.put("name", ch.name());
                  m.put("agents_paused", ch.agentsPaused());
                  m.put("unread", ch.unread());
                  m.put("needs_you", ch.needsYou());
                  if (ch.defaultAgent() != null) {
                    m.put("default_agent", ch.defaultAgent());
                  }
                  return (Map<String, Object>) m;
                })
            .toList();
    return ok(Map.of("channels", items));
  }

  static Map<String, Object> listThreads(
      CompanyStores stores, CompanyActionScope scope, Map<String, Object> args) {
    var channelId = stringArg(args, "channel_id", scope.channelId());
    if (!scope.crossChannelAllowed() && !channelId.equals(scope.channelId())) {
      return error("Channel not found or not accessible: " + channelId);
    }
    var limit = clampLimit(intArg(args, "limit", DEFAULT_THREADS_LIMIT));
    ThreadStore.ThreadPage page;
    try {
      page = stores.threads().threads(scope.actingPersonId(), channelId, null, limit).value();
    } catch (MessagingNotFoundException denied) {
      return error("Channel not found or not accessible: " + channelId);
    }
    var items =
        page.threads().stream()
            .map(
                t -> {
                  var m = new LinkedHashMap<String, Object>();
                  m.put("id", t.id());
                  m.put("channel_id", t.channelId());
                  m.put("title", t.title());
                  m.put("visibility", t.visibility().wire());
                  m.put("owner_id", t.ownerId());
                  m.put("agent", t.agent());
                  m.put("done", t.done());
                  m.put("last_seq", t.last() == null ? 0L : t.last().seq());
                  m.put("last_text", t.last() == null ? "" : t.last().text());
                  if (t.task() != null) {
                    m.put("task_stage", t.task().stage().wire());
                  }
                  return (Map<String, Object>) m;
                })
            .toList();
    return ok(Map.of("channel_id", channelId, "threads", items));
  }

  static Map<String, Object> readThread(
      CompanyStores stores, CompanyActionScope scope, Map<String, Object> args) {
    var threadId = requireString(args, "thread_id");
    var limit = clampLimit(intArg(args, "limit", DEFAULT_MESSAGES_LIMIT));
    ThreadStore.Thread thread;
    try {
      thread = stores.threads().thread(scope.actingPersonId(), threadId).value();
    } catch (MessagingNotFoundException denied) {
      return error("Thread not found or not accessible: " + threadId);
    }
    if (!scope.crossChannelAllowed() && !thread.channelId().equals(scope.channelId())) {
      return error("Thread not found or not accessible: " + threadId);
    }
    var page = stores.messages().messages(scope.actingPersonId(), threadId, null, limit).value();
    var items =
        page.messages().reversed().stream()
            .map(
                msg -> {
                  var m = new LinkedHashMap<String, Object>();
                  m.put("seq", msg.seq());
                  m.put("author_id", msg.authorId());
                  m.put("kind", msg.kind().wire());
                  m.put("text", msg.text() == null ? "" : msg.text());
                  m.put("at", msg.at().toString());
                  if (!msg.mentions().isEmpty()) {
                    m.put("mentions", msg.mentions());
                  }
                  return (Map<String, Object>) m;
                })
            .toList();
    var data = new LinkedHashMap<String, Object>();
    data.put("thread_id", thread.id());
    data.put("channel_id", thread.channelId());
    data.put("title", thread.title());
    data.put("visibility", thread.visibility().wire());
    data.put("owner_id", thread.ownerId());
    data.put("agent", thread.agent());
    data.put("done", thread.done());
    if (thread.task() != null) {
      var task = new LinkedHashMap<String, Object>();
      task.put("stage", thread.task().stage().wire());
      task.put("accountable", thread.task().accountable());
      task.put("needs", thread.task().needs());
      data.put("task", task);
    }
    data.put("messages", items);
    return ok(data);
  }

  static Map<String, Object> listTasks(
      CompanyStores stores, CompanyActionScope scope, Map<String, Object> args) {
    var mine = boolArg(args, "mine", false);
    var stageRaw = stringArg(args, "stage", null);
    var stageFilter =
        stageRaw == null
            ? null
            : Task.Stage.of(stageRaw.toLowerCase(Locale.ROOT))
                .orElseThrow(() -> new IllegalArgumentException("Unknown stage: " + stageRaw));
    var limit = clampLimit(intArg(args, "limit", DEFAULT_TASKS_LIMIT));
    var page =
        scope.crossChannelAllowed()
            ? stores.taskBoard().tasks(scope.actingPersonId(), null, limit, mine).value()
            : stores
                .taskBoard()
                .channelTasks(scope.actingPersonId(), scope.channelId(), limit, mine)
                .value();
    var items =
        page.cards().stream()
            .filter(card -> stageFilter == null || card.thread().task().stage() == stageFilter)
            .map(
                card -> {
                  var t = card.thread();
                  var k = t.task();
                  var m = new LinkedHashMap<String, Object>();
                  m.put("thread_id", t.id());
                  m.put("channel_id", t.channelId());
                  m.put("title", t.title());
                  m.put("stage", k.stage().wire());
                  m.put("accountable", k.accountable());
                  m.put("claimant", k.claimant());
                  m.put("needs", k.needs());
                  return (Map<String, Object>) m;
                })
            .toList();
    return ok(Map.of("tasks", items));
  }

  static Map<String, Object> listInbox(
      CompanyStores stores, CompanyActionScope scope, Map<String, Object> args) {
    if (!scope.personalConnectorsAllowed()) {
      return error("Inbox is only accessible on owner-driven turns.");
    }
    var state = stringArg(args, "state", "active").toLowerCase(Locale.ROOT);
    var filter =
        switch (state) {
          case "active" -> InboxStore.Filter.ACTIVE;
          case "done" -> InboxStore.Filter.DONE;
          default ->
              throw new IllegalArgumentException(
                  "Unknown inbox state: " + state + " (expected 'active' or 'done')");
        };
    var limit = clampLimit(intArg(args, "limit", DEFAULT_INBOX_LIMIT));
    var page =
        scope.crossChannelAllowed()
            ? stores.inbox().page(scope.actingPersonId(), filter, null, limit).value()
            : stores
                .inbox()
                .pageInChannel(scope.actingPersonId(), scope.channelId(), filter, limit)
                .value();
    var items =
        page.items().stream()
            .map(
                item -> {
                  var m = new LinkedHashMap<String, Object>();
                  m.put("id", item.id());
                  m.put("kind", item.kind().wire());
                  m.put("thread_id", item.threadId());
                  m.put("channel_id", item.channelId());
                  m.put("message_seq", item.message() == null ? null : item.message().seq());
                  m.put("text", item.text());
                  m.put("open", item.open());
                  return (Map<String, Object>) m;
                })
            .toList();
    var data = new LinkedHashMap<String, Object>();
    data.put("open_count", page.open());
    data.put("needs_you_count", page.needsYou());
    data.put("items", items);
    return ok(data);
  }

  static boolean isChannelMember(CompanyStores stores, String actingPersonId, String channelId) {
    try {
      stores.channels().members(actingPersonId, channelId);
      return true;
    } catch (MessagingNotFoundException | IllegalArgumentException denied) {
      return false;
    }
  }

  static Map<String, Object> ok(Map<String, Object> data) {
    var m = new LinkedHashMap<String, Object>();
    m.put("ok", true);
    m.put("status", "ok");
    m.put("data", data);
    return m;
  }

  static Map<String, Object> error(String message) {
    var m = new LinkedHashMap<String, Object>();
    m.put("ok", false);
    m.put("status", "error");
    m.put("error", message);
    return m;
  }

  static String requireString(Map<String, Object> args, String key) {
    var v = stringArg(args, key, null);
    if (v == null || v.isBlank()) {
      throw new IllegalArgumentException("Missing required argument: " + key);
    }
    return v;
  }

  static String stringArg(Map<String, Object> args, String key, String fallback) {
    var raw = args.get(key);
    if (raw == null) {
      return fallback;
    }
    var value = String.valueOf(raw);
    return value.isBlank() ? fallback : value;
  }

  static int intArg(Map<String, Object> args, String key, int fallback) {
    var raw = args.get(key);
    if (raw instanceof Number n) {
      return n.intValue();
    }
    return raw == null ? fallback : Integer.parseInt(String.valueOf(raw));
  }

  static boolean boolArg(Map<String, Object> args, String key, boolean fallback) {
    var raw = args.get(key);
    if (raw instanceof Boolean b) {
      return b;
    }
    return raw == null ? fallback : Boolean.parseBoolean(String.valueOf(raw));
  }

  static List<String> listStringArg(Map<String, Object> args, String key) {
    var raw = args.get(key);
    if (raw instanceof List<?> list) {
      return list.stream()
          .filter(v -> v != null && !String.valueOf(v).isBlank())
          .map(String::valueOf)
          .toList();
    }
    return List.of();
  }

  private static int clampLimit(int limit) {
    if (limit < 1) {
      return 1;
    }
    return Math.min(limit, MAX_PAGE_LIMIT);
  }
}
