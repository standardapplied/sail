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
import java.util.List;
import java.util.Objects;
import java.util.TreeMap;
import java.util.TreeSet;

/**
 * Independent in-test model of the task and board rules (written from the rules, never calling
 * {@link TaskStore}) that predicts accept/refuse and resulting stage/claimant for every operation
 * in {@link TaskBoardModelTest}. Uses only sorted/insertion-ordered collections so seeds replay
 * identically.
 */
final class TaskBoardOracle {

  static final class ModelTask {
    Task.Stage stage;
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
      return stage == Task.Stage.IN_PROGRESS && needs == null && !now.isBefore(lapsesAt);
    }

    void clearClaim() {
      stage = Task.Stage.READY;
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

  private final TreeSet<String> members = new TreeSet<>();
  private final List<String> threadIds = new ArrayList<>();
  private final TreeMap<String, Boolean> restricted = new TreeMap<>();
  private final TreeMap<String, String> owners = new TreeMap<>();
  private final TreeMap<String, TreeSet<String>> participants = new TreeMap<>();
  private final TreeMap<String, ModelTask> tasks = new TreeMap<>();

  boolean lapsed(String threadId, Instant now) {
    var task = tasks.get(threadId);
    return task != null && task.isLapsed(now);
  }

  List<String> threadIds() {
    return threadIds;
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
    var parts = new TreeSet<String>();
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
      existing.clearClaim();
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
    existing.stage = newStage;
    existing.needs = newNeeds;
    if (newStage != Task.Stage.IN_PROGRESS) {
      existing.claimant = null;
      existing.claimToken = null;
      existing.claimClientId = null;
      existing.claimedAt = null;
      existing.lapsesAt = null;
    } else if (oldNeeds != null && newNeeds == null) {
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
      task.clearClaim();
    }
    if (!person.equals(task.accountable) && sees(task.accountable, threadId)) {
      return Prediction.fail(MessagingRefusedException.class);
    }
    if (hasWaiters(threadId)) {
      return Prediction.fail(MessagingConflictException.class);
    }
    return Prediction.ok(null, null, false);
  }

  void commitRemove(String threadId) {
    tasks.remove(threadId);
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
      task.clearClaim();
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
      task.clearClaim();
    }
    if (!created) {
      return;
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
      task.clearClaim();
    }
    if (!person.equals(task.claimant) || !token.equals(task.claimToken)) {
      return Prediction.fail(MessagingConflictException.class);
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
      task.clearClaim();
    }
    if (!person.equals(task.claimant) || !token.equals(task.claimToken)) {
      return Prediction.fail(MessagingConflictException.class);
    }
    return Prediction.ok(Task.Stage.READY, null, false);
  }

  void commitRelease(String threadId) {
    tasks.get(threadId).clearClaim();
  }

  int commitLapse(Instant now) {
    var count = 0;
    for (var tid : threadIds) {
      var task = tasks.get(tid);
      if (task != null && task.isLapsed(now)) {
        task.clearClaim();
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
      task.clearClaim();
    }
    var asClaimant = false;
    if (change.claimToken() != null) {
      if (!person.equals(task.claimant) || !change.claimToken().equals(task.claimToken)) {
        return Prediction.fail(MessagingConflictException.class);
      }
      asClaimant = true;
    }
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
      var moveError = predictStageMove(task.stage, newStage, asClaimant, asAccountable);
      if (moveError != null) {
        return Prediction.fail(moveError);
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

  private static Class<? extends RuntimeException> predictStageMove(
      Task.Stage from, Task.Stage to, boolean asClaimant, boolean asAccountable) {
    if (to == Task.Stage.IN_PROGRESS) {
      return MessagingConflictException.class;
    }
    if (from == Task.Stage.IN_PROGRESS && to == Task.Stage.READY) {
      return MessagingConflictException.class;
    }
    if (from == Task.Stage.IN_PROGRESS && (to == Task.Stage.IN_REVIEW || to == Task.Stage.DONE)) {
      return (asClaimant || asAccountable) ? null : MessagingRefusedException.class;
    }
    if (to == Task.Stage.DROPPED
        || (from == Task.Stage.IN_REVIEW && (to == Task.Stage.DONE || to == Task.Stage.READY))
        || ((from == Task.Stage.DONE || from == Task.Stage.DROPPED) && to == Task.Stage.READY)) {
      return asAccountable ? null : MessagingRefusedException.class;
    }
    return MessagingConflictException.class;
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
      if (!tasks.containsKey(target) || isRestricted(target)) {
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

  private boolean hasWaiters(String target) {
    for (var tid : threadIds) {
      var task = tasks.get(tid);
      if (task != null && task.waitsFor.contains(target)) {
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
