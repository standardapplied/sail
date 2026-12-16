/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.store.AskStore;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.Task;
import ai.singlr.sail.store.TaskBoard;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Consumer;

/**
 * Host-side permission-scoped Sail Company Actions backed by real Sail stores. Bound per run to an
 * immutable {@link Scope} on the Sail host so zero auth tokens ever enter the sandbox.
 */
public final class SailCompanyActions {

  public static final int DEFAULT_MAX_SPAWNS_PER_RUN = 5;

  /** Immutable host-bound identity and policy scope for one agent turn/container. */
  public record Scope(
      String threadId,
      String channelId,
      String actingPersonId,
      String agentSlug,
      String chatSessionId,
      RuntimeKind.ApprovalPolicy approvalPolicy,
      int spawnDepth,
      int maxSpawnsPerRun) {}

  /** Metadata of a child thread spawned during this run. */
  public record SpawnedChild(
      String threadId, String channelId, String title, String prompt, int depth) {}

  /** Recorded pending Inbox approval created when an outbound action is gated. */
  public record PendingApproval(
      String requestId, long askSeq, String action, String summary, Map<String, Object> args) {}

  /** Real Sail store bundle shared across runs. */
  public record Stores(
      ChannelStore channels,
      ThreadStore threads,
      ThreadMessages messages,
      TaskStore tasks,
      TaskBoard taskBoard,
      InboxStore inbox,
      AskStore asks,
      ThreadHierarchy hierarchy,
      InstantSource clock) {}

  private final Stores stores;
  private final Scope scope;
  private final Set<String> ownedThreads = ConcurrentHashMap.newKeySet();
  private final Set<String> approvedKeys;
  private final List<SpawnedChild> spawnedChildren = new ArrayList<>();
  private final AtomicInteger spawnCount = new AtomicInteger();
  private final AtomicReference<PendingApproval> pendingApproval = new AtomicReference<>();
  private final Consumer<SpawnedChild> onChildSpawned;

