/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * The one encoding of each messaging object: what an HTTP answer and a {@link StreamLog} event both
 * tell of a channel, a member, a candidate, a thread and a message.
 */
public final class MessagingObjects {

  /** Relative URL path where the company logo PNG is served. */
  public static final String SERVER_LOGO_URL = "/v1/server/logo";

  private MessagingObjects() {}

  public static Map<String, Object> serverObject(
      String serverId, String serverName, String logoEtag) {
    return serverObject(serverId, serverName, logoEtag, false, false, 0L);
  }

  public static Map<String, Object> serverObject(
      String serverId, String serverName, String logoEtag, boolean cloakDefault, boolean rlOptIn) {
    return serverObject(serverId, serverName, logoEtag, cloakDefault, rlOptIn, 0L);
  }

  public static Map<String, Object> serverObject(
      String serverId,
      String serverName,
      String logoEtag,
      boolean cloakDefault,
      boolean rlOptIn,
      long dailyBudgetCents) {
    return serverObject(
        serverId, serverName, logoEtag, cloakDefault, rlOptIn, dailyBudgetCents, false, 0L);
  }

  public static Map<String, Object> serverObject(
      String serverId,
      String serverName,
      String logoEtag,
      boolean cloakDefault,
      boolean rlOptIn,
      long dailyBudgetCents,
      boolean agentsPaused,
      long dailySpentCents) {
    var server = new LinkedHashMap<String, Object>();
    server.put("id", serverId);
    if (serverName != null) {
      server.put("name", serverName);
    }
    if (logoEtag != null) {
      var logo = new LinkedHashMap<String, Object>();
      logo.put("url", SERVER_LOGO_URL);
      logo.put("etag", logoEtag);
      server.put("logo", logo);
    }
    if (cloakDefault) {
      server.put("cloak_default", true);
    }
    if (rlOptIn) {
      server.put("rl_opt_in", true);
    }
    if (dailyBudgetCents > 0L) {
      server.put("daily_budget_cents", dailyBudgetCents);
    }
    if (dailySpentCents > 0L) {
      server.put("daily_spent_cents", dailySpentCents);
    }
    if (agentsPaused) {
      server.put("agents_paused", true);
    }
    return server;
  }

  public static Map<String, Object> channelObject(ChannelStore.Channel channel) {
    var map = sharedChannelObject(channel);
    map.put("unread", channel.unread());
    map.put("needs_you", channel.needsYou());
    map.put("notifications", channel.notifications().wire());
    map.put("pinned", channel.pinned());
    return map;
  }

