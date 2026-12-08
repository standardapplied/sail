/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.SpecStore;
import ai.singlr.sail.store.SyncConflicts;
import java.util.Map;

/**
 * The full control-plane surface served over the web API by {@link ApiRouter}. Extends {@link
 * LocalLaneOperations} so the in-container local-socket surface is one shared contract, and adds
 * the host and web lanes: project lifecycle, dispatch, snapshots, agent status, run control,
 * events, reviews, and sync administration.
 */
public interface Operations extends LocalLaneOperations {

  SyncStatus syncStatus();

  /** The chats this box holds ({@link ChatHost}). */
  ChatHost chats();

  /** The caller's own chats in a workspace, read from their logs alone ({@link ChatListing}). */
  ChatListing chatListing();

  /**
   * The FDE this box stands for, as the role rule that resolves its credentials reads it: whom
   * operating the box answers to. Null on a box that names none.
   */
  String boxFde();

  SyncReport sync(SyncRequest request) throws Exception;

  /**
   * The open conflict on {@code id}, or {@code null}. A blank {@code type} is accepted only while
   * the id names a single conflict; an id parked under several types is refused naming them.
   */
  SyncConflicts.Conflict conflict(String type, String id);

  ProjectFiles projectFiles(String project);

  Result<ReviewListResponse> reviewsForSpec(String specId);

  Result<ReviewDetailResponse> reviewDetail(String reviewId);

  Result<ReviewApproveResponse> approveReview(String reviewId);

  Result<FindingDismissResponse> dismissFinding(String reviewId, String findingId);

  Result<HealthResponse> health();

  /** Lists every project on this node with its container status. */
  Result<ProjectListResponse> projects();

  /** The org-wide FDE roster, sorted by handle — a member-tier read backed by the synced roster. */
  Result<FdesResponse> fdes();

  Result<AgentsResponse> agents();

  Result<ProjectResponse> project(String project);

  /** Project {@code project}'s definition and the tag of each of its sections. */
  Result<ProjectDefinitionResponse> projectDefinition(String project);

  /** Creates the project the definition {@code document} names, refused when one exists. */
  Result<ProjectDefinitionResponse> createProject(Map<String, Object> document);

  /**
   * Writes {@code value} as section {@code section} of project {@code project}'s definition, only
   * over the section {@code ifMatch}, its tag, names when given; {@code null} unsets it.
   */
  Result<ProjectDefinitionResponse> writeProjectSection(
      String project, String section, Object value, String ifMatch);

  /** Returns the two-hop SSH target (server jump + container) for a running project. */
  Result<ConnectResponse> connect(String project);

  Result<SpecsResponse> specs(String project);

  Result<SpecResponse> spec(String project, String specId);

  Result<DispatchResponse> dispatch(String project, DispatchRequest request, String localHandle);

  /** Lists the project's container snapshots with the source each name's prefix encodes. */
  Result<SnapshotListResponse> snapshots(String project);

  /** Lists the project's workspaces on this box, its own container first, as Incus has them. */
  Result<WorkspaceListResponse> workspaces(String project);

  /**
   * Makes workspace {@code name} of {@code project}, the caller's own, from its current template.
   */
  /** Project {@code project}'s template, as {@link TemplateResponse} says it. */
  Result<TemplateResponse> template(String project);

  /**
   * Builds project {@code project}'s template as the caller, with their own git tokens, or joins
   * the build under way: answered once it started, or at once when its version is current.
   */
  Result<TemplateResponse> buildTemplate(String project);

  /**
   * Opens a template edit session on project {@code project} as the caller, or answers the one
   * already open.
   */
  Result<TemplateEditResponse> editTemplate(String project);

  /** Saves an open template edit session on project {@code project} with {@code note}. */
  Result<TemplateResponse> saveTemplate(String project, String note);

  /** Discards an open template edit session on project {@code project}. */
  Result<TemplateResponse> discardTemplate(String project);

  Result<WorkspaceCreateResponse> createWorkspace(String project, String name);

  /** Starts workspace {@code name} of {@code project}, the caller's or, for an admin, anyone's. */
  Result<WorkspaceChangeResponse> startWorkspace(String project, String name);

  /**
   * What can start in workspace {@code name} of {@code project} for the caller, who may enter it as
   * {@link #startWorkspace} may: each harness, its modes and the login it starts signed in with, or
   * why it does not start, in the forms this runner opens, a terminal only with its door ({@code
   * terminal}); whether the workspace holds each harness's own sign-in only when asked ({@code
   * signIns}), since reading it runs each harness's status in the workspace.
   */
  Result<AgentOffersResponse> workspaceAgents(
      String project, String name, boolean terminal, boolean signIns);

  /** Stops workspace {@code name} of {@code project}, as {@link #startWorkspace} may. */
  Result<WorkspaceChangeResponse> stopWorkspace(String project, String name);

  /**
   * Deletes workspace {@code name} of {@code project}, as {@link #startWorkspace} may: refused when
   * it holds work, or cannot be read, unless {@code force}.
   */
  Result<WorkspaceChangeResponse> deleteWorkspace(String project, String name, boolean force);

