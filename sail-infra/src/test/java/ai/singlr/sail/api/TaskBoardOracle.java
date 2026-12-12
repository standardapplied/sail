/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.Task;
import ai.singlr.sail.store.TaskStore;
import java.time.Instant;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Objects;
import java.util.TreeMap;
import java.util.TreeSet;

/**
 * Independent in-test model of the task and board rules (written from the rules, never calling
 * {@link TaskStore}) that predicts accept/refuse and resulting stage/claimant for every operation
 * in {@link TaskBoardModelTest}. Whatever the model test picks from (people, members, participants,
 * threads) is in insertion order, never in the order of ids, which are minted from the time and
 * chance, so a seed replays the same operations.
 */
final class TaskBoardOracle {

  static final class ModelTask {
    Task.Stage stage;
    Instant stageAt;
    String accountable;
    String needs;
    String claimant;
    String claimToken;
    String claimClientId;
    Instant claimedAt;
    Instant lapsesAt;
    List<String> waitsFor = List.of();
    Task.Limit limit;

    ModelTask copy() {
      var copy = new ModelTask();
      copy.stage = stage;
      copy.stageAt = stageAt;
      copy.accountable = accountable;
      copy.needs = needs;
      copy.claimant = claimant;
      copy.claimToken = claimToken;
      copy.claimClientId = claimClientId;
      copy.claimedAt = claimedAt;
      copy.lapsesAt = lapsesAt;
      copy.waitsFor = List.copyOf(waitsFor);
      copy.limit = limit;
      return copy;
    }

    boolean isLapsed(Instant now) {
      return stage == Task.Stage.IN_PROGRESS
          && needs == null
          && lapsesAt != null
          && !now.isBefore(lapsesAt);
    }

    void clearClaim(Instant at) {
      stage = Task.Stage.READY;
      stageAt = at;
      claimant = null;
      claimToken = null;
      claimClientId = null;
      claimedAt = null;
      lapsesAt = null;
    }
  }

  static final class Prediction {
    private final Class<? extends RuntimeException> failure;
    private final Task.Stage stage;
    private final String claimant;
    private final boolean created;

    private Prediction(
        Class<? extends RuntimeException> failure,
        Task.Stage stage,
        String claimant,
        boolean created) {
      this.failure = failure;
      this.stage = stage;
      this.claimant = claimant;
      this.created = created;
    }

    Class<? extends RuntimeException> failure() {
      return failure;
    }

    Task.Stage stage() {
      return stage;
    }

    String claimant() {
      return claimant;
    }

    boolean created() {
      return created;
    }

    static Prediction fail(Class<? extends RuntimeException> type) {
      return new Prediction(type, null, null, false);
    }

    static Prediction ok(Task.Stage stage, String claimant, boolean created) {
      return new Prediction(null, stage, claimant, created);
    }
  }

  private final LinkedHashSet<String> members = new LinkedHashSet<>();
  private final List<String> threadIds = new ArrayList<>();
  private final TreeMap<String, Boolean> restricted = new TreeMap<>();
  private final TreeMap<String, String> owners = new TreeMap<>();
  private final TreeMap<String, LinkedHashSet<String>> participants = new TreeMap<>();
  private final TreeMap<String, ModelTask> tasks = new TreeMap<>();

  boolean lapsed(String threadId, Instant now) {
    var task = tasks.get(threadId);
    return task != null && task.isLapsed(now);
  }

  List<String> threadIds() {
    return threadIds;
  }

  /** The tasks that wait for a dropped task, in thread order: only done or dropped ones may. */
  List<String> waitingOnDropped() {
    return threadIds.stream()
        .filter(
            id ->
                tasks.containsKey(id)
                    && tasks.get(id).waitsFor.stream()
                        .anyMatch(target -> tasks.get(target).stage == Task.Stage.DROPPED))
        .toList();
  }

  /** The tasks that wait for {@code target}, in thread order. */
  List<String> waitersOf(String target) {
    return threadIds.stream()
        .filter(id -> tasks.containsKey(id) && tasks.get(id).waitsFor.contains(target))
        .toList();
  }

  /** The tasks some task waits for, in thread order. */
  List<String> waitedFor() {
    return threadIds.stream()
        .filter(id -> tasks.values().stream().anyMatch(task -> task.waitsFor.contains(id)))
        .toList();
  }

