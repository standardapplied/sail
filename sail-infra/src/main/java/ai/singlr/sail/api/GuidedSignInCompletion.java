/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.PersonAuthStore;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.store.AgentAuthStore;
import java.io.IOException;
import java.time.Instant;
import java.util.Objects;
import java.util.Optional;

/**
 * Post-exit(0) verification and propagation hook for guided agent sign-ins (U1). Never reports
 * {@code completed} unless durable credentials are actually verified signed in (and freshly updated
 * after an interactive subscription login), and immediately re-seeds the target thread's running
 * container and bounces stale chat sessions so the next turn starts signed in.
 */
final class GuidedSignInCompletion implements GuidedSignInManager.CompletionHook {

  static final String CREDENTIALS_NOT_SAVED =
      "Sign-in finished, but credentials were not saved. Please try again.";

  private final MessagingRouter.Stores stores;
  private final MessagingRouter.Turns turns;
  private final PersonAuthStore personAuth;

  GuidedSignInCompletion(
      MessagingRouter.Stores stores, MessagingRouter.Turns turns, PersonAuthStore personAuth) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.turns = Objects.requireNonNull(turns, "turns");
    this.personAuth = personAuth;
  }

  @Override
  public Instant beforeStart(String personId, String harness) {
    var authStore = TurnPersonAuth.resolveStore(stores.db(), personAuth);
    return credentialsModifiedAt(personId, harness, authStore);
  }

  @Override
  public Optional<String> onCompleted(
      String personId,
      String harness,
      String threadId,
      ComputerDoors.SignInPlace target,
      boolean interactive,
      Instant previousCredentialsModifiedAt) {
    drainQuietly();
    var authStore = TurnPersonAuth.resolveStore(stores.db(), personAuth);
    if (!hasVerifiedCredentials(
        personId, harness, authStore, interactive, previousCredentialsModifiedAt)) {
      if (target != null
          && target.runnerId() == null
          && turns.captureLocalSignInAuth(
              target.project() + "-" + target.workspace(), personId, harness)) {
        drainQuietly();
      }
      if (!hasVerifiedCredentials(
          personId, harness, authStore, interactive, previousCredentialsModifiedAt)) {
        return Optional.of(CREDENTIALS_NOT_SAVED);
      }
    }
    if (threadId != null) {
      try {
        turns.onSignInCompletedForThread(threadId, harness);
      } catch (RuntimeException failed) {
        ApiLog.unexpected("propagating sign-in auth to thread " + threadId, failed);
      }
    }
    return Optional.empty();
  }

  private boolean hasVerifiedCredentials(
      String personId,
      String harness,
      PersonAuthStore authStore,
      boolean interactive,
      Instant previousCredentialsModifiedAt) {
    var status =
        AgentAuthStore.resolve(stores.db(), personId, harness, stores.fdes().logins(), authStore);
    if (!Boolean.TRUE.equals(status.signedIn())) {
      return false;
    }
    if (status.authSource() == AgentAuthStore.AuthSource.API_KEY || !interactive) {
      return true;
    }
    var current = credentialsModifiedAt(personId, harness, authStore);
    return current != null
        && (previousCredentialsModifiedAt == null
            || current.isAfter(previousCredentialsModifiedAt));
  }

  private static Instant credentialsModifiedAt(
      String personId, String harness, PersonAuthStore authStore) {
    if (authStore == null || authStore.root() == null) {
      return null;
    }
    var known = Harnesses.find(harness).orElse(null);
    if (known == null) {
      return null;
    }
    try {
      return authStore.credentialsModifiedAt(personId, known).orElse(null);
    } catch (IOException | IllegalArgumentException unreadable) {
      return null;
    }
  }

  private void drainQuietly() {
    try {
      GuidedSignInEndpoint.drainExternalRelay(stores.hub(), stores.streamLog(), 50);
    } catch (RuntimeException failed) {
      ApiLog.unexpected("draining external auth relay after guided sign-in", failed);
    }
  }
}
