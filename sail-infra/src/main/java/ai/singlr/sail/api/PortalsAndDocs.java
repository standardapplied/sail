/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.engine.BoxIdentity;
import ai.singlr.sail.engine.DirectContainerDialer;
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
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadStore;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Dependency bundle wiring Native Portals, ZFS Checkpoints and Workspace Document Redline Diff onto
 * {@link SailApiServer}, plus the shared owner-and-provenance guard for running thread computers.
 */
public final class PortalsAndDocs {

  record RunningComputer(ThreadStore.Computer computer, String container, long seq) {}

  private final PortalService portals;
  private final CheckpointService checkpoints;
  private final DocumentDiffService documents;
  private final DocumentBackend backend;

  PortalsAndDocs(
      PortalService portals,
      CheckpointService checkpoints,
      DocumentDiffService documents,
      DocumentBackend backend) {
    this.portals = Objects.requireNonNull(portals, "portals");
    this.checkpoints = Objects.requireNonNull(checkpoints, "checkpoints");
    this.documents = Objects.requireNonNull(documents, "documents");
    this.backend = Objects.requireNonNull(backend, "backend");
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
    return onTheBox(stores, turns, shell, roles, runnerRegistry, null);
  }

  public static PortalsAndDocs onTheBox(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      ShellExec shell,
      RoleRule roles,
      RunnerRegistry runnerRegistry,
      String portalDomain) {
    DocumentBackend docs = new IncusDocumentBackend(shell);
    PortalDialer dialer = new DirectContainerDialer(shell, new IncusPortalDialer(), stores.clock());
    SnapshotBackend snapshots = new SnapshotManager(shell);
    if (runnerRegistry != null) {
      docs = new CompositeDocumentBackend(docs, stores.runners(), runnerRegistry);
      dialer = new CompositePortalDialer(dialer, stores.runners(), runnerRegistry);
      snapshots = new CompositeSnapshotBackend(snapshots, stores.runners(), runnerRegistry);
    }
    return of(
        stores,
        turns,
        docs,
        dialer,
        snapshots,
        roles,
        PortalTokens.derivedFrom(IntegrationSecrets.defaultKey(), stores.clock()),
        portalDomain);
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
      PortalTokens tokens,
      String portalDomain) {
    var checkpointStore = new CheckpointStore(stores.db(), stores.clock());
    var pool = new PortalConnectionPool(dialer, stores.clock());
    var portalService =
        new PortalService(
            stores,
            turns,
            backend,
            tokens,
            new PortalProxy(
                pool, PortalProxy.MAX_REQUEST_BODY_BYTES, PortalProxy.DEFAULT_HEADER_TIMEOUT),
            roles,
            portalDomain);
    var checkpointService =
        new CheckpointService(stores, checkpointStore, snapshots, backend, turns);
    var documentService = new DocumentDiffService(stores, turns, checkpointStore, backend);
    return new PortalsAndDocs(portalService, checkpointService, documentService, backend);
  }

  /** Creates a pure-JDK NIO {@link PortalTcpDoor} sharing this bundle's portal pool and auth. */
  public PortalTcpDoor createTcpDoor(
      java.net.InetSocketAddress bindAddress, List<String> apiOrigins, RateLimitGate rateLimits) {
    return new PortalTcpDoor(
        bindAddress,
        portals,
        portals.proxy().pool(),
        portals.portalDomain(),
        apiOrigins,
        rateLimits);
  }

  /** Evicts all pooled sockets and cached bridge IPs for {@code containerName}. */
  public void evictContainer(String containerName) {
    portals.proxy().pool().evictContainer(containerName);
  }

  /**
   * Invalidates cached container IPs and keep-alive sockets when a thread's computer changes state.
   * Resolves {@code (project, workspace)} from {@code thread_computers} and any remembered mapping
   * because {@code computer.changed} wire payloads intentionally omit container identifiers.
   */
  public void onStreamEvent(StreamLog.Event event) {
    if (event != null
        && event.type() == StreamLog.EventType.COMPUTER_CHANGED
        && event.threadId() != null) {
      portals.evictThread(event.threadId());
    }
  }

  /** Closes any idle keep-alive portal sockets held by this bundle. */
  public void closePool() {
    portals.proxy().close();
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

  DocumentBackend backend() {
    return backend;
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

  /** Updates the cached {@code computer.changed_files} counter when the backend reports one. */
  static void refreshChangedFiles(
      MessagingRouter.Stores stores, String threadId, DocumentBackend backend, String container) {
    updateChangedFiles(stores, threadId, backend.changedFileCount(container));
  }

  /** Persists a precomputed {@code computer.changed_files} count when present. */
  static void updateChangedFiles(
      MessagingRouter.Stores stores, String threadId, Optional<Integer> count) {
    count.ifPresent(value -> stores.computers().setChangedFiles(threadId, value));
  }

  static String containerName(ThreadStore.Computer computer) {
    return containerName(computer.project(), computer.workspace());
  }

  static String containerName(String project, String workspace) {
    return Workspaces.DEFAULT.equals(workspace) ? project : project + "-" + workspace;
  }
}
