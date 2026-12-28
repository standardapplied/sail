/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.capability.IntegrationSecrets;
import ai.singlr.sail.connector.ConnectorRouter;
import ai.singlr.sail.connector.ConnectorStore;
import ai.singlr.sail.connector.OAuthAppStore;
import ai.singlr.sail.connector.OAuthTokenClient;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.IncusDocumentBackend;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.routine.RoutineGrantStore;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTriggerStore;
import ai.singlr.sail.store.ArtifactStore;
import ai.singlr.sail.store.AskStore;
import ai.singlr.sail.store.BlobStore;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.KnowledgeStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.TaskBoard;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.time.InstantSource;
import java.util.Objects;

/** Real Sail store bundle shared across host-side company action scopes. */
public record CompanyStores(
    ChannelStore channels,
    ThreadStore threads,
    ThreadMessages messages,
    TaskStore tasks,
    TaskBoard taskBoard,
    InboxStore inbox,
    AskStore asks,
    InstantSource clock,
    RoutineGrantStore grants,
    ConnectorRouter connectors,
    ArtifactStore artifacts,
    DocumentBackend documents,
    KnowledgeStore knowledge,
    FdeStore fdes,
    RoutineStore routines,
    RoutineTriggerStore triggers) {

  public CompanyStores(
      ChannelStore channels,
      ThreadStore threads,
      ThreadMessages messages,
      TaskStore tasks,
      TaskBoard taskBoard,
      InboxStore inbox,
      AskStore asks,
      InstantSource clock) {
    this(
        channels, threads, messages, tasks, taskBoard, inbox, asks, clock, null, null, null, null,
        null, null, null, null);
  }

  public CompanyStores(
      ChannelStore channels,
      ThreadStore threads,
      ThreadMessages messages,
      TaskStore tasks,
      TaskBoard taskBoard,
      InboxStore inbox,
      AskStore asks,
      InstantSource clock,
      RoutineGrantStore grants) {
    this(
        channels, threads, messages, tasks, taskBoard, inbox, asks, clock, grants, null, null, null,
        null, null, null, null);
  }

  public CompanyStores(
      ChannelStore channels,
      ThreadStore threads,
      ThreadMessages messages,
      TaskStore tasks,
      TaskBoard taskBoard,
      InboxStore inbox,
      AskStore asks,
      InstantSource clock,
      RoutineGrantStore grants,
      ConnectorRouter connectors) {
    this(
        channels,
        threads,
        messages,
        tasks,
        taskBoard,
        inbox,
        asks,
        clock,
        grants,
        connectors,
        null,
        null,
        null,
        null,
        null,
        null);
  }

  public CompanyStores(
      ChannelStore channels,
      ThreadStore threads,
      ThreadMessages messages,
      TaskStore tasks,
      TaskBoard taskBoard,
      InboxStore inbox,
      AskStore asks,
      InstantSource clock,
      RoutineGrantStore grants,
      ConnectorRouter connectors,
      ArtifactStore artifacts,
      DocumentBackend documents) {
    this(
        channels,
        threads,
        messages,
        tasks,
        taskBoard,
        inbox,
        asks,
        clock,
        grants,
        connectors,
        artifacts,
        documents,
        null,
        null,
        null,
        null);
  }

  public CompanyStores(
      ChannelStore channels,
      ThreadStore threads,
      ThreadMessages messages,
      TaskStore tasks,
      TaskBoard taskBoard,
      InboxStore inbox,
      AskStore asks,
      InstantSource clock,
      RoutineGrantStore grants,
      ConnectorRouter connectors,
      ArtifactStore artifacts,
      DocumentBackend documents,
      KnowledgeStore knowledge,
      FdeStore fdes) {
    this(
        channels,
        threads,
        messages,
        tasks,
        taskBoard,
        inbox,
        asks,
        clock,
        grants,
        connectors,
        artifacts,
        documents,
        knowledge,
        fdes,
        null,
        null);
  }

  public CompanyStores {
    Objects.requireNonNull(channels, "channels");
    Objects.requireNonNull(threads, "threads");
    Objects.requireNonNull(messages, "messages");
    Objects.requireNonNull(tasks, "tasks");
    Objects.requireNonNull(taskBoard, "taskBoard");
    Objects.requireNonNull(inbox, "inbox");
    Objects.requireNonNull(asks, "asks");
    Objects.requireNonNull(clock, "clock");
  }

  /** Returns a copy of this bundle wired with {@code router} for host-side connector execution. */
  public CompanyStores withConnectors(ConnectorRouter router) {
    return new CompanyStores(
        channels, threads, messages, tasks, taskBoard, inbox, asks, clock, grants, router,
        artifacts, documents, knowledge, fdes, routines, triggers);
  }

  /** Returns a copy of this bundle wired with {@code store} for artifact publishing/uploads. */
  public CompanyStores withArtifacts(ArtifactStore store) {
    return new CompanyStores(
        channels,
        threads,
        messages,
        tasks,
        taskBoard,
        inbox,
        asks,
        clock,
        grants,
        connectors,
        store,
        documents,
        knowledge,
        fdes,
        routines,
        triggers);
  }

  /** Returns a copy of this bundle wired with {@code backend} for workspace file streaming. */
  public CompanyStores withDocuments(DocumentBackend backend) {
    return new CompanyStores(
        channels,
        threads,
        messages,
        tasks,
        taskBoard,
        inbox,
        asks,
        clock,
        grants,
        connectors,
        artifacts,
        backend,
        knowledge,
        fdes,
        routines,
        triggers);
  }

  /** Returns a copy of this bundle wired with {@code store} for shared knowledge access. */
  public CompanyStores withKnowledge(KnowledgeStore store, FdeStore fdeStore) {
    return new CompanyStores(
        channels,
        threads,
        messages,
        tasks,
        taskBoard,
        inbox,
        asks,
        clock,
        grants,
        connectors,
        artifacts,
        documents,
        store,
        fdeStore,
        routines,
        triggers);
  }

  /** Returns a copy of this bundle wired with routine and trigger stores for agent creation. */
  public CompanyStores withRoutines(RoutineStore routineStore, RoutineTriggerStore triggerStore) {
    return new CompanyStores(
        channels,
        threads,
        messages,
        tasks,
        taskBoard,
        inbox,
        asks,
        clock,
        grants,
        connectors,
        artifacts,
        documents,
        knowledge,
        fdes,
        routineStore,
        triggerStore);
  }

  /** Opens a {@link CompanyStores} bundle over {@code db}, {@code streamLog}, and {@code clock}. */
  public static CompanyStores open(Sqlite db, StreamLog streamLog, InstantSource clock) {
    return open(db, streamLog, clock, null);
  }

  /**
   * Opens a {@link CompanyStores} bundle sharing {@code sharedOAuthClient} (when provided) with the
   * HTTP API layer so connector refresh locks and delete-time evictions stay unified.
   */
  public static CompanyStores open(
      Sqlite db,
      StreamLog streamLog,
      InstantSource clock,
      OAuthTokenClient sharedOAuthClient,
      ShellExec shell,
      DocumentBackend documents) {
    var docs = documents != null ? documents : new IncusDocumentBackend(shell);
    return open(db, streamLog, clock, sharedOAuthClient).withDocuments(docs);
  }

  public static CompanyStores open(
      Sqlite db, StreamLog streamLog, InstantSource clock, OAuthTokenClient sharedOAuthClient) {
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(streamLog, "streamLog");
    Objects.requireNonNull(clock, "clock");
    var secrets = IntegrationSecrets.defaultKey();
    var connectorStore = new ConnectorStore(db, secrets, clock);
    var oauthAppStore = new OAuthAppStore(db, secrets, clock);
    var oauthClient = sharedOAuthClient != null ? sharedOAuthClient : new OAuthTokenClient(clock);
    var blobs = new BlobStore(db);
    return new CompanyStores(
        new ChannelStore(db, streamLog),
        new ThreadStore(db, streamLog),
        new ThreadMessages(db, streamLog),
        new TaskStore(db, streamLog, clock),
        new TaskBoard(db, streamLog),
        new InboxStore(db, streamLog, clock),
        new AskStore(db, streamLog),
        clock,
        new RoutineGrantStore(db, clock),
        new ConnectorRouter(connectorStore, oauthAppStore, oauthClient),
        new ArtifactStore(db, blobs, streamLog, clock),
        null,
        new KnowledgeStore(db, blobs, streamLog, clock),
        new FdeStore(db),
        new RoutineStore(db, clock),
        new RoutineTriggerStore(db, clock));
  }
}
