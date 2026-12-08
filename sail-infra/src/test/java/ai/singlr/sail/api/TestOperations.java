/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.config.SpecStatus;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Actors;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.MessageStore;
import ai.singlr.sail.store.RunStore;
import ai.singlr.sail.store.SpecStore;
import ai.singlr.sail.store.SyncConflicts;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;

class TestOperations implements Operations {

  @Override
  public ChangeFeed changes() {
    return ChangeFeed.NONE;
  }

  @Override
  public SyncReport sync(SyncRequest request) throws Exception {
    throw new UnsupportedOperationException();
  }

  @Override
  public SyncStatus syncStatus() {
    throw new UnsupportedOperationException();
  }

  @Override
  public ChatHost chats() {
    throw new UnsupportedOperationException();
  }

  @Override
  public ChatListing chatListing() {
    throw new UnsupportedOperationException();
  }

  @Override
  public List<SyncConflicts.Conflict> conflicts() {
    throw new UnsupportedOperationException();
  }

  @Override
  public SyncConflicts.Conflict conflict(String type, String id) {
    throw new UnsupportedOperationException();
  }

  @Override
  public String conflictMergeTemplate(String type, String id) {
    throw new UnsupportedOperationException();
  }

  @Override
  public SyncConflicts.Conflict resolveConflict(String type, String id, Resolution resolution) {
    throw new UnsupportedOperationException();
  }

  @Override
  public ProjectFiles projectFiles(String project) {
    throw new UnsupportedOperationException();
  }

  @Override
  public SkillOperations skills() {
    throw new UnsupportedOperationException();
  }

  @Override
  public StackOperations stack() {
    throw new UnsupportedOperationException();
  }

  @Override
  public LoginOperations logins() {
    throw new UnsupportedOperationException();
  }

  @Override
  public PasskeyOperations passkeys() {
    throw new UnsupportedOperationException();
  }

  @Override
  public PreferenceOperations preferences() {
    throw new UnsupportedOperationException();
  }

  static final String RUN_CREDENTIAL = "sailrun_test";
  static final String PRINCIPAL = "claude/abc123";
  static final String OWNER = "uday";
  static final String BOX_CREDENTIAL = "sailbox_test";
  static final String ROOM_RUN_CREDENTIAL = "sailroom_test";
  static final String INVITE_RUN_CREDENTIAL = "sailinvite_test";
  static final String BOX_HANDLE = "uday";

  @Override
  public String boxFde() {
    return BOX_HANDLE;
  }

  @Override
  public Optional<Actor> boxActorForCredential(String credential) {
    if (!BOX_CREDENTIAL.equals(credential)) {
      return Operations.super.boxActorForCredential(credential);
    }
    return Optional.of(new Actor(BOX_HANDLE, Role.MEMBER, Actor.Lane.CONTAINER));
  }

  /** Every run here acts for an active member FDE, so its lane decides its role. */
  @Override
  public Optional<Actor> runActor(RunStore.RunRow run) {
    return Optional.of(Actors.principalOf(run));
  }

  @Override
  public Optional<RunStore.RunRow> runForCredential(String credential) {
    if (ROOM_RUN_CREDENTIAL.equals(credential)) {
      return Optional.of(roomRun("run-2", "room"));
    }
    if (INVITE_RUN_CREDENTIAL.equals(credential)) {
      return Optional.of(roomRun("run-3", "invite"));
    }
    if (!RUN_CREDENTIAL.equals(credential)) {
      return Operations.super.runForCredential(credential);
    }
    return Optional.of(
        new RunStore.RunRow(
            "run-1",
            "acme",
            "auth",
            "node-a",
            "build",
            "claude-code",
            "feat/auth",
            "task",
            null,
            null,
            "running",
            null,
            null,
            null,
            Instant.EPOCH,
            null,
            List.of(),
            null,
            PRINCIPAL,
            OWNER));
  }

  private static RunStore.RunRow roomRun(String id, String role) {
    return new RunStore.RunRow(
        id,
        "acme",
        null,
        "node-a",
        role,
        "claude-code",
        null,
        "chat",
        null,
        null,
        "running",
        null,
        null,
        null,
        Instant.EPOCH,
        null,
        List.of(),
        null,
        PRINCIPAL,
        OWNER,
        null,
        null,
        null,
        null,
        "lounge",
        null,
        null,
        null,
        null,
        null,
        null,
        null);
  }

