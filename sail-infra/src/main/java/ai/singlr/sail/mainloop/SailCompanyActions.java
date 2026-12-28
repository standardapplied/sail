/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.routine.RoutineGrantStore;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.Task;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Consumer;

/**
 * Host-side policy-gated Sail Company Actions backed by real Sail stores. Bound per turn/container
 * to an immutable {@link CompanyActionScope} on the Sail host so zero auth tokens ever enter the
 * sandbox.
 */
public final class SailCompanyActions {

  private static final int SNIPPET_MAX_CHARS = 100;

  /** Recorded pending Inbox approval or ask created when an action suspends for human input. */
  public record PendingApproval(
      String requestId,
      String approvalKey,
      long askSeq,
      String action,
      String summary,
      Map<String, Object> args) {}

  private final CompanyStores stores;
  private final CompanyActionScope scope;
  private final ThreadSpawner spawner;
  private final Set<String> ownedThreads = ConcurrentHashMap.newKeySet();
  private final Set<String> approvedKeys = ConcurrentHashMap.newKeySet();
  private final ConcurrentHashMap<String, EditedOverride> approvedTextOverrides =
      new ConcurrentHashMap<>();
  private final ConcurrentHashMap<String, String> editedKeyToOriginal = new ConcurrentHashMap<>();
  private final List<ThreadSpawner.SpawnedThread> spawnedChildren = new CopyOnWriteArrayList<>();
  private final List<PendingApproval> pendingApprovals = new CopyOnWriteArrayList<>();
  private final AtomicInteger spawnCount = new AtomicInteger();
  private final AtomicBoolean performedSideEffect = new AtomicBoolean();
  private final Consumer<ThreadSpawner.SpawnedThread> onChildSpawned;
  private volatile String workspaceContainer;

  /** Human-approved {@code edited_text} override paired with its original and edited keys (K3c). */
  public record EditedOverride(String originalKey, String editedKey, String editedText) {}

  public SailCompanyActions(CompanyStores stores, CompanyActionScope scope) {
    this(
        stores,
        scope,
        ThreadSpawner.overThreadStore(stores.threads(), stores.messages()),
        Set.of(),
        List.of(),
        null);
  }

  public SailCompanyActions(
      CompanyStores stores,
      CompanyActionScope scope,
      ThreadSpawner spawner,
      Set<String> approvedKeys,
      Consumer<ThreadSpawner.SpawnedThread> onChildSpawned) {
    this(stores, scope, spawner, approvedKeys, List.of(), onChildSpawned);
  }

