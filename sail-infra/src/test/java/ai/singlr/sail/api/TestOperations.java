/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.util.List;
import java.util.Map;

class TestOperations implements Operations {

  static final String BOX_HANDLE = "uday";

  @Override
  public ChatHost chats() {
    throw new UnsupportedOperationException();
  }

  @Override
  public ChatListing chatListing() {
    throw new UnsupportedOperationException();
  }

  @Override
  public String boxFde() {
    return BOX_HANDLE;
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
  public Result<ProjectResponse> project(String project) {
    return Result.success(new ProjectResponse(project, "running", null));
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
    return Result.success(
        new WorkspaceChangeResponse(
            new ai.singlr.sail.engine.Workspaces.Changed(
                project,
                name,
                project + "-" + name,
                ai.singlr.sail.engine.Workspaces.Change.DELETED,
                null)));
  }
}