  @Override
  public Result<HealthResponse> health() {
    return Result.success(new HealthResponse("ok"));
  }

  @Override
  public Result<ProjectListResponse> projects() {
    return Result.success(
        new ProjectListResponse(List.of(new ProjectListItemView("acme", "running", null))));
  }

  @Override
  public Result<FdesResponse> fdes() {
    return Result.success(new FdesResponse(List.of()));
  }

  @Override
  public Result<AgentsResponse> agents() {
    return Result.success(new AgentsResponse(List.of()));
  }

  @Override
  public Result<RoomMembersResponse> roomMembers(String roomId) {
    return Result.success(new RoomMembersResponse(List.of()));
  }

  @Override
  public Result<RoomDetailResponse> createRoom(RoomCreateRequest request, String localHandle) {
    return Result.failure(ErrorCode.COMMAND_FAILED, "not supported in this fake");
  }

  @Override
  public Result<RoomsListResponse> rooms(String project) {
    return Result.success(new RoomsListResponse(List.of(), null, null));
  }

  @Override
  public Result<RoomDetailResponse> room(String roomId) {
    return Result.failure(ErrorCode.ROOM_NOT_FOUND, "no rooms in this fake");
  }

  @Override
  public Result<RoomDeletedResponse> deleteRoom(String roomId) {
    return Result.failure(ErrorCode.COMMAND_FAILED, "not supported in this fake");
  }

  @Override
  public Result<SpecMessagesResponse> roomMessages(
      String roomId, String before, String after, int limit) {
    return Result.success(
        new SpecMessagesResponse(
            roomId,
            List.of(
                SpecMessageView.from(
                    new MessageStore.MessageRow(
                        "01900000-0000-7000-8000-000000000001",
                        roomId,
                        PRINCIPAL,
                        "hello",
                        null,
                        Instant.parse("2026-07-28T00:00:00Z"),
                        "1-a",
                        null,
                        MessageStore.Mark.PLAIN)))));
  }

  @Override
  public Result<SpecMessageResponse> postRoomMessage(
      String roomId, SpecMessageRequest request, String authorHandle) {
    return Result.success(
        new SpecMessageResponse(
            SpecMessageView.from(
                new MessageStore.MessageRow(
                    "01900000-0000-7000-8000-000000000001",
                    roomId,
                    authorHandle,
                    request.body(),
                    request.replyTo(),
                    Instant.parse("2026-07-28T00:00:00Z"),
                    "1-a",
                    null,
                    request.mark()))));
  }

  @Override
  public Result<EngageResponse> addRoomMember(
      String roomId, EngageRequest request, String localHandle) {
    return Result.success(
        new EngageResponse(request.agent(), request.mode() == null ? "full" : request.mode()));
  }

  @Override
  public Result<DisengageResponse> removeRoomMember(String roomId, String localHandle) {
    return Result.success(new DisengageResponse(null));
  }

  @Override
  public Result<ProjectResponse> project(String project) {
    return Result.success(new ProjectResponse(project, "running", null, null, null));
  }

  @Override
  public Result<ProjectDefinitionResponse> projectDefinition(String project) {
    return Result.success(
        new ProjectDefinitionResponse(
            project, "{\"name\": \"" + project + "\"}", Map.of(), null, null));
  }

  @Override
  public Result<ProjectDefinitionResponse> createProject(Map<String, Object> document) {
    return projectDefinition(String.valueOf(document.get("name")));
  }

  @Override
  public Result<ProjectDefinitionResponse> writeProjectSection(
      String project, String section, Object value, String ifMatch) {
    return projectDefinition(project);
  }

  @Override
  public Result<ConnectResponse> connect(String project) {
    return Result.success(
        new ConnectResponse(project, "203.0.113.7", "uday", "10.171.87.10", "dev", true));
  }

  @Override
  public Result<SpecsResponse> specs(String project) {
    return Result.success(
        new SpecsResponse(
            project,
            List.of(),
            new SpecSummaryView(0, 0, 0, 0, 0),
            new BoardSummaryView(new SpecSummaryView(0, 0, 0, 0, 0), 0, 0, null)));
  }

