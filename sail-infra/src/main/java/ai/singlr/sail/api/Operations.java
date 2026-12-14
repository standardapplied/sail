/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import java.util.Map;

/** The control-plane surface served over the web API by {@link ApiRouter}. */
public interface Operations {

  /** The chats this box holds ({@link ChatHost}). */
  ChatHost chats();

  /** The caller's own chats in a workspace, read from their logs alone ({@link ChatListing}). */
  ChatListing chatListing();

  /**
   * The FDE this box stands for, as the role rule that resolves its credentials reads it: whom
   * operating the box answers to. Null on a box that names none.
   */
  String boxFde();

  ProjectFiles projectFiles(String project);

  SkillOperations skills();

  Result<HealthResponse> health();

  /** Lists every project on this node with its container status. */
  Result<ProjectListResponse> projects();

  /** The FDE roster, sorted by handle. */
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

  /** Lists the project's workspaces on this box, its own container first, as Incus has them. */
  Result<WorkspaceListResponse> workspaces(String project);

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
   * The doors to a person's harness logins: the caller's own, and another person's to list or
   * remove for whoever manages people.
   */
  LoginOperations logins();

  /** The doors to a person's own passkeys. */
  PasskeyOperations passkeys();

  /** The doors to a person's own preferences. */
  PreferenceOperations preferences();
}