  /**
   * Shared channel representation for broadcast events such as {@code channel.changed}: omits
   * per-person {@code unread} and omits {@code default_agent} when null.
   */
  public static Map<String, Object> sharedChannelObject(ChannelStore.Channel channel) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", channel.id());
    map.put("name", channel.name());
    map.put("agents_paused", channel.agentsPaused());
    if (channel.defaultAgent() != null) {
      map.put("default_agent", channel.defaultAgent());
    }
    return map;
  }

  /**
   * What the person who read a channel is told, in the answer and in their {@code channel.changed}:
   * {@code channel} with {@code read_up_to}, the position everything they see in it is read up to.
   */
  public static Map<String, Object> channelReadObject(ChannelStore.Channel channel, long upTo) {
    var map = channelObject(channel);
    map.put("read_up_to", upTo);
    return map;
  }

  public static Map<String, Object> memberObject(ChannelStore.Member member) {
    var map = new LinkedHashMap<String, Object>();
    map.put("channel_id", member.channelId());
    map.put("kind", member.kind().wire());
    map.put("id", member.id());
    map.put("name", member.name());
    if (member.handle() != null) {
      map.put("handle", member.handle());
    }
    if (member.kind() == ChannelStore.MemberKind.AGENT) {
      map.put("harness", member.id());
      map.put("asks_first", ChannelAgents.asksFirst(member.id()));
    } else if (member.kind() == ChannelStore.MemberKind.COMPANY_AGENT) {
      if (member.harness() != null) {
        map.put("harness", member.harness());
      }
      map.put("asks_first", true);
    }
    map.put("left", member.left());
    return map;
  }

  public static Map<String, Object> candidateObject(ChannelCandidates.Candidate candidate) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", candidate.id());
    map.put("name", candidate.name());
    map.put("handle", candidate.handle());
    return map;
  }

  public static Map<String, Object> personNameObject(TaskBoard.PersonName person) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", person.id());
    map.put("name", person.name());
    return map;
  }

  /** Attaches resolved {@code people: [{ id, name }]} to a {@code task.changed} event payload. */
  public static Map<String, Object> withPeople(
      Map<String, Object> object, List<TaskBoard.PersonName> people) {
    object.put("people", people.stream().map(MessagingObjects::personNameObject).toList());
    return object;
  }

  public static Map<String, Object> companyPersonObject(FdeStore.CompanyPerson person) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", person.id());
    map.put("name", person.name());
    map.put("handle", person.handle());
    map.put("role", person.role());
    map.put("passkeys", person.passkeys());
    return map;
  }

  public static Map<String, Object> personChangedObject(
      String id, String name, String handle, String role, boolean active) {
    var person = new LinkedHashMap<String, Object>();
    person.put("id", id);
    person.put("name", name);
    person.put("handle", handle);
    person.put("role", role);
    person.put("active", active);
    var map = new LinkedHashMap<String, Object>();
    map.put("person", person);
    return map;
  }

  public static Map<String, Object> companyAgentObject(ChannelStore.CompanyAgent agent) {
    return companyAgentObject(agent, null);
  }

  public static Map<String, Object> companyAgentObject(
      ChannelStore.CompanyAgent agent, AgentAuthStore.Status auth) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", agent.id());
    map.put("name", agent.name());
    map.put("harness", agent.harness());
    map.put("asks_first", agent.asksFirst());
    map.put("channels", agent.channels());
    if (auth != null) {
      map.put("signed_in", auth.signedIn());
      if (Boolean.TRUE.equals(auth.signedIn()) && auth.authSource() != null) {
        map.put("auth_source", auth.authSource().wire());
      }
    }
    return map;
  }

  public static Map<String, Object> threadObject(
      ThreadStore.Thread thread, boolean includeLastReadSeq) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", thread.id());
    if (thread.clientId() != null) {
      map.put("client_id", thread.clientId());
    }
    map.put("channel_id", thread.channelId());
    map.put("title", thread.title());
    map.put("visibility", thread.visibility().wire());
    map.put("owner", thread.ownerId());
    map.put("participants", thread.participants());
    map.put("direct", thread.direct().wire());
    if (thread.crossChannelScope()) {
      map.put("cross_channel_scope", true);
    }
    if (thread.agent() != null) {
      map.put("agent", agentObject(thread.agent(), thread.ownerId(), thread.direct()));
    }
    if (!thread.agents().isEmpty()) {
      map.put(
          "agents",
          thread.agents().stream()
              .map(agent -> agentObject(agent, thread.ownerId(), thread.direct()))
              .toList());
    }
    if (thread.turnOpen()) {
      var turn = new LinkedHashMap<String, Object>();
      turn.put("turn_id", thread.id() + "." + thread.turn());
      turn.put("agent", thread.turnAgent());
      turn.put("since", DateTimeUtils.format(thread.turnSince()));
      map.put("turn", turn);
    }
    if (thread.ask() != null) {
      var ask = new LinkedHashMap<String, Object>();
      ask.put("message", thread.ask().message().format());
      ask.put("to", thread.ask().to());
      map.put("ask", ask);
    }
    var last = new LinkedHashMap<String, Object>();
    last.put("seq", thread.last().seq());
    last.put("author", thread.last().authorId());
    last.put("text", thread.last().text());
    last.put("at", DateTimeUtils.format(thread.last().at()));
    map.put("last", last);
    map.put("activity", thread.activity());
    if (includeLastReadSeq) {
      map.put("last_read_seq", thread.lastReadSeq());
      if (thread.done()) {
        map.put("done", true);
      }
    }
    if (thread.task() != null) {
      map.put("task", taskObject(thread.task()));
    }
    if (thread.parentThreadId() != null) {
      map.put("parent_thread_id", thread.parentThreadId());
    }
    if (thread.spawnDepth() > 0) {
      map.put("spawn_depth", thread.spawnDepth());
    }
    if (thread.cloakOverride() != null) {
      map.put("cloak_override", thread.cloakOverride());
    }
    if (thread.routine() != null) {
      var routine = new LinkedHashMap<String, Object>();
      routine.put("id", thread.routine().id());
      routine.put("slug", thread.routine().slug());
      routine.put("name", thread.routine().name());
      map.put("routine", routine);
    }
    map.put("computer", computerObject(thread.computer()));
    map.put("created_at", DateTimeUtils.format(thread.createdAt()));
    return map;
  }

  /** Attaches non-zero {@code children_count} and {@code children_running} to a thread object. */
  public static Map<String, Object> withChildCounts(
      Map<String, Object> thread, ThreadQueue.ChildCounts counts) {
    if (counts != null) {
      if (counts.count() > 0) {
        thread.put("children_count", counts.count());
      }
      if (counts.running() > 0) {
        thread.put("children_running", counts.running());
      }
    }
    return thread;
  }

  /** Attaches non-empty {@code queue} entries to a thread object (omitted when empty). */
  public static Map<String, Object> withQueue(
      Map<String, Object> thread, List<ThreadQueue.Entry> queue) {
    if (queue != null && !queue.isEmpty()) {
      thread.put(
          "queue",
          queue.stream()
              .map(
                  entry -> {
                    var item = new LinkedHashMap<String, Object>();
                    item.put("agent", entry.agent());
                    item.put("message", entry.message());
                    item.put("author", entry.author());
                    item.put("text_preview", entry.textPreview());
                    item.put("at", DateTimeUtils.format(entry.at()));
                    return item;
                  })
              .toList());
    }
    return thread;
  }

  /**
   * The caller's view of {@code thread}'s state ({@code needs_you}, {@code waiting}, {@code
   * paused}, {@code working}, {@code done}, or {@code quiet}), matching the client's precedence: an
   * open ask before a task's wait, a wait before a paused channel's agent, a pause before an open
   * turn, and an open turn before a done task.
   */
  public static String threadState(
      ThreadStore.Thread thread, String personId, boolean channelAgentsPaused) {
    var waitsOn =
        thread.ask() != null
            ? thread.ask().to()
            : thread.task() != null ? thread.task().needs() : null;
    if (waitsOn != null) {
      return waitsOn.equals(personId) ? "needs_you" : "waiting";
    }
    if (channelAgentsPaused && thread.agent() != null) {
      return "paused";
    }
    if (thread.turnOpen()) {
      return "working";
    }
    return thread.task() != null && thread.task().stage() == Task.Stage.DONE ? "done" : "quiet";
  }

  /**
   * A thread's {@code computer}, the same bytes for everyone who reads the thread: {@code none}
   * while it has none (never had one, or it is gone), else a {@code workspace} in its state, since
   * when, the template version it was cloned from when that is known, and the template's current
   * version ({@code template_current}) for a computer of the thread's own while one is known. Never
   * why it failed, nor which workspace it is: those its owner alone is told ({@link
   * #ownComputerObject}).
   */
  public static Map<String, Object> computerObject(ThreadStore.Computer computer) {
    var map = new LinkedHashMap<String, Object>();
    if (computer == null || !computer.present()) {
      map.put("kind", "none");
      map.put("state", "none");
      return map;
    }
    map.put("kind", "workspace");
    map.put("state", computer.state().wire());
    if (computer.templateVersion() != null) {
      map.put("template_version", computer.templateVersion());
    }
    if (computer.templateCurrent() != null) {
      map.put("template_current", computer.templateCurrent());
    }
    if (computer.runnerId() != null) {
      map.put("runner_id", computer.runnerId());
      if (computer.runnerName() != null) {
        map.put("runner_name", computer.runnerName());
      }
      if (computer.runnerKind() != null) {
        map.put("runner_kind", computer.runnerKind());
      }
    }
    map.put("since", DateTimeUtils.format(computer.since()));
    return map;
  }

  /**
   * A thread's computer as its owner is told it: which workspace of which project it is, while it
   * is failed why ({@code reason}, null otherwise), and when its last stop or delete left it
   * unchanged why ({@code ended}, null otherwise).
   */
  public static Map<String, Object> ownComputerObject(
      ThreadStore.Computer computer, String reason, ComputerEnd ended) {
    var map = computerObject(computer);
    map.put("project", computer.project());
    map.put("workspace", computer.workspace());
    if (reason != null) {
      map.put("reason", reason);
    }
    if (ended != null) {
      map.put("ended", Map.of("verb", ended.verb().wire(), "reason", ended.reason()));
    }
    return map;
  }

  public static Map<String, Object> taskObject(Task task) {
    var map = new LinkedHashMap<String, Object>();
    map.put("stage", task.stage().wire());
    map.put("stage_at", DateTimeUtils.format(task.stageAt()));
    map.put("needs", task.needs() == null ? MessagingLimits.TASK_NEEDS_NOBODY : task.needs());
    map.put("accountable", task.accountable());
    if (task.claimant() != null) {
      map.put("claimant", task.claimant());
      map.put("claimed_at", DateTimeUtils.format(task.claimedAt()));
    }
    map.put("waits_for", task.waitsFor());
    if (task.limit() != null) {
      var limit = new LinkedHashMap<String, Object>();
      limit.put("usd", task.limit().cents() / 100.0);
      limit.put("seconds", task.limit().seconds());
      map.put("limit", limit);
    }
    return map;
  }

  /** What the person who read a thread is told, in the answer and in their {@code thread.read}. */
  public static Map<String, Object> threadReadObject(ChannelStore.ThreadRead read) {
    return withChannel(
        threadObject(read.thread(), true), read.thread().channelId(), read.channelUnread());
  }

  /**
   * Single-thread read ({@code GET /v1/threads/{t}}): the thread object, carrying resolved {@code
   * people} whenever the thread holds a task.
   */
  public static Map<String, Object> threadDetailObject(ThreadStore.ThreadDetail detail) {
    var body = threadObject(detail.thread(), true);
    if (detail.thread().task() != null) {
      withPeople(body, detail.people());
    }
    return body;
  }

  /**
   * {@code object}, a thread or a message, with {@code channel: {id, unread}}: whether the channel
   * of the one person it is told to still holds something they have not read, which they cannot
   * work out from the threads they hold.
   */
  public static Map<String, Object> withChannel(
      Map<String, Object> object, String channelId, boolean unread) {
    var channel = new LinkedHashMap<String, Object>();
    channel.put("id", channelId);
    channel.put("unread", unread);
    object.put("channel", channel);
    return object;
  }

  /**
   * An item of a person's inbox. {@code snoozed_until} is present while it is snoozed: an instant,
   * or {@code next_reply} for the next reply in its thread ({@link InboxItem.NextReply}). {@code
   * done_at} is present while it is done.
   */
  public static Map<String, Object> inboxObject(InboxItem item) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", item.id());
    map.put("kind", item.kind().wire());
    map.put("thread_id", item.threadId());
    map.put("channel_id", item.channelId());
    map.put("thread_title", item.threadTitle());
    map.put("unread", item.unread());
    if (item.message() != null) {
      map.put("message", item.message().format());
    }
    map.put("text", item.text());
    if (!item.options().isEmpty()) {
      map.put("options", item.options());
    }
    map.put("at", DateTimeUtils.format(item.at()));
    map.put("state", item.state().wire());
    switch (item.snoozed()) {
      case InboxItem.Until until -> map.put("snoozed_until", DateTimeUtils.format(until.at()));
      case InboxItem.NextReply _ -> map.put("snoozed_until", "next_reply");
      case null -> {}
    }
    if (item.doneAt() != null) {
      map.put("done_at", DateTimeUtils.format(item.doneAt()));
    }
    if (item.detail() != null && !item.detail().isBlank()) {
      map.putAll(YamlUtil.parseJsonLine(item.detail(), MessagingLimits.DETAIL_MAX));
    }
    return map;
  }

  /** What is told of an item gone from a person's inbox: its id. */
  public static Map<String, Object> inboxRemovedObject(String id) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", id);
    return map;
  }

  /**
   * {@code object}, an item of a person's inbox or what is told of one gone, with {@code
   * inbox_open} and {@code inbox_needs_you}: how many of their items are open and how many need
   * them directly, which they cannot work out from the items they hold.
   */
  public static Map<String, Object> withInboxCounts(
      Map<String, Object> object, long open, long needsYou) {
    object.put("inbox_open", open);
    object.put("inbox_needs_you", needsYou);
    return object;
  }

  /**
   * {@code object}, an item of a person's inbox or what is told of one gone, with {@code
   * inbox_open}: how many of their items are open, which they cannot work out from the items they
   * hold.
   */
  public static Map<String, Object> withInboxOpen(Map<String, Object> object, long open) {
    object.put("inbox_open", open);
    return object;
  }

  private static Map<String, Object> agentObject(
      String agentId, String ownerId, ThreadAgents.Direct direct) {
    var agent = new LinkedHashMap<String, Object>();
    agent.put("id", agentId);
    agent.put("for_person", ownerId);
    agent.put("direct", direct.wire());
    agent.put("direct_effective", direct.effective(agentId).wire());
    return agent;
  }

  public static Map<String, Object> messageObject(ThreadMessages.Message message) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", message.id().format());
    if (message.clientId() != null) {
      map.put("client_id", message.clientId());
    }
    map.put("thread_id", message.threadId());
    map.put("seq", message.seq());
    map.put("author", message.authorId());
    map.put("at", DateTimeUtils.format(message.at()));
    map.put("event", message.event());
    map.put("kind", message.kind().wire());
    if (message.turn() != null) {
      map.put("turn_id", message.threadId() + "." + message.turn());
    }
    if (message.kind() != ThreadMessages.MessageKind.STEPS && message.text() != null) {
      map.put("text", message.text());
    }
    if (message.kind() == ThreadMessages.MessageKind.STEPS) {
      var steps = new LinkedHashMap<String, Object>();
      steps.put("count", message.steps());
      steps.put("seconds", message.seconds());
      map.put("steps", steps);
    }
    if (message.detail() != null) {
      map.putAll(YamlUtil.parseJsonLine(message.detail(), MessagingLimits.DETAIL_MAX));
    }
    if (!message.mentions().isEmpty()) {
      map.put("mentions", message.mentions());
    }
    if (Boolean.FALSE.equals(message.directed())) {
      map.put("directed", false);
    }
    return map;
  }
}