  @Override
  public Result<SpecResponse> spec(String project, String specId) {
    return Result.success(
        new SpecResponse(
            project,
            new SpecView(
                specId, "Spec", "pending", null, List.of(), List.of(), null, null, null, null, true,
                false, List.of()),
            "specs/" + specId + "/spec.md",
            true,
            "content"));
  }

  @Override
  public Result<DispatchResponse> dispatch(
      String project, DispatchRequest request, String localHandle) {
    return Result.success(
        new DispatchResponse(
            project,
            true,
            null,
            new DispatchedSpecView(
                request.specId(), "Spec", "in_progress", request.repos(), null, null, null, null),
            null,
            "",
            false,
            request.restart()));
  }

  @Override
  public Result<SnapshotListResponse> snapshots(String project) {
    return Result.success(new SnapshotListResponse(List.of()));
  }

  @Override
  public Result<WorkspaceListResponse> workspaces(String project) {
    return Result.success(new WorkspaceListResponse(project, List.of()));
  }

  @Override
  public Result<TemplateResponse> template(String project) {
    return Result.failure(ErrorCode.NOT_FOUND, "no templates here");
  }

  @Override
  public Result<TemplateResponse> buildTemplate(String project) {
    return Result.failure(ErrorCode.NOT_FOUND, "no templates here");
  }

  @Override
  public Result<TemplateEditResponse> editTemplate(String project) {
    return Result.failure(ErrorCode.NOT_FOUND, "no templates here");
  }

  @Override
  public Result<TemplateResponse> saveTemplate(String project, String note) {
    return Result.failure(ErrorCode.NOT_FOUND, "no templates here");
  }

  @Override
  public Result<TemplateResponse> discardTemplate(String project) {
    return Result.failure(ErrorCode.NOT_FOUND, "no templates here");
  }

  @Override
  public Result<WorkspaceCreateResponse> createWorkspace(String project, String name) {
    return Result.failure(ErrorCode.NOT_FOUND, "no workspaces here");
  }

  @Override
  public Result<WorkspaceChangeResponse> startWorkspace(String project, String name) {
    return Result.failure(ErrorCode.NOT_FOUND, "no workspaces here");
  }

  @Override
  public Result<AgentOffersResponse> workspaceAgents(
      String project, String name, boolean terminal, boolean signIns) {
    return Result.failure(ErrorCode.NOT_FOUND, "no workspaces here");
  }

  @Override
  public Result<WorkspaceChangeResponse> stopWorkspace(String project, String name) {
    return Result.failure(ErrorCode.NOT_FOUND, "no workspaces here");
  }

  @Override
  public Result<WorkspaceChangeResponse> deleteWorkspace(
      String project, String name, boolean force) {
    return Result.failure(ErrorCode.NOT_FOUND, "no workspaces here");
  }

  @Override
  public Result<SnapshotActionResponse> restoreSnapshot(
      String project, String label, String localHandle) {
    return Result.success(new SnapshotActionResponse(project, label, "restore", "accepted"));
  }

  @Override
  public Result<SnapshotActionResponse> deleteSnapshot(String project, String label) {
    return Result.success(new SnapshotActionResponse(project, label, "delete", "accepted"));
  }

  @Override
  public Result<AgentStatusResponse> agentStatus(String project, String localHandle) {
    return Result.success(
        new AgentStatusResponse(project, false, null, null, null, null, null, List.of()));
  }

  @Override
  public Result<RunListResponse> runs(String project, String spec) {
    return Result.success(new RunListResponse(project, spec, List.of()));
  }

  @Override
  public Result<RunDetailResponse> run(String runId) {
    return Result.success(
        new RunDetailResponse(
            new RunView(
                runId,
                "acme",
                "auth",
                "node-a",
                "build",
                "claude-code",
                "feat/auth",
                null,
                "running",
                "t0",
                null,
                null,
                "/home/dev/.sail/runs/" + runId + "/agent.log",
                null,
                null,
                null,
                null,
                null,
                null,
                null,
                null,
                null)));
  }