  List<String> activeMembers() {
    return List.copyOf(members);
  }

  List<String> participantsOf(String threadId) {
    return List.copyOf(participants.get(threadId));
  }

  String ownerOf(String threadId) {
    return owners.get(threadId);
  }

  boolean isRestricted(String threadId) {
    return Boolean.TRUE.equals(restricted.get(threadId));
  }

  ModelTask taskOf(String threadId) {
    return tasks.get(threadId);
  }

  void addMember(String person) {
    members.add(person);
  }

  void removeMember(String person) {
    members.remove(person);
    for (var tid : threadIds) {
      participants.get(tid).remove(person);
    }
  }

  void addThread(String threadId, String owner, boolean isRestricted) {
    threadIds.add(threadId);
    restricted.put(threadId, isRestricted);
    owners.put(threadId, owner);
    var parts = new LinkedHashSet<String>();
    parts.add(owner);
    participants.put(threadId, parts);
  }

  void addParticipant(String threadId, String person) {
    participants.get(threadId).add(person);
  }

  void removeParticipant(String threadId, String person) {
    participants.get(threadId).remove(person);
  }

  boolean sees(String person, String threadId) {
    return members.contains(person)
        && (!isRestricted(threadId) || participants.get(threadId).contains(person));
  }

  Prediction predictPut(String person, String threadId, TaskStore.Change change, Instant now) {
    var edgeError = validateWaitsEdge(threadId, change.waitsFor());
    if (edgeError != null) {
      return Prediction.fail(edgeError);
    }
    if (!sees(person, threadId)) {
      return Prediction.fail(MessagingNotFoundException.class);
    }
    var existing = tasks.get(threadId);
    if (existing == null) {
      return predictCreate(person, threadId, change);
    }
    return predictUpdate(person, threadId, existing.copy(), change, now);
  }

  void commitPut(String person, String threadId, TaskStore.Change change, Instant now) {
    var existing = tasks.get(threadId);
    if (existing == null) {
      var created = new ModelTask();
      created.stage = Task.Stage.READY;
      created.stageAt = now;
      created.accountable = change.accountable() == null ? person : change.accountable();
      created.needs =
          change.needs() == null || MessagingLimits.TASK_NEEDS_NOBODY.equals(change.needs())
              ? null
              : change.needs();
      created.waitsFor =
          change.waitsFor() == null ? List.of() : change.waitsFor().stream().sorted().toList();
      created.limit = change.limit();
      tasks.put(threadId, created);
      return;
    }
    if (existing.isLapsed(now)) {
      existing.clearClaim(now);
    }
    var newAccountable = change.accountable() == null ? existing.accountable : change.accountable();
    var newWaits =
        change.waitsFor() == null
            ? existing.waitsFor
            : change.waitsFor().stream().sorted().toList();
    var newLimit = change.limit() == null ? existing.limit : change.limit();
    var newStage = change.stage() == null ? existing.stage : change.stage();
    var stageChanged = newStage != existing.stage;
    var oldNeeds = existing.needs;
    var newNeeds = existing.needs;
    if (change.needs() != null) {
      newNeeds = MessagingLimits.TASK_NEEDS_NOBODY.equals(change.needs()) ? null : change.needs();
    }
    if (stageChanged && (newStage == Task.Stage.DONE || newStage == Task.Stage.DROPPED)) {
      newNeeds = null;
    }
    existing.accountable = newAccountable;
    existing.waitsFor = newWaits;
    existing.limit = newLimit;
    if (stageChanged) {
      existing.stageAt = now;
    }
    existing.stage = newStage;
    existing.needs = newNeeds;
    if (newStage != Task.Stage.IN_PROGRESS) {
      existing.claimant = null;
      existing.claimToken = null;
      existing.claimClientId = null;
      existing.claimedAt = null;
      existing.lapsesAt = null;
    } else if (oldNeeds != null && newNeeds == null && existing.lapsesAt != null) {
      existing.lapsesAt = now.plus(MessagingLimits.TASK_CLAIM_LAPSE);
    }
  }

