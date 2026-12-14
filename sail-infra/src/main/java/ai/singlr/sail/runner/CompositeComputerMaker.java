/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.api.ComputerMaker;
import ai.singlr.sail.api.Holdings;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.RunnerStore;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Predicate;

/**
 * {@link ComputerMaker} seam routing thread computer lifecycle to remote runners when a thread is
 * assigned a {@code runner_id} or when an online {@code cloud_incus} runner is selected by the
 * simple {@code ORDER BY active_computers ASC, id ASC} scheduler, falling back seamlessly to the
 * local box Incus {@link ComputerMaker} when no remote {@code cloud_incus} runner is available.
 *
 * <p>Enforces the strict owner-only gate on {@code personal_mac} runners: nobody other than the
 * runner's owner (not even an admin) may ever operate a computer on another person's Mac.
 */
public final class CompositeComputerMaker implements ComputerMaker {

  public static final Duration DEFAULT_RPC_TIMEOUT = Duration.ofSeconds(60);

  private final ComputerMaker local;
  private final RunnerStore runners;
  private final RunnerRegistry registry;
  private final Duration rpcTimeout;
  private final Ends compositeEnds;

  public CompositeComputerMaker(ComputerMaker local, RunnerStore runners, RunnerRegistry registry) {
    this(local, runners, registry, DEFAULT_RPC_TIMEOUT);
  }

  public CompositeComputerMaker(
      ComputerMaker local, RunnerStore runners, RunnerRegistry registry, Duration rpcTimeout) {
    this.local = Objects.requireNonNull(local, "local");
    this.runners = Objects.requireNonNull(runners, "runners");
    this.registry = Objects.requireNonNull(registry, "registry");
    this.rpcTimeout = Objects.requireNonNull(rpcTimeout, "rpcTimeout");
    this.compositeEnds = new CompositeEnds();
  }

  @Override
  public boolean hasProject(String project) {
    return local.hasProject(project);
  }

  @Override
  public Readiness readiness(String project) {
    return local.readiness(project);
  }

  @Override
  public String bringUp(Place place, String threadId, String title, boolean shared)
      throws Exception {
    var existing = RunnerRpc.assignedRunner(runners, threadId);
    var newlyPicked = existing.isEmpty() && !shared;
    var target =
        existing.isPresent()
            ? existing
            : (shared
                ? Optional.<RunnerStore.Runner>empty()
                : runners.pickCloudRunner().filter(candidate -> registry.isOnline(candidate.id())));
    if (target.isEmpty()) {
      return local.bringUp(place, threadId, title, shared);
    }
    var runner = target.get();
    enforceOwnerGate(runner, threadId);
    var params = new LinkedHashMap<String, Object>();
    params.put("project", place.project());
    params.put("workspace", place.workspace());
    params.put("thread_id", threadId);
    params.put("title", title == null ? "" : title);
    params.put("shared", shared);
    var result = RunnerRpc.invoke(registry, runner.id(), "computer.bring_up", params, rpcTimeout);
    if (newlyPicked) {
      runners.assignRunner(threadId, runner.id());
    }
    return result.get("template_version") instanceof String version ? version : null;
  }

  @Override
  public Seen seen() throws Exception {
    return local.seen();
  }

  @Override
  public Ends ends() {
    return compositeEnds;
  }

  @Override
  public boolean rest(Place place, String threadId) throws Exception {
    var assigned = RunnerRpc.assignedRunner(runners, threadId);
    if (assigned.isEmpty()) {
      return local.rest(place, threadId);
    }
    var runner = assigned.get();
    enforceOwnerGate(runner, threadId);
    var result =
        RunnerRpc.invoke(
            registry,
            runner.id(),
            "computer.rest",
            Map.of(
                "project", place.project(), "workspace", place.workspace(), "thread_id", threadId),
            rpcTimeout);
    return Boolean.TRUE.equals(result.get("stopped"));
  }

  @Override
  public Optional<Kept> retire(Place place, String threadId) throws Exception {
    var assigned = RunnerRpc.assignedRunner(runners, threadId);
    if (assigned.isEmpty()) {
      return local.retire(place, threadId);
    }
    var runner = assigned.get();
    enforceOwnerGate(runner, threadId);
    var result =
        RunnerRpc.invoke(
            registry,
            runner.id(),
            "computer.retire",
            Map.of(
                "project", place.project(), "workspace", place.workspace(), "thread_id", threadId),
            rpcTimeout);
    if (!(result.get("kept_why") instanceof String whyName)) {
      return Optional.empty();
    }
    var detail = result.get("kept_detail") instanceof String text ? text : "";
    return Optional.of(new Kept(parseWhy(whyName), detail));
  }

  private void enforceOwnerGate(RunnerStore.Runner runner, String threadId) {
    if (!runner.isPersonalMac()) {
      return;
    }
    var owner = runners.threadOwner(threadId).orElse(null);
    if (owner == null || !runner.ownerId().equals(owner)) {
      throw new MessagingRefusedException(
          "Personal Mac runners are strictly private to their owner.");
    }
  }

  private static Why parseWhy(String wire) {
    for (var candidate : Why.values()) {
      if (candidate.name().equals(wire)) {
        return candidate;
      }
    }
    return Why.UNREAD;
  }

  private final class CompositeEnds implements Ends {

    @Override
    public void stop(Place place, Whose whose) throws Exception {
      var assigned = RunnerRpc.assignedRunner(runners, whose.threadId());
      if (assigned.isEmpty()) {
        local.ends().stop(place, whose);
        return;
      }
      var runner = assigned.get();
      enforceOwnerGate(runner, whose.threadId());
      RunnerRpc.invoke(
          registry,
          runner.id(),
          "computer.stop",
          Map.of(
              "project",
              place.project(),
              "workspace",
              place.workspace(),
              "thread_id",
              whose.threadId()),
          rpcTimeout);
    }

    @Override
    public Holdings holdings(Place place, Whose whose) throws Exception {
      var assigned = RunnerRpc.assignedRunner(runners, whose.threadId());
      if (assigned.isEmpty()) {
        return local.ends().holdings(place, whose);
      }
      var runner = assigned.get();
      enforceOwnerGate(runner, whose.threadId());
      var result =
          RunnerRpc.invoke(
              registry,
              runner.id(),
              "computer.holdings",
              Map.of(
                  "project",
                  place.project(),
                  "workspace",
                  place.workspace(),
                  "thread_id",
                  whose.threadId()),
              rpcTimeout);
      return RunnerRpc.parseHoldings(result);
    }

    @Override
    public void delete(Place place, Whose whose, Predicate<Holdings> confirmed) throws Exception {
      var assigned = RunnerRpc.assignedRunner(runners, whose.threadId());
      if (assigned.isEmpty()) {
        local.ends().delete(place, whose, confirmed);
        return;
      }
      var runner = assigned.get();
      enforceOwnerGate(runner, whose.threadId());
      var current = holdings(place, whose);
      if (!confirmed.test(current)) {
        throw new Unconfirmed(place);
      }
      RunnerRpc.invoke(
          registry,
          runner.id(),
          "computer.delete",
          Map.of(
              "project",
              place.project(),
              "workspace",
              place.workspace(),
              "thread_id",
              whose.threadId()),
          rpcTimeout);
    }
  }
}
