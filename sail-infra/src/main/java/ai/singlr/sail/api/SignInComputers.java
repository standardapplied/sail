/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.AgentAuthStore;
import ai.singlr.sail.store.ChannelComputers;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.RunnerStore;
import java.util.List;
import java.util.Objects;
import java.util.Set;

/**
 * Prepares running local or cloud workspaces where an interactive agent sign-in session can run
 * ({@link ComputerDoors#prepareSignIn}).
 */
final class SignInComputers {

  static final String SIGN_IN_TAG_PREFIX = ChannelComputers.SIGN_IN_TAG_PREFIX;

  private final MessagingRouter.Stores stores;
  private final ThreadTurns.WorkspaceHolder holder;
  private final ComputerMaker maker;
  private final ComputerStarts computers;
  private final ComputerLifecycle lifecycle;

  SignInComputers(
      MessagingRouter.Stores stores,
      ThreadTurns.WorkspaceHolder holder,
      ComputerMaker maker,
      ComputerStarts computers,
      ComputerLifecycle lifecycle) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.holder = Objects.requireNonNull(holder, "holder");
    this.maker = Objects.requireNonNull(maker, "maker");
    this.computers = Objects.requireNonNull(computers, "computers");
    this.lifecycle = Objects.requireNonNull(lifecycle, "lifecycle");
  }

  static String signInWorkspaceName(String personId) {
    return ChannelComputers.signInWorkspaceName(personId);
  }

  ComputerDoors.SignInPlace prepare(String personId, String harness, String threadId) {
    return threadId != null
        ? prepareThread(personId, harness, threadId)
        : prepareStandalone(personId, harness);
  }

  /** Rejects {@code personal_mac} and revoked runners with exact {@code 409} sign-in copy. */
  static void requireSignInRunner(RunnerStore runners, String runnerId, String harness) {
    var runnerOpt = runners.findById(runnerId);
    if (runnerOpt.filter(r -> r.kind() == RunnerStore.Kind.PERSONAL_MAC).isPresent()) {
      throw new MessagingConflictException(
          "This thread runs on your Mac; sign in to "
              + Harnesses.displayName(harness)
              + " locally on your Mac.");
    }
    if (runnerOpt.isEmpty()) {
      throw new MessagingConflictException(
          "This thread's assigned runner has been revoked; delete this computer first.");
    }
  }

  private ComputerDoors.SignInPlace prepareThread(
      String personId, String harness, String threadId) {
    var owned =
        stores.computers().owned(personId, threadId, ThreadComputers.Words.TERMINAL.notOwner());
    var runnerId = owned.value().runnerId();
    if (runnerId != null) {
      requireSignInRunner(stores.runners(), runnerId, harness);
      var held = owned.value().computer();
      if (held != null && held.state() == ComputerStore.State.RUNNING) {
        return new ComputerDoors.SignInPlace(
            held.project(), held.workspace(), owned.seq(), runnerId);
      }
      computers.start(personId, threadId, null);
      computers.runNow(threadId);
      var after =
          stores.computers().owned(personId, threadId, ThreadComputers.Words.TERMINAL.notOwner());
      var computer = after.value().computer();
      if (computer == null || computer.state() != ComputerStore.State.RUNNING) {
        var reason = after.value().reason();
        throw new MessagingConflictException(
            reason != null ? reason : ThreadComputers.COULD_NOT_START);
      }
      return new ComputerDoors.SignInPlace(
          computer.project(), computer.workspace(), after.seq(), runnerId);
    }
    var held = owned.value().computer();
    var offering = Set.copyOf(AgentAuthStore.projectsOffering(stores.db(), personId, harness));
    if (held != null
        && held.state() == ComputerStore.State.RUNNING
        && offering.contains(held.project())
        && holder.holds(
            personId, held.project(), held.workspace(), held.shared() ? null : threadId)) {
      return new ComputerDoors.SignInPlace(held.project(), held.workspace(), owned.seq());
    }
    var warm = findWarmPlace(personId, offering);
    if (warm != null) {
      return new ComputerDoors.SignInPlace(warm.project(), warm.workspace(), owned.seq());
    }
    if (owned.value().project() != null && !offering.contains(owned.value().project())) {
      return prepareStandalone(personId, harness);
    }
    computers.start(personId, threadId, null);
    computers.runNow(threadId);
    var after =
        stores.computers().owned(personId, threadId, ThreadComputers.Words.TERMINAL.notOwner());
    var computer = after.value().computer();
    if (computer == null || computer.state() != ComputerStore.State.RUNNING) {
      var reason = after.value().reason();
      throw new MessagingConflictException(
          reason != null ? reason : ThreadComputers.COULD_NOT_START);
    }
    return new ComputerDoors.SignInPlace(computer.project(), computer.workspace(), after.seq());
  }

  private ComputerDoors.SignInPlace prepareStandalone(String personId, String harness) {
    var offeringList = AgentAuthStore.projectsOffering(stores.db(), personId, harness);
    var warm = findWarmPlace(personId, Set.copyOf(offeringList));
    if (warm != null) {
      return warm;
    }
    var project = pickReadyProject(offeringList, harness);
    var workspace = ChannelComputers.signInWorkspaceName(personId);
    var tag = ChannelComputers.SIGN_IN_TAG_PREFIX + personId;
    var place = new ComputerMaker.Place(project, workspace);
    var actor = Actor.current();
    computers.exclusive(
        tag,
        () -> {
          try {
            Actor.call(actor, () -> maker.bringUp(place, tag, "Agent sign-in", false));
          } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
            throw new MessagingConflictException("Sign-in container startup was interrupted.");
          } catch (Exception failed) {
            throw new MessagingConflictException(ComputerStarts.reasonOf(failed));
          }
        });
    lifecycle.touchSignIn(place);
    return new ComputerDoors.SignInPlace(project, workspace, stores.streamLog().position());
  }

  private String pickReadyProject(List<String> offering, String harness) {
    String firstRefusal = null;
    for (var candidate : offering) {
      if (!maker.hasProject(candidate)) {
        continue;
      }
      var readiness = maker.readiness(candidate);
      if (readiness instanceof ComputerMaker.Ready) {
        return candidate;
      }
      if (firstRefusal == null) {
        firstRefusal =
            readiness instanceof ComputerMaker.Unavailable(var words)
                ? words
                : "The environment for "
                    + Harnesses.displayName(harness)
                    + " has no template built yet.";
      }
    }
    throw new MessagingConflictException(
        firstRefusal != null
            ? firstRefusal
            : "No channel environment on this box offers "
                + Harnesses.displayName(harness)
                + " yet.");
  }

  private ComputerDoors.SignInPlace findWarmPlace(String personId, Set<String> offering) {
    if (offering.isEmpty()) {
      return null;
    }
    for (var running : AgentAuthStore.runningLocalComputers(stores.db(), personId)) {
      if (offering.contains(running.project())
          && holder.holds(
              personId,
              running.project(),
              running.workspace(),
              running.shared() ? null : running.threadId())) {
        return new ComputerDoors.SignInPlace(
            running.project(), running.workspace(), stores.streamLog().position());
      }
    }
    return null;
  }
}