  Prediction predictRemove(String person, String threadId, Instant now) {
    if (!sees(person, threadId)) {
      return Prediction.fail(MessagingNotFoundException.class);
    }
    var existing = tasks.get(threadId);
    if (existing == null) {
      return Prediction.ok(null, null, false);
    }
    var task = existing.copy();
    if (task.isLapsed(now)) {
      task.clearClaim(now);
    }
    if (!person.equals(task.accountable) && sees(task.accountable, threadId)) {
      return Prediction.fail(MessagingRefusedException.class);
    }
    if (hasActiveWaiters(threadId)) {
      return Prediction.fail(MessagingConflictException.class);
    }
    return Prediction.ok(null, null, false);
  }

  /** Takes the task off the board; a done or dropped task that waited for it waits no more. */
  void commitRemove(String threadId) {
    tasks.remove(threadId);
    for (var task : tasks.values()) {
      task.waitsFor = task.waitsFor.stream().filter(id -> !id.equals(threadId)).toList();
    }
  }

  Prediction predictClaim(
      String person, String threadId, String clientId, boolean takeOver, Instant now) {
    if (!sees(person, threadId)) {
      return Prediction.fail(MessagingNotFoundException.class);
    }
    var existing = tasks.get(threadId);
    if (existing == null) {
      return Prediction.fail(MessagingConflictException.class);
    }
    var task = existing.copy();
    if (task.isLapsed(now)) {
      task.clearClaim(now);
    }
    if (takeOver && !person.equals(task.accountable)) {
      return Prediction.fail(MessagingRefusedException.class);
    }
    if (task.stage == Task.Stage.IN_PROGRESS
        && person.equals(task.claimant)
        && clientId.equals(task.claimClientId)) {
      return Prediction.ok(Task.Stage.IN_PROGRESS, person, false);
    }
    if (takeOver) {
      if (task.stage != Task.Stage.IN_PROGRESS) {
        return Prediction.fail(MessagingConflictException.class);
      }
      return Prediction.ok(Task.Stage.IN_PROGRESS, person, true);
    }
    if (task.stage != Task.Stage.READY || hasUndoneWaits(task)) {
      return Prediction.fail(MessagingConflictException.class);
    }
    return Prediction.ok(Task.Stage.IN_PROGRESS, person, true);
  }

  void commitClaim(
      String person,
      String threadId,
      String clientId,
      String token,
      Instant lapsesAt,
      boolean created,
      Instant now) {
    var task = tasks.get(threadId);
    if (task.isLapsed(now)) {
      task.clearClaim(now);
    }
    if (!created) {
      return;
    }
    if (task.stage != Task.Stage.IN_PROGRESS) {
      task.stageAt = now;
    }
    task.stage = Task.Stage.IN_PROGRESS;
    task.claimant = person;
    task.claimToken = token;
    task.claimClientId = clientId;
    task.claimedAt = now;
    task.lapsesAt = lapsesAt;
  }

  Prediction predictRenew(String person, String threadId, String token, Instant now) {
    if (!sees(person, threadId)) {
      return Prediction.fail(MessagingNotFoundException.class);
    }
    var existing = tasks.get(threadId);
    if (existing == null) {
      return Prediction.fail(MessagingConflictException.class);
    }
    var task = existing.copy();
    if (task.isLapsed(now)) {
      task.clearClaim(now);
    }
    var refusal = holding(person, task, token);
    if (refusal != null) {
      return Prediction.fail(refusal);
    }
    return Prediction.ok(Task.Stage.IN_PROGRESS, person, false);
  }

  void commitRenew(String threadId, Instant lapsesAt) {
    tasks.get(threadId).lapsesAt = lapsesAt;
  }

  Prediction predictRelease(String person, String threadId, String token, Instant now) {
    if (!sees(person, threadId)) {
      return Prediction.fail(MessagingNotFoundException.class);
    }
    var existing = tasks.get(threadId);
    if (existing == null) {
      return Prediction.fail(MessagingConflictException.class);
    }
    var task = existing.copy();
    if (task.isLapsed(now)) {
      task.clearClaim(now);
    }
    var refusal = holding(person, task, token);
    if (refusal != null) {
      return Prediction.fail(refusal);
    }
    return Prediction.ok(Task.Stage.READY, null, false);
  }

  void commitRelease(String threadId, Instant now) {
    tasks.get(threadId).clearClaim(now);
  }