  @Override
  public Result<RunLogResponse> runLog(String runId, int tail, String localHandle) {
    return Result.success(new RunLogResponse(runId, List.of(), null));
  }

  @Override
  public Result<StopRunResponse> stopRun(String runId, String localHandle) {
    return Result.success(new StopRunResponse(runId, false, null, null, false));
  }

  @Override
  public Result<AgentReportResponse> agentReport(String project, String localHandle) {
    return Result.success(
        new AgentReportResponse(
            project,
            "No session",
            null,
            null,
            null,
            null,
            List.of(),
            0,
            null,
            false,
            null,
            null,
            false,
            null));
  }

  @Override
  public Result<EventPublishResponse> publishEvent(Event event) {
    return Result.success(new EventPublishResponse(1L, event.toMap()));
  }

  @Override
  public Result<SpecEventsResponse> specEvents(String specId, Long since, int limit) {
    return Result.success(new SpecEventsResponse(specId, since, limit, 0, List.of()));
  }

  @Override
  public Result<EventBusStatsResponse> eventBusStats() {
    return Result.success(new EventBusStatsResponse(0L, 0L, List.of()));
  }

  @Override
  public Result<GlobalSpecsListResponse> globalSpecs(SpecStore.SpecFilter filter) {
    return Result.success(new GlobalSpecsListResponse(List.of(), 0));
  }

  @Override
  public Result<GlobalSpecDetailResponse> globalSpec(String specId) {
    return Result.success(
        new GlobalSpecDetailResponse(
            new GlobalSpecView(
                specId,
                "test-project",
                "Test",
                "pending",
                null,
                null,
                null,
                null,
                null,
                0,
                List.of(),
                List.of(),
                null,
                null,
                null,
                "",
                "",
                null,
                null),
            null,
            null,
            0,
            null));
  }

  @Override
  public Result<FollowupSpecResponse> createFollowupSpec(
      String specId, FollowupCreateRequest request) {
    return Result.success(
        new FollowupSpecResponse(
            new GlobalSpecView(
                specId + "-followup",
                "test-project",
                "Address review findings: Test",
                "draft",
                null,
                null,
                null,
                null,
                null,
                3,
                List.of(),
                List.of(),
                null,
                null,
                Actor.current().handle(),
                "",
                "",
                Actor.current().handle(),
                null),
            specId,
            "r1",
            2));
  }

  @Override
  public Result<GlobalSpecCreatedResponse> createGlobalSpec(SpecCreateRequest request) {
    return Result.success(
        new GlobalSpecCreatedResponse(
            new GlobalSpecView(
                request.id(),
                request.project(),
                request.title(),
                request.status(),
                null,
                null,
                null,
                null,
                null,
                0,
                List.of(),
                List.of(),
                null,
                null,
                null,
                "",
                "",
                null,
                null)));
  }

  @Override
  public Result<GlobalSpecUpdatedResponse> updateGlobalSpec(
      String specId, SpecUpdateRequest request) {
    return Result.success(
        new GlobalSpecUpdatedResponse(
            new GlobalSpecView(
                specId,
                "test-project",
                "Updated",
                "pending",
                null,
                null,
                null,
                null,
                null,
                0,
                List.of(),
                List.of(),
                null,
                null,
                null,
                "",
                "",
                null,
                null)));
  }

  @Override
  public Result<GlobalSpecDeletedResponse> deleteGlobalSpec(String specId) {
    return Result.success(new GlobalSpecDeletedResponse(specId));
  }

  @Override
  public Result<GlobalSpecContentResponse> globalSpecContent(String specId) {
    return Result.success(new GlobalSpecContentResponse(specId, "", ""));
  }

  @Override
  public Result<GlobalSpecContentResponse> setGlobalSpecContent(
      String specId, SpecContentRequest request) {
    return Result.success(new GlobalSpecContentResponse(specId, request.body(), request.plan()));
  }

  @Override
  public Result<RunInboxResponse> runInbox(String runId) {
    return Result.success(
        new RunInboxResponse(
            runId,
            "auth",
            List.of(
                new SpecMessageView(
                    "01900000-0000-7000-8000-000000000002",
                    "auth",
                    "uday",
                    "please also update the docs",
                    null,
                    "2026-07-28T00:01:00Z",
                    false,
                    false)),
            false));
  }