  public SailCompanyActions(
      Stores stores, Scope scope, Set<String> approvedKeys, Consumer<SpawnedChild> onChildSpawned) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.scope = Objects.requireNonNull(scope, "scope");
    this.approvedKeys = approvedKeys == null ? Set.of() : approvedKeys;
    this.onChildSpawned = onChildSpawned == null ? ignored -> {} : onChildSpawned;
    this.ownedThreads.add(scope.threadId());
  }

  public Scope scope() {
    return scope;
  }

  public PendingApproval pendingApproval() {
    return pendingApproval.get();
  }

  public List<SpawnedChild> spawnedChildren() {
    synchronized (spawnedChildren) {
      return List.copyOf(spawnedChildren);
    }
  }

  /** Dispatches a single company action and returns a structured JSON-ready response map. */
  public Map<String, Object> execute(String action, Map<String, Object> args) {
    var safeArgs = args == null ? Map.<String, Object>of() : args;
    try {
      return switch (action) {
        case "list_channels" -> CompanyReadActions.listChannels(stores, scope);
        case "list_threads" -> CompanyReadActions.listThreads(stores, scope, safeArgs);
        case "read_thread" -> CompanyReadActions.readThread(stores, scope, safeArgs);
        case "list_tasks" -> CompanyReadActions.listTasks(stores, scope, safeArgs);
        case "list_inbox" -> CompanyReadActions.listInbox(stores, scope, safeArgs);
        case "spawn_thread" -> spawnThread(safeArgs);
        case "post_message" -> postMessage(safeArgs);
        case "upsert_task" -> upsertTask(safeArgs);
        case "ask_human" -> askHuman(safeArgs);
        default -> CompanyReadActions.error("Unknown company action: " + action);
      };
    } catch (Exception e) {
      return CompanyReadActions.error(
          e.getMessage() == null ? e.getClass().getSimpleName() : e.getMessage());
    }
  }

  private Map<String, Object> spawnThread(Map<String, Object> args) {
    if (scope.spawnDepth() >= ThreadHierarchy.MAX_SPAWN_DEPTH) {
      return CompanyReadActions.error(
          "Maximum spawn depth ("
              + ThreadHierarchy.MAX_SPAWN_DEPTH
              + ") reached; cannot spawn deeper.");
    }
    var current = spawnCount.incrementAndGet();
    if (current > scope.maxSpawnsPerRun()) {
      spawnCount.decrementAndGet();
      return CompanyReadActions.error(
          "Per-run spawn cap (" + scope.maxSpawnsPerRun() + ") reached.");
    }
    var channelId = CompanyReadActions.stringArg(args, "channel_id", scope.channelId());
    var title = CompanyReadActions.requireString(args, "title");
    var prompt = CompanyReadActions.requireString(args, "prompt");
    var crossChannel = !channelId.equals(scope.channelId());
    if (needsSpawnApproval(crossChannel)) {
      var approvalKey = approvalKey("spawn_thread", channelId + ":" + title);
      if (!approvedKeys.contains(approvalKey)) {
        spawnCount.decrementAndGet();
        return gateWithInboxApproval(
            approvalKey,
            "spawn_thread",
            "Approve spawning child thread '" + title + "' in channel " + channelId + "?",
            args);
      }
    }
    var created =
        stores
            .threads()
            .createThread(
                scope.actingPersonId(),
                channelId,
                "spawn-" + Ids.newId(),
                title,
                prompt,
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    var link = stores.hierarchy().linkChild(created.id(), scope.threadId());
    ownedThreads.add(created.id());
    var spawned = new SpawnedChild(created.id(), channelId, title, prompt, link.spawnDepth());
    synchronized (spawnedChildren) {
      spawnedChildren.add(spawned);
    }
    onChildSpawned.accept(spawned);
    return CompanyReadActions.ok(
        Map.of(
            "thread_id", created.id(),
            "parent_thread_id", scope.threadId(),
            "spawn_depth", link.spawnDepth(),
            "channel_id", channelId,
            "title", title));
  }

  private Map<String, Object> postMessage(Map<String, Object> args) {
    var targetThreadId = CompanyReadActions.requireString(args, "thread_id");
    var text = CompanyReadActions.requireString(args, "text");
    var isOutbound = !ownedThreads.contains(targetThreadId);
    if (needsPostApproval(isOutbound)) {
      var approvalKey = approvalKey("post_message", targetThreadId);
      if (!approvedKeys.contains(approvalKey)) {
        var snippet = text.length() <= 100 ? text : text.substring(0, 100) + "...";
        return gateWithInboxApproval(
            approvalKey,
            "post_message",
            "Approve outbound post to thread " + targetThreadId + ": " + snippet,
            args);
      }
    }
    var posted =
        stores
            .messages()
            .postMessage(
                scope.actingPersonId(),
                targetThreadId,
                "agent-post-" + Ids.newId(),
                text,
                ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
                List.of())
            .value();
    return CompanyReadActions.ok(
        Map.of("thread_id", targetThreadId, "seq", posted.seq(), "posted", true));
  }

  private Map<String, Object> upsertTask(Map<String, Object> args) {
    var threadId = CompanyReadActions.stringArg(args, "thread_id", scope.threadId());
    var stageRaw = CompanyReadActions.stringArg(args, "stage", null);
    var stage =
        stageRaw == null
            ? null
            : Task.Stage.of(stageRaw.toLowerCase(Locale.ROOT))
                .orElseThrow(() -> new IllegalArgumentException("Unknown stage: " + stageRaw));
    var accountable = CompanyReadActions.stringArg(args, "accountable", null);
    var needs = CompanyReadActions.stringArg(args, "needs", null);
    var change = new TaskStore.Change(stage, accountable, needs, null, null, null);
    var updated = stores.tasks().put(scope.actingPersonId(), threadId, change).value();
    return CompanyReadActions.ok(
        Map.of("thread_id", updated.id(), "stage", updated.task().stage().wire()));
  }

  private Map<String, Object> askHuman(Map<String, Object> args) {
    var question = CompanyReadActions.requireString(args, "question");
    var options = CompanyReadActions.listStringArg(args, "options");
    if (options.isEmpty()) {
      options = List.of("allow", "deny");
    }
    var requestId = "ask-" + Ids.newId();
    var msg =
        stores
            .asks()
            .asked(
                scope.chatSessionId(),
                requestId,
                question,
                options,
                Map.of("type", "ask_human", "id", requestId, "summary", question),
                stores.clock().instant())
            .orElseThrow(() -> new IllegalStateException("No open turn for ask_human"));
    var pending = new PendingApproval(requestId, msg.seq(), "ask_human", question, args);
    pendingApproval.set(pending);
    return approvalRequiredResponse(pending);
  }

  private Map<String, Object> gateWithInboxApproval(
      String requestId, String action, String summary, Map<String, Object> args) {
    var msg =
        stores
            .asks()
            .asked(
                scope.chatSessionId(),
                requestId,
                summary,
                List.of("allow", "deny"),
                Map.of("type", "permission", "id", requestId, "tool", action, "summary", summary),
                stores.clock().instant())
            .orElseThrow(
                () ->
                    new IllegalStateException("No open turn for session " + scope.chatSessionId()));
    var pending = new PendingApproval(requestId, msg.seq(), action, summary, args);
    pendingApproval.set(pending);
    return approvalRequiredResponse(pending);
  }

  private boolean needsSpawnApproval(boolean crossChannel) {
    return switch (scope.approvalPolicy()) {
      case AUTO -> false;
      case ASK_OUTBOUND -> crossChannel;
      case ASK_BLUEPRINT, ASK_ALL -> true;
    };
  }

  private boolean needsPostApproval(boolean isOutbound) {
    return switch (scope.approvalPolicy()) {
      case AUTO -> false;
      case ASK_OUTBOUND, ASK_BLUEPRINT -> isOutbound;
      case ASK_ALL -> true;
    };
  }

  public static String approvalKey(String action, String target) {
    return action + ":" + target;
  }

  private static Map<String, Object> approvalRequiredResponse(PendingApproval pending) {
    var m = new LinkedHashMap<String, Object>();
    m.put("ok", false);
    m.put("status", "approval_required");
    m.put("approval_request_id", pending.requestId());
    m.put("ask_seq", pending.askSeq());
    m.put("summary", pending.summary());
    return m;
  }
}