  /**
   * Why {@code person} does not hold {@code task}'s claim: a token that is not the live claim's, no
   * claim, another claimant, or, with no token, a claim with a bound, which only its token writes.
   */
  private static Class<? extends RuntimeException> holding(
      String person, ModelTask task, String token) {
    if (token != null) {
      return person.equals(task.claimant) && token.equals(task.claimToken)
          ? null
          : MessagingConflictException.class;
    }
    if (!person.equals(task.claimant)) {
      return MessagingConflictException.class;
    }
    return task.lapsesAt == null ? null : IllegalArgumentException.class;
  }

  int commitLapse(Instant now) {
    var count = 0;
    for (var tid : threadIds) {
      var task = tasks.get(tid);
      if (task != null && task.isLapsed(now)) {
        task.clearClaim(now);
        count++;
      }
    }
    return count;
  }

  private Prediction predictCreate(String person, String threadId, TaskStore.Change change) {
    if (change.stage() != null && change.stage() != Task.Stage.READY) {
      return Prediction.fail(MessagingConflictException.class);
    }
    if (change.claimToken() != null) {
      return Prediction.fail(MessagingConflictException.class);
    }
    if (change.accountable() != null && !sees(change.accountable(), threadId)) {
      return Prediction.fail(IllegalArgumentException.class);
    }
    var needs =
        change.needs() == null || MessagingLimits.TASK_NEEDS_NOBODY.equals(change.needs())
            ? null
            : change.needs();
    if (needs != null && !sees(needs, threadId)) {
      return Prediction.fail(IllegalArgumentException.class);
    }
    if (change.waitsFor() != null && !change.waitsFor().isEmpty()) {
      var targetError = validateWaitsTargets(threadId, change.waitsFor(), false);
      if (targetError != null) {
        return Prediction.fail(targetError);
      }
    }
    return Prediction.ok(Task.Stage.READY, null, true);
  }

  private Prediction predictUpdate(
      String person, String threadId, ModelTask task, TaskStore.Change change, Instant now) {
    if (task.isLapsed(now)) {
      task.clearClaim(now);
    }
    if (change.claimToken() != null
        && (!person.equals(task.claimant) || !change.claimToken().equals(task.claimToken))) {
      return Prediction.fail(MessagingConflictException.class);
    }
    var asClaimant =
        change.claimToken() != null || person.equals(task.claimant) && task.lapsesAt == null;
    var asAccountable = person.equals(task.accountable);

    if (change.accountable() != null && !change.accountable().equals(task.accountable)) {
      if (!asAccountable && sees(task.accountable, threadId)) {
        return Prediction.fail(MessagingRefusedException.class);
      }
      if (!sees(change.accountable(), threadId)) {
        return Prediction.fail(IllegalArgumentException.class);
      }
    }

    var waitsError = predictWaitsChange(threadId, task, change.waitsFor(), asAccountable);
    if (waitsError != null) {
      return Prediction.fail(waitsError);
    }

    if (change.limit() != null && !Objects.equals(change.limit(), task.limit) && !asAccountable) {
      return Prediction.fail(MessagingRefusedException.class);
    }

    var newStage = change.stage() == null ? task.stage : change.stage();
    if (newStage != task.stage) {
      var moveError = predictStageMove(threadId, task.stage, newStage, asClaimant, asAccountable);
      if (moveError != null) {
        return Prediction.fail(moveError);
      }
      var waits =
          change.waitsFor() == null ? task.waitsFor : change.waitsFor().stream().sorted().toList();
      if (newStage != Task.Stage.DONE
          && newStage != Task.Stage.DROPPED
          && waits.stream().anyMatch(id -> tasks.get(id).stage == Task.Stage.DROPPED)) {
        return Prediction.fail(MessagingConflictException.class);
      }
    }

    var needsError =
        predictNeeds(threadId, task, change.needs(), newStage, asClaimant, asAccountable);
    if (needsError != null) {
      return Prediction.fail(needsError);
    }

    var nextClaimant = newStage == Task.Stage.IN_PROGRESS ? task.claimant : null;
    return Prediction.ok(newStage, nextClaimant, false);
  }

  private Class<? extends RuntimeException> predictWaitsChange(
      String threadId, ModelTask task, List<String> rawWaits, boolean asAccountable) {
    if (rawWaits == null) {
      return null;
    }
    var sorted = rawWaits.stream().sorted().toList();
    if (sorted.equals(task.waitsFor)) {
      return null;
    }
    return asAccountable
        ? validateWaitsTargets(threadId, sorted, true)
        : MessagingRefusedException.class;
  }