  public SailCompanyActions(
      CompanyStores stores,
      CompanyActionScope scope,
      ThreadSpawner spawner,
      Set<String> approvedKeys,
      List<EditedOverride> editedOverrides,
      Consumer<ThreadSpawner.SpawnedThread> onChildSpawned) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.scope = Objects.requireNonNull(scope, "scope");
    this.spawner = Objects.requireNonNull(spawner, "spawner");
    if (approvedKeys != null) {
      this.approvedKeys.addAll(approvedKeys);
    }
    if (editedOverrides != null) {
      for (var override : editedOverrides) {
        if (override != null
            && override.originalKey() != null
            && override.editedKey() != null
            && override.editedText() != null) {
          this.approvedTextOverrides.put(override.originalKey(), override);
          this.editedKeyToOriginal.put(override.editedKey(), override.originalKey());
          this.approvedKeys.add(override.editedKey());
        }
      }
    }
    this.onChildSpawned = onChildSpawned == null ? ignored -> {} : onChildSpawned;
    this.ownedThreads.addAll(scope.allowedOwnedThreadIds());
  }

  public CompanyActionScope scope() {
    return scope;
  }

  /** Associates the active turn's workspace container so host-side file streaming can read it. */
  public SailCompanyActions withWorkspaceContainer(String container) {
    this.workspaceContainer = container;
    return this;
  }

  /** Most recent pending approval/ask recorded in this run, or {@code null} if none. */
  public PendingApproval pendingApproval() {
    return pendingApprovals.isEmpty() ? null : pendingApprovals.getLast();
  }

  /** All pending approvals/asks recorded in this run in creation order. */
  public List<PendingApproval> pendingApprovals() {
    return List.copyOf(pendingApprovals);
  }

  public List<ThreadSpawner.SpawnedThread> spawnedChildren() {
    return List.copyOf(spawnedChildren);
  }

  /** Whether this action scope executed a visible mutating company action or ask in this run. */
  public boolean performedSideEffect() {
    return performedSideEffect.get();
  }

  /** Dispatches a single company action and returns a structured JSON-ready response map. */
  public Map<String, Object> execute(String action, Map<String, Object> args) {
    var safeArgs = args == null ? Map.<String, Object>of() : args;
    try {
      return switch (action == null ? "" : action) {
        case "channels", "list_channels" -> CompanyReadActions.listChannels(stores, scope);
        case "threads", "list_threads" -> CompanyReadActions.listThreads(stores, scope, safeArgs);
        case "thread", "read_thread" -> CompanyReadActions.readThread(stores, scope, safeArgs);
        case "tasks", "list_tasks" -> CompanyReadActions.listTasks(stores, scope, safeArgs);
        case "inbox", "list_inbox" -> CompanyReadActions.listInbox(stores, scope, safeArgs);
        case "connectors", "list_connectors" ->
            CompanyConnectorActions.listConnectors(stores, scope);
        case "connector_call" ->
            CompanyConnectorActions.callConnector(
                stores, scope, this, workspaceContainer, safeArgs);
        case "artifact_publish" ->
            CompanyArtifactActions.publish(stores, scope, this, workspaceContainer, safeArgs);
        case "widget_state" -> CompanyArtifactActions.widgetState(stores, scope, safeArgs);
        case "knowledge_glob" -> CompanyKnowledgeActions.glob(stores, scope, safeArgs);
        case "knowledge_grep" -> CompanyKnowledgeActions.grep(stores, scope, safeArgs);
        case "knowledge_search" -> CompanyKnowledgeActions.search(stores, scope, safeArgs);
        case "knowledge_read" -> CompanyKnowledgeActions.read(stores, scope, safeArgs);
        case "knowledge_write" ->
            CompanyKnowledgeActions.writeOrEdit(stores, scope, this, "knowledge_write", safeArgs);
        case "knowledge_edit" ->
            CompanyKnowledgeActions.writeOrEdit(stores, scope, this, "knowledge_edit", safeArgs);
        case "knowledge_append" -> CompanyKnowledgeActions.append(stores, scope, this, safeArgs);
        case "agent_create" -> CompanyAgentActions.create(stores, scope, this, safeArgs);
        case "spawn_thread" -> spawnThread(safeArgs);
        case "spawn_plan" -> CompanySpawnPlan.execute(stores, scope, this, safeArgs);
        case "post_message" -> postMessage(safeArgs);
        case "task_set", "upsert_task" -> taskSet(safeArgs);
        case "ask", "ask_human" -> askHuman(safeArgs);
        default -> CompanyReadActions.error("Unknown company action: " + action);
      };
    } catch (Exception e) {
      return CompanyReadActions.error(CompanyApprovals.safeErrorMessage(e));
    }
  }

  private Map<String, Object> spawnThread(Map<String, Object> args) {
    if (scope.spawnDepth() >= ThreadSpawner.MAX_SPAWN_DEPTH) {
      return CompanyReadActions.error(
          "Maximum spawn depth ("
              + ThreadSpawner.MAX_SPAWN_DEPTH
              + ") reached; cannot spawn deeper.");
    }
    var channelId = CompanyReadActions.stringArg(args, "channel_id", scope.channelId());
    var title = MessagingLimits.requireTitle(CompanyReadActions.requireString(args, "title"));
    var prompt = MessagingLimits.requireText(CompanyReadActions.requireString(args, "prompt"));
    var requestedAgent = CompanyReadActions.stringArg(args, "agent", null);
    var runtime = CompanyReadActions.stringArg(args, "runtime", null);
    var crossChannel = !channelId.equals(scope.channelId());
    if (crossChannel && !scope.crossChannelAllowed()) {
      return CompanyReadActions.error("Channel not found or not accessible: " + channelId);
    }
    if (!CompanyReadActions.isChannelMember(stores, scope.actingPersonId(), channelId)) {
      return CompanyReadActions.error("Channel not found or not accessible: " + channelId);
    }
    var agent = CompanySpawnPlan.resolveAgent(stores, scope, channelId, requestedAgent);
    if (spawnCount.get() >= scope.maxChildrenPerRun()) {
      return CompanyReadActions.error(
          "Per-run spawn cap (" + scope.maxChildrenPerRun() + ") reached.");
    }
    var canonicalArgs = spawnCanonicalArgs(channelId, title, prompt, agent, runtime);
    if (needsSpawnApproval(crossChannel)) {
      var approvalKey = approvalKey("spawn_thread", canonicalArgs);
      if (!approvedKeys.remove(approvalKey)) {
        var approval =
            CompanyApprovalPayloads.spawnThread(stores, scope, channelId, title, prompt, agent);
        return gateWithInboxApproval(
            approvalKey,
            "spawn_thread",
            "Approve spawning child thread '" + title + "' in channel " + channelId + "?",
            canonicalArgs,
            approval);
      }
    }
    if (!tryReserveSpawnSlots(1)) {
      return CompanyReadActions.error(
          "Per-run spawn cap (" + scope.maxChildrenPerRun() + ") reached.");
    }
    var spawned = invokeSpawner(channelId, title, prompt, agent, runtime);
    ownedThreads.add(spawned.threadId());
    spawnedChildren.add(spawned);
    performedSideEffect.set(true);
    onChildSpawned.accept(spawned);
    return CompanyReadActions.ok(spawnResponseData(spawned));
  }

  Map<String, Object> spawnBatch(List<CompanySpawnPlan.Entry> entries) {
    if (!tryReserveSpawnSlots(entries.size())) {
      return CompanyReadActions.error(
          "Per-run spawn cap (" + scope.maxChildrenPerRun() + ") reached.");
    }
    var results = new ArrayList<Map<String, Object>>(entries.size());
    var spawnedIds = new ArrayList<String>(entries.size());
    var remaining = entries.size();
    try {
      for (var entry : entries) {
        var spawned =
            spawner.spawn(
                entry.channelId(),
                scope.threadId(),
                entry.title(),
                entry.prompt(),
                entry.agent(),
                entry.runtime(),
                scope.actingPersonId());
        remaining--;
        ownedThreads.add(spawned.threadId());
        spawnedChildren.add(spawned);
        spawnedIds.add(spawned.threadId());
        performedSideEffect.set(true);
        onChildSpawned.accept(spawned);
        results.add(spawnResponseData(spawned));
      }
    } catch (Exception failed) {
      if (!spawnedIds.isEmpty()) {
        var err = new LinkedHashMap<String, Object>();
        err.put("ok", false);
        err.put("status", "error");
        err.put("error", CompanyApprovals.safeErrorMessage(failed));
        err.put("spawned_thread_ids", List.copyOf(spawnedIds));
        return err;
      }
      throw failed;
    } finally {
      if (remaining > 0) {
        spawnCount.addAndGet(-remaining);
      }
    }
    return CompanyReadActions.ok(Map.of("threads", results));
  }

  private ThreadSpawner.SpawnedThread invokeSpawner(
      String channelId, String title, String prompt, String agent, String runtime) {
    var committed = false;
    try {
      var spawned =
          spawner.spawn(
              channelId, scope.threadId(), title, prompt, agent, runtime, scope.actingPersonId());
      committed = true;
      return spawned;
    } finally {
      if (!committed) {
        spawnCount.decrementAndGet();
      }
    }
  }

  private Map<String, Object> postMessage(Map<String, Object> args) {
    var targetThreadId = CompanyReadActions.requireString(args, "thread_id");
    var text = MessagingLimits.requireText(CompanyReadActions.requireString(args, "text"));
    var mentions = CompanyReadActions.listStringArg(args, "mentions");
    CompanyApprovals.validateMentions(mentions);
    ThreadStore.Thread targetThread;
    try {
      targetThread = stores.threads().thread(scope.actingPersonId(), targetThreadId).value();
    } catch (MessagingNotFoundException denied) {
      return CompanyReadActions.error("Thread not found or not accessible: " + targetThreadId);
    }
    var isOutbound = !ownedThreads.contains(targetThreadId);
    var isCrossChannel = !targetThread.channelId().equals(scope.channelId());
    var hasStandingGrant =
        isOutbound
            && scope.approvalPolicy() != ApprovalPolicy.ASK_ALL
            && scope.routineId() != null
            && stores.grants() != null
            && stores
                .grants()
                .hasGrant(
                    scope.routineId(),
                    targetThread.channelId(),
                    RoutineGrantStore.ACTION_POST_MESSAGE);
    if (isCrossChannel && !hasStandingGrant && !scope.crossChannelAllowed()) {
      return CompanyReadActions.error("Thread not found or not accessible: " + targetThreadId);
    }
    var canonicalArgs = postCanonicalArgs(targetThreadId, text, mentions);
    var approvalKey = approvalKey("post_message", canonicalArgs);
    var textToPost = text;
    var singleUseAuthorized = false;
    var override = approvedTextOverrides.remove(approvalKey);
    if (override != null) {
      approvedKeys.remove(override.editedKey());
      editedKeyToOriginal.remove(override.editedKey(), override.originalKey());
      textToPost = override.editedText();
      singleUseAuthorized = true;
    } else if (approvedKeys.remove(approvalKey)) {
      var origKey = editedKeyToOriginal.remove(approvalKey);
      if (origKey != null) {
        approvedTextOverrides.remove(origKey);
      }
      singleUseAuthorized = true;
    }
    if (!singleUseAuthorized && !hasStandingGrant && needsThreadMutationApproval(isOutbound)) {
      var snippet = MessagingLimits.truncateChars(text, SNIPPET_MAX_CHARS);
      var targetLabel =
          Strings.isBlank(targetThread.title())
              ? "thread " + targetThreadId
              : "'" + targetThread.title() + "'";
      var approval =
          CompanyApprovalPayloads.postMessage(stores, scope, targetThread, text, mentions);
      return gateWithInboxApproval(
          approvalKey,
          "post_message",
          "Approve outbound post to " + targetLabel + ": " + snippet,
          canonicalArgs,
          approval);
    }
    var posted =
        stores
            .messages()
            .postMessage(
                scope.actingPersonId(),
                targetThreadId,
                "agent-post-" + Ids.newId(),
                textToPost,
                ThreadMessages.ReplyWhen.AFTER_THIS_STEP,
                mentions)
            .value();
    performedSideEffect.set(true);
    return CompanyReadActions.ok(
        Map.of("thread_id", targetThreadId, "seq", posted.seq(), "posted", true));
  }

  private Map<String, Object> taskSet(Map<String, Object> args) {
    var threadId = CompanyReadActions.stringArg(args, "thread_id", scope.threadId());
    var stageRaw = CompanyReadActions.stringArg(args, "stage", null);
    var stage =
        stageRaw == null
            ? null
            : Task.Stage.of(stageRaw.toLowerCase(Locale.ROOT))
                .orElseThrow(() -> new IllegalArgumentException("Unknown stage: " + stageRaw));
    var accountable = CompanyReadActions.stringArg(args, "accountable", null);
    if (accountable != null) {
      MessagingLimits.requirePersonId(accountable, "Accountable");
    }
    var needs = CompanyReadActions.stringArg(args, "needs", null);
    if (needs != null && !MessagingLimits.TASK_NEEDS_NOBODY.equals(needs)) {
      MessagingLimits.requirePersonId(needs, "Needs");
    }
    ThreadStore.Thread targetThread;
    try {
      targetThread = stores.threads().thread(scope.actingPersonId(), threadId).value();
    } catch (MessagingNotFoundException denied) {
      return CompanyReadActions.error("Thread not found or not accessible: " + threadId);
    }
    if (!targetThread.channelId().equals(scope.channelId()) && !scope.crossChannelAllowed()) {
      return CompanyReadActions.error("Thread not found or not accessible: " + threadId);
    }
    var isOutbound = !ownedThreads.contains(threadId);
    if (needsThreadMutationApproval(isOutbound)) {
      var canonicalArgs = new LinkedHashMap<String, Object>();
      canonicalArgs.put("thread_id", threadId);
      canonicalArgs.put("stage", stage == null ? null : stage.wire());
      canonicalArgs.put("accountable", accountable);
      canonicalArgs.put("needs", needs);
      var approvalKey = approvalKey("task_set", canonicalArgs);
      if (!approvedKeys.remove(approvalKey)) {
        var approval = CompanyApprovalPayloads.taskSet(stores, scope, targetThread);
        return gateWithInboxApproval(
            approvalKey,
            "task_set",
            "Approve updating task on thread " + threadId + "?",
            canonicalArgs,
            approval);
      }
    }
    var change = new TaskStore.Change(stage, accountable, needs, null, null, null);
    var updated = stores.tasks().put(scope.actingPersonId(), threadId, change).value();
    performedSideEffect.set(true);
    var data = new LinkedHashMap<String, Object>();
    data.put("thread_id", updated.id());
    data.put("stage", updated.task().stage().wire());
    data.put("accountable", updated.task().accountable());
    data.put("needs", updated.task().needs());
    return CompanyReadActions.ok(data);
  }

  private Map<String, Object> askHuman(Map<String, Object> args) {
    var question = MessagingLimits.requireText(CompanyReadActions.requireString(args, "question"));
    var options = CompanyReadActions.listStringArg(args, "options");
    var canonicalArgs = new LinkedHashMap<String, Object>();
    canonicalArgs.put("question", question);
    canonicalArgs.put("options", options);
    var pending = CompanyApprovals.askQuestion(stores, scope, question, options, canonicalArgs);
    pendingApprovals.add(pending);
    performedSideEffect.set(true);
    return approvalRequiredResponse(pending);
  }

  Map<String, Object> gateWithInboxApproval(
      String approvalKey,
      String action,
      String summary,
      Map<String, Object> canonicalArgs,
      Map<String, Object> approval) {
    var pending =
        CompanyApprovals.askPermission(
            stores, scope, approvalKey, action, summary, canonicalArgs, approval);
    pendingApprovals.add(pending);
    return approvalRequiredResponse(pending);
  }

  int remainingSpawnSlots() {
    return Math.max(0, scope.maxChildrenPerRun() - spawnCount.get());
  }

  boolean consumeApprovedKey(String approvalKey) {
    return approvedKeys.remove(approvalKey);
  }

  void markSideEffect() {
    performedSideEffect.set(true);
  }

  private boolean tryReserveSpawnSlots(int count) {
    while (true) {
      var current = spawnCount.get();
      if (current + count > scope.maxChildrenPerRun()) {
        return false;
      }
      if (spawnCount.compareAndSet(current, current + count)) {
        return true;
      }
    }
  }

  boolean needsSpawnApproval(boolean crossChannel) {
    return switch (scope.approvalPolicy()) {
      case AUTO -> false;
      case ASK_OUTBOUND -> crossChannel;
      case ASK_BLUEPRINT, ASK_ALL -> true;
    };
  }

  private boolean needsThreadMutationApproval(boolean isOutbound) {
    return switch (scope.approvalPolicy()) {
      case AUTO -> false;
      case ASK_OUTBOUND, ASK_BLUEPRINT -> isOutbound;
      case ASK_ALL -> true;
    };
  }

  /**
   * Computes the deterministic single-use approval key bound to {@code action} and every normalized
   * argument in {@code canonicalArgs}.
   */
  public static String approvalKey(String action, Map<String, Object> canonicalArgs) {
    return CompanyApprovals.canonicalApprovalKey(action, canonicalArgs);
  }

  /** Computes the canonical approval key for a {@code post_message} action. */
  public static String postApprovalKey(String threadId, String text, List<String> mentions) {
    return approvalKey(
        "post_message",
        postCanonicalArgs(threadId, text, mentions == null ? List.of() : List.copyOf(mentions)));
  }

  static Map<String, Object> spawnCanonicalArgs(
      String channelId, String title, String prompt, String agent, String runtime) {
    var m = new LinkedHashMap<String, Object>();
    m.put("channel_id", channelId);
    m.put("title", title);
    m.put("prompt", prompt);
    m.put("agent", agent);
    m.put("runtime", runtime);
    return m;
  }

  static Map<String, Object> postCanonicalArgs(
      String threadId, String text, List<String> mentions) {
    var m = new LinkedHashMap<String, Object>();
    m.put("thread_id", threadId);
    m.put("text", text);
    m.put("mentions", mentions);
    return m;
  }

  private static Map<String, Object> spawnResponseData(ThreadSpawner.SpawnedThread spawned) {
    var data = new LinkedHashMap<String, Object>();
    data.put("thread_id", spawned.threadId());
    data.put("parent_thread_id", spawned.parentThreadId());
    data.put("spawn_depth", spawned.spawnDepth());
    data.put("channel_id", spawned.channelId());
    data.put("title", spawned.title());
    if (spawned.agent() != null) {
      data.put("agent", spawned.agent());
    }
    if (spawned.runtime() != null) {
      data.put("runtime", spawned.runtime());
    }
    return data;
  }

  private static Map<String, Object> approvalRequiredResponse(PendingApproval pending) {
    var m = new LinkedHashMap<String, Object>();
    m.put("ok", false);
    m.put("status", "approval_required");
    m.put("approval_request_id", pending.requestId());
    m.put("approval_key", pending.approvalKey());
    m.put("ask_seq", pending.askSeq());
    m.put("summary", pending.summary());
    return m;
  }
}