  @Override
  public Result<RunAckResponse> ackRunMessages(String runId, List<String> delivered) {
    return Result.success(new RunAckResponse(runId, delivered.size()));
  }

  @Override
  public Result<RunSessionResponse> recordRunSession(
      String runId, String sessionId, String source, String transcriptPath) {
    return Result.success(new RunSessionResponse(runId, sessionId, source));
  }

  @Override
  public Result<RoomConversationResponse> recordRoomConversation(
      String roomId, String agent, String sessionId, String source, String transcriptPath) {
    return Result.success(new RoomConversationResponse(roomId, sessionId, agent));
  }

  @Override
  public Result<GlobalSpecHistoryResponse> globalSpecHistory(String specId) {
    return Result.success(new GlobalSpecHistoryResponse(specId, List.of()));
  }

  @Override
  public Result<GlobalSpecDetailResponse> measuredSpec(String specId) {
    return globalSpec(specId);
  }

  @Override
  public Result<SpecMeasures> specMeasures(String specId) {
    return Result.success(
        SpecMeasures.of(
            new MeasureRows(
                specId,
                SpecStatus.PENDING,
                "box",
                new SpecStore.Recorded(
                    null, null, null, new SpecStore.KeptRuns(0, 0, 0, 0, 0, 0, 0, 0, 0, 0), false),
                MeasureRows.Seen.all(List.of()),
                List.of(),
                MeasureRows.Seen.all(List.of()),
                List.of(),
                null)));
  }

  @Override
  public Result<AttentionResponse> attend(String conversation) {
    return Result.success(
        new AttentionResponse(conversation, Instant.parse("2026-11-13T09:00:00Z"), true));
  }

  @Override
  public Result<SpecMeasuresList> listMeasures(
      SpecStore.SpecFilter filter, String doneSince, String doneUntil) {
    return Result.success(
        SpecMeasuresList.of(List.of(), SpecMeasuresList.Window.parse(doneSince, doneUntil)));
  }

  @Override
  public Result<PruneReport> pruneSpecs(PruneRequest request) {
    return Result.success(
        new PruneReport(request.dryRun(), false, 0, 0, 0, 0, 0, 0, 0, 0, 0, List.of()));
  }

  @Override
  public Result<GlobalSpecRestoredResponse> restoreGlobalSpec(
      String specId, SpecRestoreRequest request) {
    return Result.success(
        new GlobalSpecRestoredResponse(
            GlobalSpecView.from(
                new SpecStore.SpecRow(
                    specId,
                    "proj",
                    "t",
                    SpecStatus.fromWire("pending"),
                    null,
                    null,
                    null,
                    null,
                    null,
                    0,
                    null,
                    null,
                    null,
                    null,
                    List.of(),
                    List.of())),
            request.rev()));
  }

  @Override
  public Result<GlobalBoardResponse> globalBoard(String project) {
    return Result.success(
        new GlobalBoardResponse(new SpecStore.BoardSummary(0, 0, 0, 0, 0, 0, 0, 0, null), 0));
  }

  @Override
  public Result<ReviewListResponse> reviewsForSpec(String specId) {
    var stage = new StageView("s1", "security", "agent", "passed", "codex", "t1", "t2", 0, null);
    var review =
        new ReviewView("r1", specId, 1, "passed", "t0", "t1", null, null, null, List.of(stage));
    return Result.success(new ReviewListResponse(specId, List.of(review)));
  }

  @Override
  public Result<ReviewDetailResponse> reviewDetail(String reviewId) {
    var stage = new StageView("s1", "security", "agent", "passed", "codex", "t1", "t2", 0, null);
    var review =
        new ReviewView(reviewId, "spec", 1, "passed", "t0", "t1", null, null, null, List.of(stage));
    return Result.success(new ReviewDetailResponse(review, List.of()));
  }

  @Override
  public Result<ReviewApproveResponse> approveReview(String reviewId) {
    return Result.success(new ReviewApproveResponse(reviewId, true));
  }

  @Override
  public Result<FindingDismissResponse> dismissFinding(String reviewId, String findingId) {
    return Result.success(new FindingDismissResponse(findingId, true));
  }
}