  private Class<? extends RuntimeException> predictNeeds(
      String threadId,
      ModelTask task,
      String rawNeeds,
      Task.Stage newStage,
      boolean asClaimant,
      boolean asAccountable) {
    if (rawNeeds == null) {
      return null;
    }
    var requested = MessagingLimits.TASK_NEEDS_NOBODY.equals(rawNeeds) ? null : rawNeeds;
    var differs = !Objects.equals(requested, task.needs);
    if (differs && !asClaimant && !asAccountable) {
      return MessagingRefusedException.class;
    }
    if (requested != null && (newStage == Task.Stage.DONE || newStage == Task.Stage.DROPPED)) {
      return MessagingConflictException.class;
    }
    if (differs && requested != null && !sees(requested, threadId)) {
      return IllegalArgumentException.class;
    }
    return null;
  }

  private Class<? extends RuntimeException> predictStageMove(
      String threadId, Task.Stage from, Task.Stage to, boolean asClaimant, boolean asAccountable) {
    if (to == Task.Stage.IN_PROGRESS) {
      return MessagingConflictException.class;
    }
    if (from == Task.Stage.IN_PROGRESS && (to == Task.Stage.IN_REVIEW || to == Task.Stage.DONE)) {
      return asClaimant || asAccountable ? null : MessagingConflictException.class;
    }
    var allowed =
        to == Task.Stage.READY
            || to == Task.Stage.DROPPED
            || to == Task.Stage.DONE && (from == Task.Stage.READY || from == Task.Stage.IN_REVIEW);
    if (!allowed) {
      return MessagingConflictException.class;
    }
    if (!asAccountable) {
      return from == Task.Stage.IN_PROGRESS && to == Task.Stage.READY && asClaimant
          ? MessagingConflictException.class
          : MessagingRefusedException.class;
    }
    return to == Task.Stage.DROPPED && hasActiveWaiters(threadId)
        ? MessagingConflictException.class
        : null;
  }

  private Class<? extends RuntimeException> validateWaitsEdge(
      String threadId, List<String> waitsFor) {
    if (waitsFor == null) {
      return null;
    }
    if (waitsFor.size() > MessagingLimits.TASK_WAITS_MAX) {
      return IllegalArgumentException.class;
    }
    var seen = new TreeSet<String>();
    for (var id : waitsFor) {
      if (id.equals(threadId) || !seen.add(id)) {
        return IllegalArgumentException.class;
      }
    }
    return null;
  }

  private Class<? extends RuntimeException> validateWaitsTargets(
      String threadId, List<String> waitsFor, boolean checkCycles) {
    if (waitsFor.isEmpty()) {
      return null;
    }
    if (isRestricted(threadId)) {
      return IllegalArgumentException.class;
    }
    for (var target : waitsFor) {
      if (!tasks.containsKey(target)
          || isRestricted(target)
          || tasks.get(target).stage == Task.Stage.DROPPED) {
        return IllegalArgumentException.class;
      }
    }
    if (checkCycles && createsCycle(threadId, waitsFor)) {
      return MessagingConflictException.class;
    }
    return null;
  }

  private boolean createsCycle(String source, List<String> newTargets) {
    var visited = new TreeSet<String>();
    var queue = new ArrayDeque<>(newTargets);
    while (!queue.isEmpty()) {
      var current = queue.poll();
      if (current.equals(source)) {
        return true;
      }
      if (!visited.add(current)) {
        continue;
      }
      var targetTask = tasks.get(current);
      if (targetTask != null) {
        queue.addAll(targetTask.waitsFor);
      }
    }
    return false;
  }

  private boolean hasActiveWaiters(String target) {
    for (var tid : threadIds) {
      var task = tasks.get(tid);
      if (task != null
          && task.waitsFor.contains(target)
          && task.stage != Task.Stage.DONE
          && task.stage != Task.Stage.DROPPED) {
        return true;
      }
    }
    return false;
  }

  private boolean hasUndoneWaits(ModelTask task) {
    for (var depId : task.waitsFor) {
      var dep = tasks.get(depId);
      if (dep == null || dep.stage != Task.Stage.DONE) {
        return true;
      }
    }
    return false;
  }
}
