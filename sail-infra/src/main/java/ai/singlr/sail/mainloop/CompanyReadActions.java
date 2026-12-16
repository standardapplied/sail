/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.store.InboxStore;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Permission-scoped read-only Sail company queries and JSON argument helpers. */
final class CompanyReadActions {

  private CompanyReadActions() {}

  static Map<String, Object> listChannels(
      SailCompanyActions.Stores stores, SailCompanyActions.Scope scope) {
    var me = stores.channels().me(scope.actingPersonId()).value();
    var items =
        me.channels().stream()
            .map(
                ch -> {
                  var m = new LinkedHashMap<String, Object>();
                  m.put("id", ch.id());
                  m.put("name", ch.name());
                  m.put("agents_paused", ch.agentsPaused());
                  return (Map<String, Object>) m;
                })
            .toList();
    return ok(Map.of("channels", items));
  }

  static Map<String, Object> listThreads(
      SailCompanyActions.Stores stores, SailCompanyActions.Scope scope, Map<String, Object> args) {
    var channelId = stringArg(args, "channel_id", scope.channelId());
    var page = stores.threads().threads(scope.actingPersonId(), channelId, null, 50).value();
    var items =
        page.threads().stream()
            .map(
                t -> {
                  var link = stores.hierarchy().linkOf(t.id()).orElse(null);
                  var m = new LinkedHashMap<String, Object>();
                  m.put("id", t.id());
                  m.put("channel_id", t.channelId());
                  m.put("title", t.title());
                  m.put("parent_thread_id", link == null ? null : link.parentThreadId());
                  m.put("spawn_depth", link == null ? 0 : link.spawnDepth());
                  m.put("last_text", t.last() == null ? "" : t.last().text());
                  return (Map<String, Object>) m;
                })
            .toList();
    return ok(Map.of("channel_id", channelId, "threads", items));
  }

  static Map<String, Object> readThread(
      SailCompanyActions.Stores stores, SailCompanyActions.Scope scope, Map<String, Object> args) {
    var threadId = requireString(args, "thread_id");
    var limit = intArg(args, "limit", 25);
    var page = stores.messages().messages(scope.actingPersonId(), threadId, null, limit).value();
    var items =
        page.messages().stream()
            .map(
                msg -> {
                  var m = new LinkedHashMap<String, Object>();
                  m.put("seq", msg.seq());
                  m.put("author_id", msg.authorId());
                  m.put("kind", msg.kind().wire());
                  m.put("text", msg.text() == null ? "" : msg.text());
                  return (Map<String, Object>) m;
                })
            .toList();
    return ok(Map.of("thread_id", threadId, "messages", items));
  }

  static Map<String, Object> listTasks(
      SailCompanyActions.Stores stores, SailCompanyActions.Scope scope, Map<String, Object> args) {
    var mine = boolArg(args, "mine", false);
    var stageFilter = stringArg(args, "stage", null);
    var page = stores.taskBoard().tasks(scope.actingPersonId(), null, 50, mine).value();
    var items =
        page.cards().stream()
            .filter(
                card ->
                    stageFilter == null
                        || card.thread().task().stage().wire().equalsIgnoreCase(stageFilter))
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
                  return (Map<String, Object>) m;
                })
            .toList();
    return ok(Map.of("tasks", items));
  }

  static Map<String, Object> listInbox(
      SailCompanyActions.Stores stores, SailCompanyActions.Scope scope, Map<String, Object> args) {
    var state = stringArg(args, "state", "active");
    var filter = "done".equalsIgnoreCase(state) ? InboxStore.Filter.DONE : InboxStore.Filter.ACTIVE;
    var page = stores.inbox().page(scope.actingPersonId(), filter, null, 50).value();
    var items =
        page.items().stream()
            .map(
                item -> {
                  var m = new LinkedHashMap<String, Object>();
                  m.put("id", item.id());
                  m.put("kind", item.kind().wire());
                  m.put("thread_id", item.threadId());
                  m.put("message_seq", item.message() == null ? null : item.message().seq());
                  m.put("text", item.text());
                  m.put("open", item.open());
                  return (Map<String, Object>) m;
                })
            .toList();
    return ok(Map.of("open_count", page.open(), "items", items));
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
    return raw == null ? fallback : String.valueOf(raw);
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
      return list.stream().map(String::valueOf).toList();
    }
    return List.of();
  }
}