  /**
   * Accepts an async restore of the container to {@code label}: validation and the live-run gate
   * run inline, the mutation completes in the background and reports via {@code snapshot_restored}.
   * Refused while any run is live on this box's container — a restore discards its work.
   */
  Result<SnapshotActionResponse> restoreSnapshot(String project, String label, String localHandle);

  /** Accepts an async snapshot delete; completion is reported via {@code snapshot_deleted}. */
  Result<SnapshotActionResponse> deleteSnapshot(String project, String label);

  /**
   * The project's agent status: every local running run (scoped by {@code localHandle} so a synced
   * foreign run is never probed on this box) plus the single-session fields the one-run common case
   * has always shown.
   */
  Result<AgentStatusResponse> agentStatus(String project, String localHandle);

  /**
   * The morning-after report for {@code project}'s agent on this box. {@code localHandle} scopes
   * the "latest run" it summarizes to a run that executed here, so a run adopted from another box
   * via sync never stands in for this box's own work.
   */
  Result<AgentReportResponse> agentReport(String project, String localHandle);

  /** Lists runs, org-wide (synced) and optionally scoped to a project and/or spec. */
  Result<RunListResponse> runs(String project, String spec);

  /** One run's metadata, including the {@code node} that executed it. */
  Result<RunDetailResponse> run(String runId);

  /**
   * Tails a run's log, but only when the run executed on this box: {@code localHandle} is compared
   * to the run's {@code node} and a mismatch returns a structured {@code run_on_other_node} refusal
   * rather than a foreign box's local file. Never tails the wrong execution's bytes.
   */
  Result<RunLogResponse> runLog(String runId, int tail, String localHandle);

  /** Stops a run, but only when it is executing on this box (same provenance guard as the log). */
  Result<StopRunResponse> stopRun(String runId, String localHandle);

  /**
   * The spec's durable event history from this box's audit store, oldest first: RECORD-class events
   * only, at most {@code limit} rows, and — when {@code since} is non-null — only rows with an
   * event id strictly greater than it (the gap-fill cursor after an SSE reconnect). {@code since}
   * null means the newest {@code limit} rows. A spec with no events answers an empty list, never
   * 404. The record is node-local: events published on another box never land in this store, so the
   * fleet-consistent room content remains the synced stores (messages, reviews, runs).
   */
  Result<SpecEventsResponse> specEvents(String specId, Long since, int limit);

  /** Returns per-subscriber + bus stats for {@code /v1/events/stats}. */
  Result<EventBusStatsResponse> eventBusStats();

  /** Drafts a follow-up spec from the open findings of a spec's latest non-superseded review. */
  Result<FollowupSpecResponse> createFollowupSpec(String specId, FollowupCreateRequest request);

  Result<GlobalSpecHistoryResponse> globalSpecHistory(String specId);

  /**
   * What spec {@code specId}'s change took, as this box's rows record it ({@link SpecMeasures}).
   */
  Result<SpecMeasures> specMeasures(String specId);

  /**
   * A client's focus heartbeat: the caller's view of {@code conversation} is focused, with input in
   * the last minute. Records the caller's minute in it when the caller is a person ({@link
   * ai.singlr.sail.store.AttentionStore#attend}); a conversation the caller may not read is one
   * that is not there (M6).
   */
  Result<AttentionResponse> attend(String conversation);

  /**
   * The doors to a person's harness logins: the caller's own, and another person's to list or
   * remove for whoever manages people. No container lane reaches them.
   */
  LoginOperations logins();

  /** The doors to a person's own passkeys. No agent or container lane reaches them. */
  PasskeyOperations passkeys();

  /** The doors to a person's own preferences. No agent or container lane reaches them. */
  PreferenceOperations preferences();

  /**
   * The measures of the specs {@code filter} lists, done between {@code doneSince} and {@code
   * doneUntil} (dates, either blank) by this box's record, with their medians and 90th percentiles.
   */
  Result<SpecMeasuresList> listMeasures(
      SpecStore.SpecFilter filter, String doneSince, String doneUntil);

  Result<GlobalSpecRestoredResponse> restoreGlobalSpec(String specId, SpecRestoreRequest request);

  /**
   * Erases specs everywhere, or rehearses doing so; see {@code GlobalSpecOperations#prune}. The
   * HTTP lane only: no agent reaches it.
   */
  Result<PruneReport> pruneSpecs(PruneRequest request);

  Result<RoomMembersResponse> roomMembers(String roomId);

  Result<SpecMessagesResponse> roomMessages(String roomId, String before, String after, int limit);

  Result<SpecMessageResponse> postRoomMessage(
      String roomId, SpecMessageRequest request, String authorHandle);

  Result<EngageResponse> addRoomMember(String roomId, EngageRequest request, String localHandle);

  Result<DisengageResponse> removeRoomMember(String roomId, String localHandle);

  Result<RoomDetailResponse> createRoom(RoomCreateRequest request, String localHandle);

  Result<RoomsListResponse> rooms(String project);

  Result<RoomDetailResponse> room(String roomId);

  Result<RoomDeletedResponse> deleteRoom(String roomId);
}
