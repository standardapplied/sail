/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.BoxIdentity;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.IncusDocumentBackend;
import ai.singlr.sail.engine.IncusPortalDialer;
import ai.singlr.sail.engine.PortalDialer;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.engine.SnapshotBackend;
import ai.singlr.sail.engine.SnapshotManager;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.runner.CompositeDocumentBackend;
import ai.singlr.sail.runner.CompositePortalDialer;
import ai.singlr.sail.runner.CompositeSnapshotBackend;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.store.CheckpointStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.ThreadStore;
import java.util.Objects;

/**
 * Dependency bundle wiring Native Portals, ZFS Checkpoints and Workspace Document Redline Diff onto
 * {@link SailApiServer}, plus the shared owner-and-provenance guard for running thread computers.
 */
public final class PortalsAndDocs {

  record RunningComputer(ThreadStore.Computer computer, String container, long seq) {}

  private final PortalService portals;
  private final CheckpointService checkpoints;
  private final DocumentDiffService documents;

  PortalsAndDocs(
      PortalService portals, CheckpointService checkpoints, DocumentDiffService documents) {
    this.portals = Objects.requireNonNull(portals, "portals");
    this.checkpoints = Objects.requireNonNull(checkpoints, "checkpoints");
    this.documents = Objects.requireNonNull(documents, "documents");
  }

  public static PortalsAndDocs onTheBox(
      MessagingRouter.Stores stores, MessagingRouter.Turns turns, ShellExec shell, RoleRule roles) {
    return onTheBox(stores, turns, shell, roles, null);
  }

  public static PortalsAndDocs onTheBox(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      ShellExec shell,
      RoleRule roles,
      RunnerRegistry runnerRegistry) {
    DocumentBackend docs = new IncusDocumentBackend(shell);
    PortalDialer dialer = new IncusPortalDialer();
    SnapshotBackend snapshots = new SnapshotManager(shell);
    if (runnerRegistry != null) {
      docs = new CompositeDocumentBackend(docs, stores.runners(), runnerRegistry);
      dialer = new CompositePortalDialer(dialer, stores.runners(), runnerRegistry);
      snapshots = new CompositeSnapshotBackend(snapshots, stores.runners(), runnerRegistry);
    }
    return of(stores, turns, docs, dialer, snapshots, roles, PortalTokens.random(stores.clock()));
  }

  static PortalsAndDocs of(MessagingRouter.Stores stores, MessagingRouter.Turns turns) {
    return onTheBox(
        stores, turns, new ShellExecutor(false), new RoleRule(BoxIdentity::handle, stores.fdes()));
  }

  static PortalsAndDocs of(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      DocumentBackend backend,
      PortalDialer dialer,
      SnapshotBackend snapshots,
      RoleRule roles,
      PortalTokens tokens) {
    var checkpointStore = new CheckpointStore(stores.db(), stores.clock());
    var portalService =
        new PortalService(stores, turns, backend, tokens, new PortalProxy(dialer), roles);
    var checkpointService =
        new CheckpointService(stores, checkpointStore, snapshots, backend, turns);
    var documentService = new DocumentDiffService(stores, turns, checkpointStore, backend);
    return new PortalsAndDocs(portalService, checkpointService, documentService);
  }

  PortalService portals() {
    return portals;
  }

  CheckpointService checkpoints() {
    return checkpoints;
  }

  DocumentDiffService documents() {
    return documents;
  }

  /**
   * Verifies that {@code personId} owns {@code threadId}, that its computer is running, and that
   * the underlying workspace container is still held for this owner/thread ({@link
   * MessagingRouter.Turns#holds}).
   */
  static RunningComputer requireRunning(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      String personId,
      String threadId,
      String notOwner,
      String notRunning) {
    var owned = stores.computers().owned(personId, threadId, notOwner);
    var computer = owned.value().computer();
    if (computer == null
        || !computer.present()
        || computer.state() != ComputerStore.State.RUNNING) {
      throw new MessagingConflictException(notRunning);
    }
    if (!turns.holds(
        personId, computer.project(), computer.workspace(), computer.shared() ? null : threadId)) {
      throw new MessagingConflictException(ThreadComputers.GONE);
    }
    return new RunningComputer(computer, containerName(computer), owned.seq());
  }

  static String containerName(ThreadStore.Computer computer) {
    return containerName(computer.project(), computer.workspace());
  }

  static String containerName(String project, String workspace) {
    return Workspaces.DEFAULT.equals(workspace) ? project : project + "-" + workspace;
  }
}
