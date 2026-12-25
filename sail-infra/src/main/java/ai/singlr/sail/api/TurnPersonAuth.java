/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.PersonAuthBundle;
import ai.singlr.sail.engine.PersonAuthMount;
import ai.singlr.sail.engine.PersonAuthStore;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.runner.RunnerRpc;
import ai.singlr.sail.store.AgentAuthStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.Sqlite;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashMap;

/**
 * Single owner of per-person subscription auth seeding and fallback capture for thread turns and
 * guided sign-in containers (U1), unifying local {@link PersonAuthMount} and remote {@code
 * cloud_incus} {@code auth.seed} RPC paths under one store resolution rule.
 */
final class TurnPersonAuth {

  private static final String THREAD_OWNER_SQL = "SELECT owner_id FROM threads WHERE id = ?1";

  private static final String RUNNING_COMPUTER_SQL =
      "SELECT t.owner_id, c.project, c.workspace, c.runner_id"
          + " FROM threads t"
          + " JOIN thread_computers c ON c.thread_id = t.id"
          + " WHERE t.id = ?1 AND c.state = '"
          + ComputerStore.State.RUNNING.wire()
          + "'";

  private TurnPersonAuth() {}

  /** Resolves the auth store to use: explicit override, else beside {@code db.path()}. */
  static PersonAuthStore resolveStore(Sqlite db, PersonAuthStore configured) {
    return configured != null ? configured : PersonAuthStore.beside(db.path());
  }

  /** Returns the owning person id of {@code threadId}, regardless of {@code direct} setting. */
  static String threadOwner(Sqlite db, String threadId) {
    if (Strings.isBlank(threadId)) {
      return null;
    }
    return db.read(() -> db.queryOne(THREAD_OWNER_SQL, row -> row.text(0), threadId)).orElse(null);
  }

  /**
   * Idempotently attaches {@code sail-person-auth} and seeds {@code ownerId}'s persisted logins
   * into a running local container. Non-fatal on error (logs and returns) to match remote parity.
   */
  static void seedLocal(
      ShellExec shell, PersonAuthStore authStore, String container, String ownerId) {
    if (shell == null || Strings.isBlank(container) || Strings.isBlank(ownerId)) {
      return;
    }
    try {
      PersonAuthMount.give(shell, container, ownerId, authStore);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    } catch (Exception failed) {
      ApiLog.unexpected("seeding local person auth into " + container, failed);
    }
  }

  /** Seeds {@code ownerId}'s persisted logins to a remote {@code cloud_incus} runner container. */
  static void seedRemote(
      RunnerStore runners,
      RunnerRegistry registry,
      PersonAuthStore authStore,
      RunnerStore.Runner runner,
      String threadId,
      String project,
      String workspace) {
    var ownerId = runners.threadOwner(threadId).orElse(null);
    if (ownerId == null || authStore == null || authStore.root() == null) {
      return;
    }
    try {
      var personDir = authStore.personDir(ownerId);
      var packed = PersonAuthBundle.pack(personDir);
      if (packed.isEmpty()) {
        return;
      }
      var params = new LinkedHashMap<String, Object>();
      params.put("project", project);
      params.put("workspace", workspace);
      params.put("thread_id", threadId);
      params.put("files", packed);
      RunnerRpc.invoke(registry, runner.id(), "auth.seed", params, Duration.ofSeconds(15));
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
    } catch (Exception failed) {
      ApiLog.unexpected("seeding remote person auth on runner " + runner.id(), failed);
    }
  }

  /**
   * Re-seeds the currently running container (local or remote {@code cloud_incus}) for {@code
   * threadId} immediately after guided sign-in completes so the next turn sees fresh credentials.
   */
  static void seedThread(
      Sqlite db,
      ShellExec shell,
      RunnerStore runners,
      RunnerRegistry registry,
      PersonAuthStore authStore,
      String threadId) {
    if (Strings.isBlank(threadId)) {
      return;
    }
    var found =
        db.read(
                () ->
                    db.queryOne(
                        RUNNING_COMPUTER_SQL,
                        row -> new String[] {row.text(0), row.text(1), row.text(2), row.text(3)},
                        threadId))
            .orElse(null);
    if (found == null) {
      return;
    }
    var ownerId = found[0];
    var project = found[1];
    var workspace = found[2];
    var runnerId = found[3];
    if (!Strings.isBlank(runnerId) && runners != null && registry != null) {
      var runner = runners.findById(runnerId).orElse(null);
      if (runner != null && runner.kind() == RunnerStore.Kind.CLOUD_INCUS) {
        seedRemote(runners, registry, authStore, runner, threadId, project, workspace);
      }
      return;
    }
    seedLocal(shell, authStore, project + "-" + workspace, ownerId);
  }

  /**
   * Fallback local capture for guided sign-in: captures credentials from {@code container} into
   * {@code authStore} and records durable capture in {@link AgentAuthStore}.
   */
  static boolean captureLocal(
      Sqlite db,
      ShellExec shell,
      PersonAuthStore authStore,
      String container,
      String personId,
      String harness,
      Instant at) {
    if (shell == null
        || authStore == null
        || authStore.root() == null
        || Strings.isBlank(container)
        || Strings.isBlank(personId)
        || Strings.isBlank(harness)) {
      return false;
    }
    if (!PersonAuthMount.captureFromContainer(shell, container)) {
      return false;
    }
    return AgentAuthStore.recordCaptured(
            db, personId, harness, new FdeStore(db).logins(), authStore, at)
        .isPresent();
  }
}
