/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.auth.Passkeys;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.Engagement;
import ai.singlr.sail.config.EngagementMode;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.Roster;
import ai.singlr.sail.config.Spec;
import ai.singlr.sail.config.SpecCatalog;
import ai.singlr.sail.config.SpecStatus;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.AgentReporter;
import ai.singlr.sail.engine.AgentSession;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.harness.SessionForm;
import ai.singlr.sail.harness.SignIn;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.ChangeLog;
import ai.singlr.sail.store.Erasure;
import ai.singlr.sail.store.LoginStore;
import ai.singlr.sail.store.MessageStore;
import ai.singlr.sail.store.ReviewStore;
import ai.singlr.sail.store.RoomStore;
import ai.singlr.sail.store.RunStore;
import ai.singlr.sail.store.SpecStore;
import ai.singlr.sail.store.WebauthnCredentialStore;
import java.time.Duration;
import java.time.Instant;
import java.util.Comparator;
import java.util.EnumSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.stream.Stream;

record HealthResponse(String status) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("status", status);
    return m;
  }
}

/**
 * A terminal ticket: presented within its life as the {@code Hello} token of one connection to the
 * terminal host at {@code address}, it admits that connection for what it was issued for.
 */
record TicketResponse(String ticket, String address, String expiresAt) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("ticket", ticket);
    m.put("address", address);
    m.put("expires_at", expiresAt);
    return m;
  }
}

/**
 * The sessions in one workspace the caller holds: the terminals they may attach to and their own
 * chats ({@link ChatListing}), in one list, newest first, then by name. {@code writer} is who holds
 * a terminal's keyboard, blank for no one.
 */
record WorkspaceSessionsResponse(List<Session> sessions, List<ChatListing.Row> chats)
    implements Mappable {

  /** A session as the listing says it, whatever its form. */
  interface Listed extends Mappable {
    String name();

    Instant createdAt();
  }

  /** No session listed. */
  static final WorkspaceSessionsResponse NONE = new WorkspaceSessionsResponse(List.of(), List.of());

  /** The listing's order: newest first, then by name. */
  static final Comparator<Listed> NEWEST =
      Comparator.comparing(Listed::createdAt).reversed().thenComparing(Listed::name);

  /**
   * One terminal session: {@code writer} holds its keyboard (blank for no one), {@code command} is
   * what it runs ({@code ["bash", "-l"]} for the login shell, the harness's own command for an
   * agent, never what started it), {@code agent} the harness it runs with its name as a person
   * reads it (null for a command), and {@code endedReason} the host's words for its end, null while
   * it lives.
   */
  record Session(
      String name,
      boolean live,
      int attached,
      String writer,
      String opener,
      List<String> command,
      PtyMessage.Agent agent,
      Instant createdAt,
      String endedReason)
      implements Listed {
    static Session of(PtyMessage.SessionInfo info) {
      return new Session(
          info.name(),
          info.live(),
          info.attached(),
          info.writerFde(),
          info.opener(),
          info.command(),
          info.agent(),
          DateTimeUtils.ofMillis(info.createdAtMillis()),
          Strings.isBlank(info.endedReason()) ? null : info.endedReason());
    }

    @Override
    public Map<String, Object> toMap() {
      var m = new LinkedHashMap<String, Object>();
      m.put("name", name);
      m.put("form", SessionForm.TERMINAL.wire());
      m.put("live", live);
      m.put("attached", attached);
      m.put("writer", writer);
      m.put("opener", opener);
      m.put("command", command);
      m.put(
          "agent",
          agent.none()
              ? null
              : WorkspaceSessionsResponse.agent(
                  agent.harness(), agent.mode(), agent.inside(), agent.signIn()));
      m.put("created_at", DateTimeUtils.format(createdAt));
      if (endedReason != null) m.put("ended_reason", endedReason);
      return m;
    }
  }

  /** The terminals listed, with the caller's {@code chats} beside them. */
  WorkspaceSessionsResponse with(List<ChatListing.Row> chats) {
    return new WorkspaceSessionsResponse(sessions, chats);
  }

  /**
   * The agent a session runs: its harness, as a person reads its name, its mode and its login, and
   * whether it runs the harness's own sign-in ({@code sign_in}), which is a chat's and never a tab
   * of the person's.
   */
  static Map<String, Object> agent(String harness, String mode, boolean inside, boolean signIn) {
    return Map.of(
        "harness",
        harness,
        "display",
        Harnesses.displayName(harness),
        "mode",
        mode,
        "login",
        inside ? "inside" : "stored",
        "sign_in",
        signIn);
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put(
        "sessions",
        Stream.concat(sessions.stream(), chats.stream())
            .sorted(NEWEST)
            .map(Listed::toMap)
            .toList());
    return m;
  }
}

/**
 * Who the caller is, and the version of this control plane: an app built from a release follows its
 * server's release, as the two speak one terminal wire only within a release.
 */
record WhoamiResponse(
    String fde,
    String name,
    String displayName,
    String email,
    String role,
    List<String> capabilities,
    String version)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("fde", fde);
    m.put("name", name);
    m.put("display_name", displayName);
    m.put("email", email);
    m.put("role", role);
    m.put("capabilities", capabilities);
    m.put("version", version);
    return m;
  }
}

/**
 * One FDE of the roster. {@code scope} is the projects main lets it see, named only to an admin
 * reader and null for everyone else: {@code all}, or {@code granted} with its {@code projects}.
 */
record FdeSummaryView(
    String handle, String displayName, String email, String role, ProjectScope scope)
    implements Mappable {

  FdeSummaryView(String handle, String displayName, String email, String role) {
    this(handle, displayName, email, role, null);
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("handle", handle);
    m.put("display_name", displayName);
    m.put("email", email);
    m.put("role", role);
    if (scope != null) {
      m.put("scope", scope.unrestricted() ? "all" : "granted");
      if (!scope.unrestricted()) {
        m.put("projects", List.copyOf(scope.projects()));
      }
    }
    return m;
  }
}

record FdesResponse(List<FdeSummaryView> fdes) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("fdes", fdes);
    return m;
  }
}

/**
 * A project as the list shows it: its own container's status, and its template's state ({@link
 * TemplateBuildService.State}), absent where this box keeps no templates.
 */
record ProjectListItemView(String name, String containerStatus, TemplateBuildService.State template)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("name", name);
    m.put("container_status", containerStatus);
    if (template != null) {
      m.put("template", template.wire());
    }
    return m;
  }
}

record ProjectListResponse(List<ProjectListItemView> projects) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("projects", projects);
    m.put("total", projects.size());
    return m;
  }
}

record ConnectResponse(
    String project,
    String serverIp,
    String serverUser,
    String containerIp,
    String containerUser,
    boolean workstationKeySet)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("project", project);
    m.put("server_ip", serverIp);
    m.put("server_user", serverUser);
    m.put("container_ip", containerIp);
    m.put("container_user", containerUser);
    m.put("workstation_key_set", workstationKeySet);
    return m;
  }
}

/**
 * Body of {@code GET /v1/projects/{p}}. {@code homeRoom} is the reader's home room id in the
 * project, whether or not an apply has created it yet; both it and {@code member} are absent from a
 * project whose definition names no agent.
 */
record ProjectResponse(
    String name,
    String containerStatus,
    AgentConfigView agent,
    ProjectDefinition.Member member,
    String homeRoom)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("name", name);
    m.put("container_status", containerStatus);
    m.put("agent", agent);
    if (member != null) m.put("member", member.toMap());
    if (homeRoom != null) m.put("home_room", homeRoom);
    return m;
  }
}

/**
 * A project's definition as the API serves it: the document, and each section's tag, which a client
 * names in {@code If-Match} to write only over the section it read.
 */
record ProjectDefinitionResponse(
    String name, String document, Map<String, String> tags, String updatedBy, String updatedAt)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("name", name);
    m.put("definition", YamlUtil.parseMap(document));
    m.put("tags", new LinkedHashMap<>(tags));
    m.put("updated_by", updatedBy);
    m.put("updated_at", updatedAt);
    return m;
  }
}

record AgentConfigView(String type, boolean autoBranch) implements Mappable {
  static AgentConfigView from(ProjectDefinition config) {
    var agent = config.agent();
    return new AgentConfigView(agent.type(), agent.autoBranch());
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("type", type);
    m.put("auto_branch", autoBranch);
    return m;
  }
}

record SpecsResponse(
    String name, List<SpecView> specs, SpecSummaryView counts, BoardSummaryView summary)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("name", name);
    m.put("specs", specs);
    m.put("counts", counts);
    m.put("summary", summary);
    return m;
  }
}

record SpecResponse(
    String name, SpecView spec, String specPath, boolean contentAvailable, String content)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("name", name);
    m.put("spec", spec);
    m.put("spec_path", specPath);
    m.put("content_available", contentAvailable);
    m.put("content", content);
    return m;
  }
}

record DispatchRequest(
    String specId, String mode, boolean dryRun, List<String> repos, boolean restart) {
  DispatchRequest(String specId, String mode, boolean dryRun) {
    this(specId, mode, dryRun, List.of());
  }

  DispatchRequest(String specId, String mode, boolean dryRun, List<String> repos) {
    this(specId, mode, dryRun, repos, false);
  }

  DispatchRequest {
    mode = Strings.isBlank(mode) ? "background" : mode;
    repos = repos == null ? List.of() : List.copyOf(repos);
  }
}

record DispatchResponse(
    String name,
    boolean dispatched,
    String reason,
    DispatchedSpecView spec,
    AgentStatusView agent,
    String workspace,
    boolean branchCreated,
    boolean restarted)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("name", name);
    m.put("dispatched", dispatched);
    m.put("reason", reason);
    m.put("spec", spec);
    m.put("agent", agent);
    m.put("workspace", workspace);
    m.put("branch_created", branchCreated);
    m.put("restarted", restarted);
    return m;
  }
}

record AgentStatusResponse(
    String name,
    boolean agentRunning,
    Integer pid,
    String task,
    String startedAt,
    String branch,
    String logPath,
    List<AgentRunView> runs)
    implements Mappable {
  static AgentStatusResponse from(
      String name, AgentSession.SessionInfo info, List<AgentRunView> runs) {
    return new AgentStatusResponse(
        name,
        info != null && info.running() || runs.stream().anyMatch(AgentRunView::running),
        info != null ? info.pid() : null,
        info != null ? info.task() : null,
        info != null ? info.startedAt() : null,
        info != null ? info.branch() : null,
        info != null ? info.logPath() : null,
        runs);
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("name", name);
    m.put("agent_running", agentRunning);
    m.put("pid", pid);
    m.put("task", task);
    m.put("started_at", startedAt);
    m.put("branch", branch);
    m.put("log_path", logPath);
    m.put("runs", runs.stream().map(AgentRunView::toMap).toList());
    return m;
  }
}

/** One running run of the project, probed live on its own recorded unit. */
record AgentRunView(
    String runId,
    String specId,
    String branch,
    boolean running,
    Integer pid,
    String startedAt,
    String logPath)
    implements Mappable {
  static AgentRunView from(RunStore.RunRow run, AgentSession.SessionInfo info) {
    return new AgentRunView(
        run.id(),
        run.specId(),
        run.branch(),
        info != null && info.running(),
        info != null ? info.pid() : null,
        DateTimeUtils.format(run.startedAt()),
        run.logPath());
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("run_id", runId);
    m.put("spec_id", specId);
    m.put("branch", branch);
    m.put("running", running);
    m.put("pid", pid);
    m.put("started_at", startedAt);
    m.put("log_path", logPath);
    return m;
  }
}

record AgentReportResponse(
    String name,
    String sessionStatus,
    String startedAt,
    String endedAt,
    String duration,
    String branch,
    List<SpecView> specs,
    int commitsSinceLaunch,
    Long lastCommitMinutesAgo,
    boolean guardrailTriggered,
    String guardrailReason,
    String guardrailAction,
    boolean rolledBack,
    String rollbackSnapshot)
    implements Mappable {
  static AgentReportResponse from(AgentReporter.Report report) {
    return new AgentReportResponse(
        report.name(),
        report.sessionStatus(),
        report.startedAt(),
        report.endedAt(),
        report.duration(),
        report.branch(),
        report.specs().stream().map(spec -> SpecView.from(report.specs(), spec)).toList(),
        report.commitCount(),
        report.lastCommitMinutesAgo() >= 0 ? report.lastCommitMinutesAgo() : null,
        report.guardrailTriggered(),
        report.guardrailReason(),
        report.guardrailAction(),
        report.rolledBack(),
        report.rollbackSnapshot());
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("name", name);
    m.put("session_status", sessionStatus);
    m.put("started_at", startedAt);
    m.put("ended_at", endedAt);
    m.put("duration", duration);
    m.put("branch", branch);
    m.put("specs", specs);
    m.put("commits_since_launch", commitsSinceLaunch);
    m.put("last_commit_minutes_ago", lastCommitMinutesAgo);
    m.put("guardrail_triggered", guardrailTriggered);
    m.put("guardrail_reason", guardrailReason);
    m.put("guardrail_action", guardrailAction);
    m.put("rolled_back", rolledBack);
    m.put("rollback_snapshot", rollbackSnapshot);
    return m;
  }
}

record SpecView(
    String id,
    String title,
    String status,
    String assignee,
    List<String> dependsOn,
    List<String> repos,
    String agent,
    String model,
    String reasoningEffort,
    String branch,
    boolean ready,
    boolean blocked,
    List<String> unmetDependencies)
    implements Mappable {
  static SpecView from(List<Spec> specs, Spec spec) {
    return new SpecView(
        spec.id(),
        spec.title(),
        spec.status().wire(),
        spec.assignee(),
        spec.dependsOn(),
        spec.repos(),
        spec.agent(),
        spec.model(),
        spec.reasoningEffort(),
        spec.branch(),
        SpecCatalog.isReady(specs, spec),
        SpecCatalog.isBlocked(specs, spec),
        SpecCatalog.unmetDependencies(specs, spec));
  }

  public SpecView {
    dependsOn = dependsOn == null ? List.of() : List.copyOf(dependsOn);
    repos = repos == null ? List.of() : List.copyOf(repos);
    unmetDependencies = unmetDependencies == null ? List.of() : List.copyOf(unmetDependencies);
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("id", id);
    m.put("title", title);
    m.put("status", status);
    m.put("assignee", assignee);
    m.put("depends_on", dependsOn);
    m.put("repos", repos);
    m.put("agent", agent);
    m.put("model", model);
    m.put("reasoning_effort", reasoningEffort);
    m.put("branch", branch);
    m.put("ready", ready);
    m.put("blocked", blocked);
    m.put("unmet_dependencies", unmetDependencies);
    return m;
  }
}

record DispatchedSpecView(
    String id,
    String title,
    String status,
    List<String> repos,
    String agent,
    String model,
    String reasoningEffort,
    String branch)
    implements Mappable {
  static DispatchedSpecView from(Spec spec, String branch) {
    return new DispatchedSpecView(
        spec.id(),
        spec.title(),
        SpecStatus.IN_PROGRESS.wire(),
        spec.repos(),
        spec.agent(),
        spec.model(),
        spec.reasoningEffort(),
        Strings.isNotBlank(branch) ? branch : null);
  }

  public DispatchedSpecView {
    repos = repos == null ? List.of() : List.copyOf(repos);
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("id", id);
    m.put("title", title);
    m.put("status", status);
    m.put("repos", repos);
    m.put("agent", agent);
    m.put("model", model);
    m.put("reasoning_effort", reasoningEffort);
    m.put("branch", branch);
    return m;
  }
}

record AgentStatusView(
    String type,
    String mode,
    boolean running,
    Integer pid,
    String task,
    String startedAt,
    String branch,
    String logPath)
    implements Mappable {
  static AgentStatusView from(String type, String mode, AgentSession.SessionInfo info) {
    return new AgentStatusView(
        type,
        mode,
        info != null && info.running(),
        info != null ? info.pid() : null,
        info != null ? info.task() : null,
        info != null ? info.startedAt() : null,
        info != null ? info.branch() : null,
        info != null ? info.logPath() : null);
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("type", type);
    m.put("mode", mode);
    m.put("running", running);
    m.put("pid", pid);
    m.put("task", task);
    m.put("started_at", startedAt);
    m.put("branch", branch);
    m.put("log_path", logPath);
    return m;
  }
}

record SpecSummaryView(int pending, int inProgress, int review, int awaitingMerge, int done)
    implements Mappable {
  static SpecSummaryView from(Map<String, Integer> counts) {
    return new SpecSummaryView(
        counts.getOrDefault(SpecStatus.PENDING.wire(), 0),
        counts.getOrDefault(SpecStatus.IN_PROGRESS.wire(), 0),
        counts.getOrDefault(SpecStatus.REVIEW.wire(), 0),
        counts.getOrDefault(SpecStatus.AWAITING_MERGE.wire(), 0),
        counts.getOrDefault(SpecStatus.DONE.wire(), 0));
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("pending", pending);
    m.put("in_progress", inProgress);
    m.put("review", review);
    m.put("awaiting_merge", awaitingMerge);
    m.put("done", done);
    return m;
  }
}

record BoardSummaryView(
    SpecSummaryView counts, int readyCount, int blockedCount, String nextReadyId)
    implements Mappable {
  static BoardSummaryView from(SpecCatalog.Summary summary) {
    return new BoardSummaryView(
        SpecSummaryView.from(summary.counts()),
        summary.readyCount(),
        summary.blockedCount(),
        summary.nextReadyId());
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("counts", counts);
    m.put("ready_count", readyCount);
    m.put("blocked_count", blockedCount);
    m.put("next_ready_id", nextReadyId);
    return m;
  }
}

record ErrorResponse(ApiError error) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("error", error);
    return m;
  }
}

record EventPublishResponse(long id, Map<String, Object> event) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("id", id);
    m.put("event", event);
    return m;
  }
}

record SpecEventsResponse(
    String spec, Long since, int limit, int returned, List<Map<String, Object>> events)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("spec", spec);
    if (since != null) {
      m.put("since", since);
    }
    m.put("limit", limit);
    m.put("returned", returned);
    m.put("events", events);
    return m;
  }
}

record EventBusStatsResponse(
    long published, long rejectedSubscribers, List<SubscriberStatsView> subscribers)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("published", published);
    m.put("rejected_subscribers", rejectedSubscribers);
    m.put("subscribers", subscribers);
    return m;
  }
}

record SubscriberStatsView(String name, int capacity, int depth, long dropped) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("name", name);
    m.put("capacity", capacity);
    m.put("depth", depth);
    m.put("dropped", dropped);
    return m;
  }
}

record SpecCreateRequest(
    String id,
    String project,
    String title,
    String status,
    String assignee,
    String agent,
    String model,
    String reasoningEffort,
    String branch,
    int priority,
    List<String> dependsOn,
    List<String> repos,
    String body,
    String plan,
    String roomId) {

  @SuppressWarnings("unchecked")
  static SpecCreateRequest fromMap(Map<String, Object> map) {
    return new SpecCreateRequest(
        (String) map.get("id"),
        (String) map.get("project"),
        (String) map.get("title"),
        (String) map.getOrDefault("status", "draft"),
        (String) map.get("assignee"),
        (String) map.get("agent"),
        (String) map.get("model"),
        (String) map.get("reasoning_effort"),
        (String) map.get("branch"),
        map.containsKey("priority") ? ((Number) map.get("priority")).intValue() : 0,
        map.containsKey("depends_on") ? (List<String>) map.get("depends_on") : List.of(),
        map.containsKey("repos") ? (List<String>) map.get("repos") : List.of(),
        (String) map.get("body"),
        (String) map.get("plan"),
        (String) map.get("room_id"));
  }
}

record SpecUpdateRequest(
    String project,
    String title,
    String status,
    String assignee,
    String agent,
    String model,
    String reasoningEffort,
    String branch,
    Integer priority,
    List<String> dependsOn,
    List<String> repos,
    String wake,
    boolean force) {

  @SuppressWarnings("unchecked")
  static SpecUpdateRequest fromMap(Map<String, Object> map) {
    return new SpecUpdateRequest(
        (String) map.get("project"),
        (String) map.get("title"),
        (String) map.get("status"),
        (String) map.get("assignee"),
        (String) map.get("agent"),
        (String) map.get("model"),
        (String) map.get("reasoning_effort"),
        (String) map.get("branch"),
        map.containsKey("priority") ? ((Number) map.get("priority")).intValue() : null,
        map.containsKey("depends_on") ? (List<String>) map.get("depends_on") : null,
        map.containsKey("repos") ? (List<String>) map.get("repos") : null,
        (String) map.get("wake"),
        Boolean.TRUE.equals(map.get("force")));
  }
}

record FollowupCreateRequest(String id) {
  static FollowupCreateRequest fromMap(Map<String, Object> map) {
    return new FollowupCreateRequest((String) map.get("id"));
  }
}

record FollowupSpecResponse(
    GlobalSpecView spec, String sourceSpecId, String reviewId, int findingCount)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("spec", spec.toMap());
    m.put("source_spec_id", sourceSpecId);
    m.put("review_id", reviewId);
    m.put("finding_count", findingCount);
    return m;
  }
}

record SpecContentRequest(String body, String plan) {
  static SpecContentRequest fromMap(Map<String, Object> map) {
    return new SpecContentRequest((String) map.get("body"), (String) map.get("plan"));
  }
}

record SpecRestoreRequest(String rev) {
  static SpecRestoreRequest fromMap(Map<String, Object> map) {
    return new SpecRestoreRequest((String) map.get("rev"));
  }
}

/** Body of {@code POST /v1/rooms/{id}/members}: the agent to seat and the one mode choice. */
record EngageRequest(String agent, String mode, String model, boolean snapshot) {
  static EngageRequest fromMap(Map<String, Object> map) {
    return new EngageRequest(
        (String) map.get("agent"),
        (String) map.get("mode"),
        (String) map.get("model"),
        Boolean.TRUE.equals(map.get("snapshot")));
  }
}

/** Response of {@code POST /v1/rooms/{id}/members}: the recorded membership. */
record EngageResponse(String agent, String mode) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("agent", agent);
    m.put("mode", mode);
    return m;
  }
}

/** Response of {@code POST /v1/specs/{id}/disengage}: who left, or nothing if nobody was there. */
record DisengageResponse(String agent) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    if (agent != null) m.put("agent", agent);
    m.put("disengaged", agent != null);
    return m;
  }
}

/**
 * Body of {@code POST /v1/rooms}. {@code member}, when present, is seated in the same write that
 * creates the room, so a refused member leaves no room behind.
 */
record RoomCreateRequest(
    String id, String project, String title, String wake, EngageRequest member) {
  RoomCreateRequest(String id, String project, String title, String wake) {
    this(id, project, title, wake, null);
  }

  @SuppressWarnings("unchecked")
  static RoomCreateRequest fromMap(Map<String, Object> map) {
    var member = (Map<String, Object>) map.get("member");
    return new RoomCreateRequest(
        (String) map.get("id"),
        (String) map.get("project"),
        (String) map.get("title"),
        (String) map.get("wake"),
        member == null ? null : EngageRequest.fromMap(member));
  }
}

/** One room as the API renders it: identity, conversation state, and its attached specs. */
record RoomView(
    String id,
    String project,
    String title,
    String assignee,
    String wake,
    String effectiveWake,
    List<Engagement> members,
    List<String> specIds,
    String createdBy,
    String createdAt,
    String updatedAt,
    String updatedBy)
    implements Mappable {

  static RoomView from(RoomStore.RoomRow row, List<String> specIds) {
    var members = Roster.fromJson(row.roster()).members();
    return new RoomView(
        row.id(),
        row.project(),
        row.title(),
        row.assignee(),
        row.wake(),
        RoomWakePolicy.effectiveMode(row.wake(), members.size()),
        members,
        specIds,
        row.createdBy(),
        DateTimeUtils.format(row.createdAt()),
        DateTimeUtils.format(row.updatedAt()),
        row.updatedBy());
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("id", id);
    m.put("project", project);
    m.put("title", title);
    if (assignee != null) m.put("assignee", assignee);
    if (wake != null) m.put("wake", wake);
    m.put("effective_wake", effectiveWake);
    m.put("members", members.stream().map(GlobalSpecView::engagementMap).toList());
    m.put("spec_ids", specIds);
    if (createdBy != null) m.put("created_by", createdBy);
    m.put("created_at", createdAt);
    m.put("updated_at", updatedAt);
    if (updatedBy != null) m.put("updated_by", updatedBy);
    return m;
  }
}

/** Response of {@code GET /v1/rooms}: every room, decorated with conversation activity. */
record RoomsListResponse(
    List<RoomView> rooms, Map<String, String> latestByRoom, Map<String, String> openQuestions)
    implements Mappable {
  RoomsListResponse {
    latestByRoom = latestByRoom == null ? Map.of() : latestByRoom;
    openQuestions = openQuestions == null ? Map.of() : openQuestions;
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("rooms", rooms.stream().map(view -> item(view, latestByRoom, openQuestions)).toList());
    m.put("count", rooms.size());
    return m;
  }

  /**
   * The fields of a room in a list that are derived from other rows, which the change feed leaves
   * out: the specs living in it (from the spec rows whose room is this room), its newest message's
   * time and the question it waits on (from the messages said in it). A client of the feed derives
   * them from the rows it holds.
   */
  static final Set<String> DERIVED =
      Set.of("spec_ids", "last_activity_at", "needs_reply", "question_message_id");

  /** {@code view} as the change feed serves it: its list shape, less {@link #DERIVED}. */
  static Map<String, Object> fed(RoomView view) {
    var one = item(view, Map.of(), Map.of());
    one.keySet().removeAll(DERIVED);
    return one;
  }

  /**
   * {@code view} as the list shows it: with its newest message's time and the question it waits on,
   * from {@code latestByRoom} and {@code openQuestions}. The one shape of a room in a list.
   */
  static Map<String, Object> item(
      RoomView view, Map<String, String> latestByRoom, Map<String, String> openQuestions) {
    var one = view.toMap();
    var latest = latestByRoom.get(view.id());
    if (latest != null) one.put("last_activity_at", latest);
    var question = openQuestions.get(view.id());
    one.put("needs_reply", question != null);
    if (question != null) one.put("question_message_id", question);
    return one;
  }
}

/** Response of {@code POST /v1/rooms} and {@code GET /v1/rooms/{id}}: one decorated room. */
record RoomDetailResponse(RoomView room, String lastActivityAt, String questionMessageId)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = room.toMap();
    if (lastActivityAt != null) m.put("last_activity_at", lastActivityAt);
    m.put("needs_reply", questionMessageId != null);
    if (questionMessageId != null) m.put("question_message_id", questionMessageId);
    return m;
  }
}

/** Response of {@code DELETE /v1/rooms/{id}}: the tombstoned room. */
record RoomDeletedResponse(String id) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("id", id);
    m.put("deleted", true);
    return m;
  }
}

/** Response of {@code GET /v1/rooms/{id}/members}: the room's roster, room-first. */
record RoomMembersResponse(List<Engagement> members) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("members", members.stream().map(GlobalSpecView::engagementMap).toList());
    m.put("count", members.size());
    return m;
  }
}

/** One member mode an agent does or does not support, with the seam-declared reason when not. */
record AgentModeView(String mode, boolean supported, String reason) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("mode", mode);
    m.put("supported", supported);
    if (reason != null) {
      m.put("reason", reason);
    }
    return m;
  }
}

/**
 * One installable agent CLI, for {@code GET /v1/agents}: its member-mode support, declared at the
 * {@link Harness} seam (read only is offered only where the harness enforces it, and full only
 * where Sail starts runs on the harness at all, each refusal travelling so a client greys the
 * option out in the launch gate's words), and its two ways in, as {@link HarnessWaysIn} says them.
 */
record AgentView(Harness harness) implements Mappable {
  List<AgentModeView> modes() {
    var refusal = harness.readOnlyRefusal();
    var runs = harness.runRefusal();
    return List.of(
        new AgentModeView(EngagementMode.READ_ONLY.wire(), refusal.isEmpty(), refusal.orElse(null)),
        new AgentModeView(EngagementMode.FULL.wire(), runs.isEmpty(), runs.orElse(null)));
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("name", harness.yamlName());
    m.put("display_name", harness.displayName());
    m.put("modes", modes());
    var ways = new HarnessWaysIn(harness);
    m.put("sign_in", ways.signIn());
    m.put("kinds", ways.kinds());
    return m;
  }
}

/** Every agent CLI Sail knows, for {@code GET /v1/agents}. */
record AgentsResponse(List<AgentView> agents) implements Mappable {
  static AgentsResponse known() {
    return new AgentsResponse(Harnesses.all().stream().map(AgentView::new).toList());
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("agents", agents);
    return m;
  }
}

/**
 * A harness's two ways in, as every route that names a harness says them: its own sign-in, which a
 * person makes inside a session of it ({@code sign_in}: its name, how it goes, and what a person
 * must do first that the line cannot hold, {@code more}, said only where there is something), and
 * the kinds of key it takes ({@code kinds}: each one's name, label and how to make one).
 */
record HarnessWaysIn(Harness harness) {
  Map<String, Object> signIn() {
    var signIn = harness.signIn();
    var said = new LinkedHashMap<String, Object>();
    said.put("name", signIn.name());
    said.put("how", signIn.how().toMaps());
    if (!signIn.more().isEmpty()) {
      said.put("more", signIn.more().toMaps());
    }
    return said;
  }

  List<Map<String, Object>> kinds() {
    return harness.loginKinds().stream()
        .map(
            kind -> {
              Map<String, Object> shown = new LinkedHashMap<>();
              shown.put("kind", kind.kind());
              shown.put("label", kind.noun());
              shown.put("how", kind.howToMake().toMaps());
              return shown;
            })
        .toList();
  }
}

record SpecRevisionView(
    String rev,
    String actor,
    String recordedAt,
    String origin,
    boolean deleted,
    String peer,
    String kind)
    implements Mappable {
  static SpecRevisionView from(ChangeLog.Entry e) {
    return new SpecRevisionView(
        e.rev(),
        e.actor(),
        DateTimeUtils.format(e.recordedAt()),
        e.origin(),
        e.deleted(),
        e.peer(),
        e.kind().wire());
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("rev", rev);
    if (actor != null) m.put("actor", actor);
    m.put("recorded_at", recordedAt);
    m.put("origin", origin);
    m.put("deleted", deleted);
    if (peer != null) m.put("peer", peer);
    m.put("kind", kind);
    return m;
  }
}

/**
 * Body of {@code POST /v1/specs:prune}: what to erase, everywhere and for good, and whether only to
 * report it. Specs are chosen by {@code ids}, or by a {@code policy} — {@code archived} or {@code
 * cancelled} for longer than {@code older_than_days}, optionally in one {@code project} — or a
 * whole {@code project} goes with everything in it. {@code dry_run} is true unless the body says
 * {@code false}: a prune reports before it erases.
 */
record PruneRequest(List<String> ids, PruneRequest.Policy policy, String project, boolean dryRun) {

  /** The longest age a policy names: a century, well past anything a box has kept. */
  static final long MAX_DAYS = 36_500;

  /** Specs in one of {@code statuses} for longer than {@code olderThan}, in {@code project}. */
  record Policy(List<SpecStatus> statuses, Duration olderThan, String project) {
    static final Set<SpecStatus> PRUNABLE = EnumSet.of(SpecStatus.ARCHIVED, SpecStatus.CANCELLED);

    Policy {
      statuses = List.copyOf(statuses);
      if (statuses.isEmpty()) {
        throw new IllegalArgumentException("A prune policy names at least one status.");
      }
      for (var status : statuses) {
        if (!PRUNABLE.contains(status)) {
          throw new IllegalArgumentException(
              "Only archived and cancelled specs are pruned by policy, not "
                  + status.wire()
                  + "; name other specs by id.");
        }
      }
      Objects.requireNonNull(olderThan, "A prune policy needs an age");
      if (olderThan.isNegative()) {
        throw new IllegalArgumentException("A prune policy's age cannot be negative.");
      }
      if (project != null) {
        NameValidator.requireValidProjectName(project);
      }
    }
  }

  PruneRequest {
    ids = List.copyOf(Objects.requireNonNullElse(ids, List.of()));
    ids.forEach(NameValidator::requireValidSpecId);
    if (project != null) {
      NameValidator.requireValidProjectName(project);
    }
    var chosen = policy != null || project != null;
    if (ids.isEmpty() && !chosen) {
      throw new IllegalArgumentException(
          "Name the specs to prune (ids), a policy (statuses and older_than_days), or a project.");
    }
    if (!ids.isEmpty() && chosen) {
      throw new IllegalArgumentException(
          "Prune either the specs named by ids or by a policy or project, not both at once.");
    }
    if (policy != null && project != null) {
      throw new IllegalArgumentException(
          "A policy names its own project; prune a whole project on its own.");
    }
  }

  static PruneRequest ids(List<String> ids, boolean dryRun) {
    return new PruneRequest(ids, null, null, dryRun);
  }

  static PruneRequest project(String project, boolean dryRun) {
    return new PruneRequest(List.of(), null, project, dryRun);
  }

  static PruneRequest fromMap(Map<String, Object> map) {
    var ids = map.get("ids");
    if (ids != null && !(ids instanceof List<?>)) {
      throw new IllegalArgumentException("ids must be an array of spec ids.");
    }
    var policy = map.get("policy");
    if (policy != null && !(policy instanceof Map<?, ?>)) {
      throw new IllegalArgumentException("policy must be an object.");
    }
    var dryRun = map.get("dry_run");
    if (dryRun != null && !(dryRun instanceof Boolean)) {
      throw new IllegalArgumentException("dry_run must be true or false.");
    }
    return new PruneRequest(
        ids == null ? List.of() : texts((List<?>) ids, "ids"),
        policy == null ? null : policyFrom((Map<?, ?>) policy),
        text(map.get("project"), "project"),
        !Boolean.FALSE.equals(dryRun));
  }

  private static Policy policyFrom(Map<?, ?> map) {
    if (!(map.get("statuses") instanceof List<?> statuses)) {
      throw new IllegalArgumentException("policy.statuses must be an array of statuses.");
    }
    if (!(map.get("older_than_days") instanceof Number days)
        || days.longValue() < 0
        || days.longValue() > MAX_DAYS
        || days.doubleValue() != days.longValue()) {
      throw new IllegalArgumentException(
          "policy.older_than_days must be a whole number of days from 0 to " + MAX_DAYS + ".");
    }
    return new Policy(
        texts(statuses, "policy.statuses").stream().map(SpecStatus::fromWire).toList(),
        Duration.ofDays(days.longValue()),
        text(map.get("project"), "policy.project"));
  }

  private static List<String> texts(List<?> values, String field) {
    return values.stream().map(value -> text(value, field)).toList();
  }

  private static String text(Object value, String field) {
    if (value != null && !(value instanceof String)) {
      throw new IllegalArgumentException(field + " must be text, not " + value + ".");
    }
    return (String) value;
  }
}

/**
 * What a prune erased — or, as a dry run, would erase: the counts per kind, the events and the
 * content bytes that go with them, and every entity by type and id. On a node an applied prune is
 * {@code requested}: main erases it, and this box follows on its next sync.
 */
record PruneReport(
    boolean dryRun,
    boolean requested,
    int specs,
    int rooms,
    int messages,
    int runs,
    int reviews,
    int files,
    int projects,
    int events,
    long blobBytes,
    List<Erasure.Target> entries)
    implements Mappable {

  PruneReport {
    entries = List.copyOf(entries);
  }

  static PruneReport of(Erasure.Result result, long blobBytes, boolean dryRun, boolean requested) {
    return new PruneReport(
        dryRun,
        requested,
        result.count(Erasure.SPEC),
        result.count(Erasure.ROOM),
        result.count(Erasure.MESSAGE),
        result.count(Erasure.RUN),
        result.count(Erasure.REVIEW),
        result.count(Erasure.FILE),
        result.count(Erasure.PROJECT),
        result.events(),
        blobBytes,
        result.entities());
  }

  /** This rehearsal's counts as the report of the prune it became: applied, or asked of main. */
  PruneReport applied(boolean requested) {
    return new PruneReport(
        false, requested, specs, rooms, messages, runs, reviews, files, projects, events, blobBytes,
        entries);
  }

  /** The counts as one line, for a prompt or a dry run: {@code 2 specs, 2 rooms, …}. */
  String summary() {
    return specs
        + " specs, "
        + rooms
        + " rooms, "
        + messages
        + " messages, "
        + runs
        + " runs, "
        + reviews
        + " reviews, "
        + files
        + " files, "
        + projects
        + " projects, "
        + events
        + " events and "
        + blobBytes
        + " bytes of content";
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("dry_run", dryRun);
    m.put("requested", requested);
    m.put("specs", specs);
    m.put("rooms", rooms);
    m.put("messages", messages);
    m.put("runs", runs);
    m.put("reviews", reviews);
    m.put("files", files);
    m.put("projects", projects);
    m.put("events", events);
    m.put("blob_bytes", blobBytes);
    m.put(
        "entries",
        entries.stream().map(entry -> Map.of("type", entry.type(), "id", entry.id())).toList());
    return m;
  }
}

record GlobalSpecHistoryResponse(String specId, List<SpecRevisionView> revisions)
    implements Mappable {
  static GlobalSpecHistoryResponse from(String specId, List<ChangeLog.Entry> entries) {
    return new GlobalSpecHistoryResponse(
        specId, entries.stream().map(SpecRevisionView::from).toList());
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("spec_id", specId);
    m.put("revisions", revisions);
    m.put("total", revisions.size());
    return m;
  }
}

record GlobalSpecRestoredResponse(GlobalSpecView spec, String fromRev) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("spec", spec.toMap());
    m.put("from_rev", fromRev);
    return m;
  }
}

record GlobalSpecView(
    String id,
    String project,
    String title,
    String status,
    String assignee,
    String agent,
    String model,
    String reasoningEffort,
    String branch,
    int priority,
    List<String> dependsOn,
    List<String> repos,
    String wake,
    Map<String, Object> engagement,
    String createdBy,
    String createdAt,
    String updatedAt,
    String updatedBy,
    String roomId)
    implements Mappable {
  static GlobalSpecView from(SpecStore.SpecRow row) {
    return from(row, null);
  }

  /**
   * The view with its conversation-side fields — {@code wake} and {@code engagement} — decorated
   * from the spec's room row, their only home since the legacy spec columns retired. A null room (a
   * box without the aggregate, or a synced spec whose room has not arrived) reads as default wake
   * with nobody seated.
   */
  static GlobalSpecView from(SpecStore.SpecRow row, RoomStore.RoomRow room) {
    var spec = row.toSpec();
    return new GlobalSpecView(
        spec.id(),
        spec.project(),
        spec.title(),
        spec.status().wire(),
        spec.assignee(),
        spec.agent(),
        spec.model(),
        spec.reasoningEffort(),
        spec.branch(),
        spec.priority(),
        spec.dependsOn(),
        spec.repos(),
        room == null ? null : room.wake(),
        engagementMap(room == null ? null : Roster.fromJson(room.roster()).standing()),
        spec.createdBy(),
        DateTimeUtils.format(spec.createdAt()),
        DateTimeUtils.format(spec.updatedAt()),
        spec.updatedBy(),
        spec.roomId());
  }

  /** A room member as every view renders one: the agent, and the name its harness goes by. */
  static Map<String, Object> engagementMap(Engagement engagement) {
    if (engagement == null) {
      return null;
    }
    var m = new LinkedHashMap<String, Object>();
    m.put("agent", engagement.agent());
    m.put("agent_name", Harnesses.displayName(engagement.agent()));
    m.put("mode", engagement.mode());
    if (engagement.model() != null) m.put("model", engagement.model());
    m.put("engaged_at", engagement.engagedAt());
    return m;
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("id", id);
    m.put("project", project);
    m.put("title", title);
    m.put("status", status);
    if (assignee != null) m.put("assignee", assignee);
    if (agent != null) m.put("agent", agent);
    if (model != null) m.put("model", model);
    if (reasoningEffort != null) m.put("reasoning_effort", reasoningEffort);
    if (branch != null) m.put("branch", branch);
    m.put("priority", priority);
    if (!dependsOn.isEmpty()) m.put("depends_on", dependsOn);
    if (!repos.isEmpty()) m.put("repos", repos);
    if (wake != null) m.put("wake", wake);
    if (engagement != null) m.put("engagement", engagement);
    if (createdBy != null) m.put("created_by", createdBy);
    m.put("created_at", createdAt);
    m.put("updated_at", updatedAt);
    if (updatedBy != null) m.put("updated_by", updatedBy);
    m.put("room_id", roomId);
    return m;
  }
}

record GlobalSpecsListResponse(
    List<GlobalSpecView> specs,
    int total,
    Map<String, String> latestMessageAt,
    Map<String, String> openQuestions)
    implements Mappable {

  GlobalSpecsListResponse {
    openQuestions = openQuestions == null ? Map.of() : openQuestions;
  }

  GlobalSpecsListResponse(List<GlobalSpecView> specs, int total) {
    this(specs, total, null, null);
  }

  /**
   * Each spec's {@code last_activity_at} = max(updated_at, its room's newest message) — the one
   * activity source {@code updated_at} cannot see. A spec whose latest agent question is still
   * unanswered additionally carries {@code needs_reply} plus that question's message id. Both are
   * emitted only when the serving box has the message store, so a skewed client can detect absence
   * and fall back.
   */
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("specs", specs.stream().map(view -> item(view, latestMessageAt, openQuestions)).toList());
    m.put("total", total);
    return m;
  }

  /**
   * The fields of a spec in a list that are derived from other rows, which the change feed leaves
   * out: its room's wake and who is seated in it (from the room row), and its latest activity and
   * the question it waits on (from its room's messages, with its own {@code updated_at}). A client
   * of the feed derives them from the rows it holds.
   */
  static final Set<String> DERIVED =
      Set.of("wake", "engagement", "last_activity_at", "needs_reply", "question_message_id");

  /** {@code view} as the change feed serves it: its list shape, less {@link #DERIVED}. */
  static Map<String, Object> fed(GlobalSpecView view) {
    var spec = item(view, null, Map.of());
    spec.keySet().removeAll(DERIVED);
    return spec;
  }

  /**
   * {@code view} as the list shows it, decorated from {@code latestMessageAt} (null on a box with
   * no message store, which decorates nothing) and {@code openQuestions}: the one shape of a spec
   * in a list.
   */
  static Map<String, Object> item(
      GlobalSpecView view, Map<String, String> latestMessageAt, Map<String, String> openQuestions) {
    var spec = view.toMap();
    if (latestMessageAt == null) {
      return spec;
    }
    var message = latestMessageAt.get(view.id());
    var updated = view.updatedAt();
    spec.put(
        "last_activity_at", message != null && message.compareTo(updated) > 0 ? message : updated);
    var question = openQuestions.get(view.roomId());
    if (question != null) {
      spec.put("needs_reply", true);
      spec.put("question_message_id", question);
    }
    return spec;
  }
}

record GlobalSpecDetailResponse(
    GlobalSpecView spec,
    String body,
    String plan,
    int openFindings,
    RunSummary latestRun,
    SpecMeasures measures,
    String questionMessageId)
    implements Mappable {

  GlobalSpecDetailResponse(
      GlobalSpecView spec, String body, String plan, int openFindings, RunSummary latestRun) {
    this(spec, body, plan, openFindings, latestRun, null, null);
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    var specMap = spec.toMap();
    if (questionMessageId != null) {
      specMap.put("needs_reply", true);
      specMap.put("question_message_id", questionMessageId);
    }
    m.put("spec", specMap);
    if (body != null) m.put("body", body);
    if (plan != null) m.put("plan", plan);
    if (openFindings > 0) m.put("open_findings", openFindings);
    if (latestRun != null) m.put("latest_run", latestRun.toMap());
    if (measures != null) m.put("measures", measures.toMap());
    return m;
  }
}

record GlobalSpecCreatedResponse(GlobalSpecView spec) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("spec", spec.toMap());
    return m;
  }
}

record GlobalSpecUpdatedResponse(GlobalSpecView spec) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("spec", spec.toMap());
    return m;
  }
}

record GlobalSpecDeletedResponse(String id) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("id", id);
    m.put("deleted", true);
    return m;
  }
}

record GlobalSpecContentResponse(String specId, String body, String plan) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("spec_id", specId);
    m.put("body", body);
    m.put("plan", plan);
    return m;
  }
}

/**
 * A post to a room. A client may ask that it be a question; only sail marks a message an error, for
 * a live member's turn whose harness said it failed, so no door reads that mark off a request.
 */
record SpecMessageRequest(String body, String replyTo, MessageStore.Mark mark) {
  static SpecMessageRequest fromMap(Map<String, Object> map) {
    return of(
        map.get("body") == null ? null : map.get("body").toString(),
        map.get("reply_to") == null ? null : map.get("reply_to").toString(),
        Objects.toString(map.get("question"), "false"));
  }

  /** A client's post: a question when {@code question} reads {@code true}, plain otherwise. */
  static SpecMessageRequest of(String body, String replyTo, String question) {
    return new SpecMessageRequest(
        body,
        replyTo,
        Boolean.parseBoolean(question) ? MessageStore.Mark.QUESTION : MessageStore.Mark.PLAIN);
  }
}

record SpecMessageView(
    String id,
    String specId,
    String author,
    String body,
    String replyTo,
    String createdAt,
    boolean question,
    boolean error)
    implements Mappable {
  static SpecMessageView from(MessageStore.MessageRow row) {
    return new SpecMessageView(
        row.id(),
        row.roomId(),
        row.author(),
        row.body(),
        row.replyTo(),
        DateTimeUtils.format(row.createdAt()),
        row.question(),
        row.error());
  }

  @Override
  public Map<String, Object> toMap() {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", id);
    map.put("spec_id", specId);
    map.put("author", author);
    map.put("body", body);
    if (replyTo != null) map.put("reply_to", replyTo);
    map.put("created_at", createdAt);
    if (question) map.put("question", true);
    if (error) map.put("error", true);
    return map;
  }
}

/**
 * One stored harness login as every door shows it: whose it is, its harness, name and kind, whether
 * it is the default, when it was stored and the first eight hex digits of its value's SHA-256.
 * Never the value.
 */
record LoginView(
    String fde,
    String harness,
    String name,
    String kind,
    boolean isDefault,
    Instant storedAt,
    String fingerprint)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("fde", fde);
    m.put("harness", harness);
    m.put("name", name);
    m.put("kind", kind);
    m.put("default", isDefault);
    m.put("stored_at", DateTimeUtils.format(storedAt));
    m.put("fingerprint", fingerprint);
    return m;
  }
}

/** A person's stored logins. */
record LoginList(String fde, List<LoginView> logins) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("fde", fde);
    m.put("logins", logins.stream().map(LoginView::toMap).toList());
    return m;
  }
}

/**
 * A login a door stored, made the default or removed, with what is said once of live runs that
 * started with it ({@code note}, null when none did); no login and a note for a removal of one that
 * was not stored.
 */
record LoginResponse(LoginView login, String note) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    if (login != null) {
      m.put("login", login.toMap());
    }
    if (note != null) {
      m.put("note", note);
    }
    return m;
  }
}

/**
 * What a focus heartbeat recorded: the conversation, the minute the server stamped, and whether
 * this minute of the caller's was new, false for a caller who is not a person or a minute already
 * recorded.
 */
record AttentionResponse(String conversation, Instant minute, boolean recorded)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("conversation", conversation);
    m.put("minute", DateTimeUtils.format(minute));
    m.put("recorded", recorded);
    return m;
  }
}

record SpecMessageResponse(SpecMessageView message) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    return Map.of("message", message.toMap());
  }
}

record SpecMessagesResponse(String specId, List<SpecMessageView> messages) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var map = new LinkedHashMap<String, Object>();
    map.put("spec_id", specId);
    map.put("messages", messages);
    map.put("total", messages.size());
    return map;
  }
}

record RunInboxResponse(
    String runId, String specId, List<SpecMessageView> messages, boolean hasMore)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var map = new LinkedHashMap<String, Object>();
    map.put("run_id", runId);
    if (specId != null) {
      map.put("spec_id", specId);
    }
    map.put("messages", messages);
    map.put("has_more", hasMore);
    return map;
  }
}

record RunAckResponse(String runId, int acked) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var map = new LinkedHashMap<String, Object>();
    map.put("run_id", runId);
    map.put("acked", acked);
    return map;
  }
}

record RoomConversationResponse(String roomId, String sessionId, String agent) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var map = new LinkedHashMap<String, Object>();
    map.put("room_id", roomId);
    map.put("session_id", sessionId);
    if (agent != null) {
      map.put("agent", agent);
    }
    return map;
  }
}

record RunSessionResponse(String runId, String sessionId, String sessionSource)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var map = new LinkedHashMap<String, Object>();
    map.put("run_id", runId);
    map.put("session_id", sessionId);
    if (sessionSource != null) {
      map.put("session_source", sessionSource);
    }
    return map;
  }
}

record GlobalBoardResponse(SpecStore.BoardSummary board, int doneOpenFindings, int needsReply)
    implements Mappable {

  GlobalBoardResponse(SpecStore.BoardSummary board, int doneOpenFindings) {
    this(board, doneOpenFindings, 0);
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put(SpecStatus.DRAFT.wire(), board.draft());
    m.put(SpecStatus.PENDING.wire(), board.pending());
    m.put(SpecStatus.IN_PROGRESS.wire(), board.inProgress());
    m.put(SpecStatus.REVIEW.wire(), board.review());
    m.put(SpecStatus.AWAITING_MERGE.wire(), board.awaitingMerge());
    m.put(SpecStatus.DONE.wire(), board.done());
    m.put(SpecStatus.CANCELLED.wire(), board.cancelled());
    m.put(SpecStatus.ARCHIVED.wire(), board.archived());
    m.put("next_ready_id", board.nextReadyId());
    m.put("done_open_findings", doneOpenFindings);
    m.put("needs_reply", needsReply);
    return m;
  }
}

record ReviewListResponse(String specId, List<ReviewView> reviews) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("spec_id", specId);
    m.put("reviews", reviews);
    return m;
  }
}

record ReviewView(
    String id,
    String specId,
    int iteration,
    String status,
    String createdAt,
    String completedAt,
    String decidedBy,
    String supersededAt,
    String error,
    List<StageView> stages)
    implements Mappable {
  static ReviewView from(ReviewStore.ReviewRow row, List<StageView> stages) {
    return new ReviewView(
        row.id(),
        row.specId(),
        row.iteration(),
        row.status(),
        DateTimeUtils.format(row.createdAt()),
        DateTimeUtils.format(row.completedAt()),
        row.decidedBy(),
        DateTimeUtils.format(row.supersededAt()),
        row.error(),
        stages);
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("id", id);
    m.put("spec_id", specId);
    m.put("iteration", iteration);
    m.put("status", status);
    m.put("created_at", createdAt);
    if (completedAt != null) m.put("completed_at", completedAt);
    if (decidedBy != null) m.put("decided_by", decidedBy);
    if (supersededAt != null) m.put("superseded_at", supersededAt);
    if (error != null) m.put("error", error);
    m.put("stages", stages);
    return m;
  }
}

record StageView(
    String id,
    String name,
    String stageType,
    String status,
    String reviewer,
    String startedAt,
    String completedAt,
    int findingCount,
    String error)
    implements Mappable {
  static StageView from(ReviewStore.StageRow row, int findingCount) {
    return new StageView(
        row.id(),
        row.name(),
        row.stageType(),
        row.status(),
        row.reviewer(),
        DateTimeUtils.format(row.startedAt()),
        DateTimeUtils.format(row.completedAt()),
        findingCount,
        row.error());
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("id", id);
    m.put("name", name);
    m.put("stage_type", stageType);
    m.put("status", status);
    if (reviewer != null) m.put("reviewer", reviewer);
    if (startedAt != null) m.put("started_at", startedAt);
    if (completedAt != null) m.put("completed_at", completedAt);
    m.put("finding_count", findingCount);
    if (error != null) m.put("error", error);
    return m;
  }
}

record ReviewDetailResponse(ReviewView review, List<Map<String, Object>> findings)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("review", review.toMap());
    m.put("findings", findings);
    return m;
  }
}

record ReviewApproveResponse(String reviewId, boolean approved) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("review_id", reviewId);
    m.put("approved", approved);
    return m;
  }
}

record FindingDismissResponse(String findingId, boolean dismissed) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("finding_id", findingId);
    m.put("dismissed", dismissed);
    return m;
  }
}

record RunView(
    String id,
    String project,
    String specId,
    String node,
    String role,
    String agent,
    String branch,
    Integer pid,
    String status,
    String startedAt,
    String completedAt,
    Integer exitCode,
    String logPath,
    String principal,
    String owner,
    String sessionId,
    String sessionSource,
    String lastActivityAt,
    String presence,
    String reviewId,
    RunStore.RunLogin login,
    String dispatchedBy)
    implements Mappable {
  static RunView from(RunStore.RunRow row) {
    return new RunView(
        row.id(),
        row.project(),
        row.specId(),
        row.node(),
        row.role(),
        row.agent(),
        row.branch(),
        row.pid(),
        row.status(),
        DateTimeUtils.format(row.startedAt()),
        DateTimeUtils.format(row.completedAt()),
        row.exitCode(),
        row.logPath(),
        row.principal(),
        row.owner(),
        row.sessionId(),
        row.sessionSource(),
        DateTimeUtils.format(row.lastActivityAt()),
        RunPresence.of(row.status(), row.lastActivityAt(), DateTimeUtils.now()),
        row.reviewId(),
        row.login(),
        row.dispatchedBy());
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("id", id);
    m.put("project", project);
    if (specId != null) m.put("spec_id", specId);
    m.put("node", node);
    m.put("role", role);
    m.put("agent", agent);
    m.put("agent_name", Harnesses.displayName(agent));
    if (branch != null) m.put("branch", branch);
    if (pid != null) m.put("pid", pid);
    m.put("status", status);
    m.put("started_at", startedAt);
    if (completedAt != null) m.put("completed_at", completedAt);
    if (exitCode != null) m.put("exit_code", exitCode);
    if (logPath != null) m.put("log_path", logPath);
    if (principal != null) m.put("principal", principal);
    if (owner != null) m.put("owner", owner);
    if (sessionId != null) m.put("session_id", sessionId);
    if (sessionSource != null) m.put("session_source", sessionSource);
    if (lastActivityAt != null) m.put("last_activity_at", lastActivityAt);
    if (presence != null) m.put("presence", presence);
    if (reviewId != null) m.put("review_id", reviewId);
    if (login != null) {
      m.put("login", login.name());
      if (login.kind() != null) m.put("login_kind", login.kind());
    }
    if (dispatchedBy != null) m.put("dispatched_by", dispatchedBy);
    return m;
  }
}

record RunListResponse(String project, String spec, List<RunView> runs) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    if (project != null) m.put("project", project);
    if (spec != null) m.put("spec", spec);
    m.put("runs", runs);
    return m;
  }
}

record RunDetailResponse(RunView run) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    return run.toMap();
  }
}

record RunLogResponse(String runId, List<String> lines, String error) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("run_id", runId);
    m.put("lines", lines);
    if (error != null) m.put("error", error);
    return m;
  }
}

record SnapshotView(String name, String createdAt, String source) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("name", name);
    m.put("created_at", createdAt);
    m.put("source", source);
    return m;
  }
}

/**
 * A workspace a person made through the API: its owner, the template version it was cloned from,
 * whether that template is older than the definition, and what the make took.
 */
record WorkspaceCreateResponse(Workspaces.Created created, String owner, boolean stale)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("project", created.project());
    m.put("workspace", created.workspace());
    m.put("instance", created.instance());
    m.put("owner", owner);
    m.put("template", created.template().version());
    m.put("stale", stale);
    m.put("timings", WorkspaceChangeResponse.timings(created.timings()));
    return m;
  }
}

/**
 * A project's template: its state, the version workspaces are created from when one is current and
 * whether the definition changed since it was built, the number of steps a build takes and each
 * one's name ({@code step_names}, step n the n-th, as {@code build.step} counts), and its last
 * build, running or ended, whether a request to build found it under way ({@code joined}), and
 * {@code outcome: current} when a request to build found the version built from the definition as
 * it is and built nothing.
 */
record TemplateResponse(TemplateBuildService.Status status) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("project", status.project());
    m.put("state", status.state().wire());
    status.current().ifPresent(current -> m.put("version", current.version()));
    m.put("stale", status.stale());
    m.put("steps", TemplateBuild.STEPS);
    m.put("step_names", TemplateBuild.STEP_NAMES);
    if (status.builtNothing()) {
      m.put("outcome", "current");
    }
    status
        .build()
        .ifPresent(
            build -> {
              var said = new LinkedHashMap<>(build.toMap());
              said.put("joined", status.joined());
              m.put("build", said);
            });
    return m;
  }
}

/**
 * What can start in a workspace for the person asking ({@code GET
 * .../workspaces/{workspace}/agents}): whose it is and whether it runs, whether this runner opens a
 * terminal at all ({@code terminal}, its door), and either why no agent starts in it ({@code
 * refusal}, with nothing offered) or each harness Sail knows, offered as {@link AgentOffer} says.
 */
record AgentOffersResponse(
    String project,
    String workspace,
    String owner,
    boolean running,
    boolean terminal,
    ApiError refusal,
    List<AgentOffer> offered)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("project", project);
    m.put("workspace", workspace);
    if (owner != null) {
      m.put("owner", owner);
    }
    m.put("running", running);
    m.put("terminal", terminal);
    if (refusal != null) {
      m.put("refusal", refusal.toMap());
    }
    m.put("offered", offered.stream().map(AgentOffer::toMap).toList());
    return m;
  }

  /**
   * What starts in workspace {@code workspace} of {@code project}, {@code owner}'s, on a runner
   * with a terminal door or not ({@code terminal}): each of {@code offers} that keeps a form this
   * runner opens; and, with none left, nothing, said once why. An offer keeps no form only where
   * this runner has no terminal door, so the words are the terminal open's own ({@link
   * TerminalTickets#notOffered}).
   */
  static AgentOffersResponse opening(
      String project,
      String workspace,
      String owner,
      boolean running,
      boolean terminal,
      List<AgentOffer> offers) {
    var open = offers.stream().filter(offer -> !offer.forms().isEmpty()).toList();
    return new AgentOffersResponse(
        project,
        workspace,
        owner,
        running,
        terminal,
        open.isEmpty() ? TerminalTickets.notOffered().error() : null,
        open);
  }
}

/**
 * One harness as a workspace offers it: its modes, the first the one it starts in until a person
 * chooses, each saying whether it skips the harness's own checks ({@code risky}), and why there are
 * no others ({@code note}); its two ways in, the default key its person stored ({@code login}, none
 * when they have none), of the kinds it takes, and, where it starts with the person signing in
 * inside it ({@code inside}), its own sign-in ({@code sign_in}) and whether the workspace holds it
 * ({@code signed_in}), said only when that was read ({@code signedIn} null when not); and why it
 * does not start at all ({@code refusal}), with the few words a list row says of it ({@code
 * unavailable}); and the forms a session of it takes that this runner opens ({@link #forms}, a
 * terminal only where it has a terminal door, {@code terminal}), with, when it chats, its chat's
 * modes, the one a chat starts in, and whether a chat may take its sign-in inside ({@code chat}),
 * the same {@link Harness#chat} a chat's open reads; and, where a chat takes it and a terminal door
 * lets a client run the harness's own sign-in ({@code PtyMessage.Agent#signIn}), how a chat signs a
 * person in: the word typed in the harness to sign in, which a chat does not send, the one line New
 * Session says of it, the line its sheet says beside the sign-in's terminal and the only hosts a
 * link it prints is opened on ({@code chat.sign_in}, from {@link SignIn}).
 */
record AgentOffer(
    Harness harness,
    LoginStore.Row login,
    boolean inside,
    Boolean signedIn,
    AgentStarts.OfferRefusal refusal,
    boolean terminal)
    implements Mappable {

  /**
   * How a chat signs a person in, said by New Session: the harness's own sign-in, opened for them
   * in their workspace the first time a message finds it missing.
   */
  static final Remedy CHAT_SIGN_IN = Remedy.of("You sign in when you send your first message.");

  /** The forms of its harness's this runner opens now ({@link #opens}). */
  List<SessionForm> forms() {
    return opens(harness, terminal);
  }

  /**
   * The forms of {@code harness}'s ({@link Harness#forms}) a runner opens now, with a terminal door
   * or not ({@code terminal}): a terminal only with its door. The one rule the offers and a chat
   * open's refusal read.
   */
  static List<SessionForm> opens(Harness harness, boolean terminal) {
    return harness.forms().stream()
        .filter(form -> terminal || form != SessionForm.TERMINAL)
        .toList();
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("harness", harness.yamlName());
    m.put("display", harness.displayName());
    m.put("modes", modes(harness.modes()));
    m.put("mode_default", harness.modes().getFirst().name());
    if (login != null) {
      m.put("login", Map.of("name", login.name(), "kind", login.kind()));
    }
    var ways = new HarnessWaysIn(harness);
    m.put("kinds", ways.kinds());
    m.put("inside", inside);
    if (inside) {
      var said = ways.signIn();
      if (signedIn != null) {
        said.put("signed_in", signedIn);
      }
      m.put("sign_in", said);
    }
    if (refusal != null) {
      m.put("refusal", refusal.why().error().toMap());
      m.put("unavailable", refusal.unavailable());
    }
    m.put("forms", forms().stream().map(SessionForm::wire).toList());
    harness
        .chat()
        .ifPresent(
            chat -> {
              var said = new LinkedHashMap<String, Object>();
              said.put("modes", modes(chat.modes()));
              said.put("mode_default", chat.modes().getFirst().name());
              var signsIn = inside && chat.signsInInside();
              said.put("inside", signsIn);
              if (signsIn && terminal) {
                var signIn = harness.signIn();
                said.put(
                    "sign_in",
                    Map.of(
                        "word",
                        chat.signInWord(),
                        "how",
                        CHAT_SIGN_IN.toMaps(),
                        "line",
                        signIn.line().toMaps(),
                        "hosts",
                        signIn.hosts()));
              }
              m.put("chat", said);
            });
    return m;
  }

  private static List<Map<String, Object>> modes(List<Harness.Mode> modes) {
    return modes.stream()
        .map(
            mode -> {
              var shown = new LinkedHashMap<String, Object>();
              shown.put("mode", mode.name());
              shown.put("label", mode.label());
              shown.put("about", mode.about());
              shown.put("risky", mode.risky());
              return (Map<String, Object>) shown;
            })
        .toList();
  }
}

/**
 * A person's own passkeys ({@code GET /v1/passkeys}), oldest first: each one's id as {@link
 * Passkeys#encodeId} writes it, its label, when it was added and last signed in with (absent until
 * then), and whether the calling session was signed in with it ({@code current}).
 */
record PasskeysResponse(List<PasskeyView> passkeys) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("passkeys", passkeys);
    m.put("total", passkeys.size());
    return m;
  }
}

/** One passkey as its person sees it. */
record PasskeyView(WebauthnCredentialStore.Credential passkey, boolean current)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("id", Passkeys.encodeId(passkey.credentialId()));
    m.put("label", Passkeys.displayLabel(passkey));
    m.put("created_at", DateTimeUtils.format(passkey.createdAt()));
    if (passkey.lastUsedAt() != null) {
      m.put("last_used_at", DateTimeUtils.format(passkey.lastUsedAt()));
    }
    m.put("current", current);
    return m;
  }
}

/** A workspace started, stopped, deleted or left as it was, with a start's times. */
record WorkspaceChangeResponse(Workspaces.Changed changed) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("project", changed.project());
    m.put("workspace", changed.workspace());
    m.put("instance", changed.instance());
    m.put("change", changed.change().name().toLowerCase(Locale.ROOT));
    m.put("timings", timings(changed.timings()));
    return m;
  }

  /** What a make or start took, in milliseconds; none for a change that started nothing. */
  static Map<String, Object> timings(Workspaces.Timings timings) {
    if (timings == null) {
      return null;
    }
    var m = new LinkedHashMap<String, Object>();
    m.put("clone_ms", timings.cloneMs());
    m.put("start_ms", timings.startMs());
    m.put("ready_ms", timings.readyMs());
    m.put("total_ms", timings.totalMs());
    m.put("ready_steps", timings.readySteps());
    return m;
  }
}

record WorkspaceListResponse(String project, List<Workspaces.Row> workspaces) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("project", project);
    m.put("workspaces", workspaces);
    return m;
  }
}

record SnapshotListResponse(List<SnapshotView> snapshots) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("snapshots", snapshots);
    m.put("total", snapshots.size());
    return m;
  }
}

/**
 * The accepted receipt for an async snapshot mutation: the request returned before the mutation
 * ran, and its completion arrives as the matching {@code snapshot_restored} / {@code
 * snapshot_deleted} event carrying this {@code name}.
 */
record SnapshotActionResponse(String project, String name, String action, String status)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("project", project);
    m.put("name", name);
    m.put("action", action);
    m.put("status", status);
    return m;
  }
}

record StopRunResponse(
    String runId, boolean stopped, String reason, Integer pid, boolean specCancelled)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("run_id", runId);
    m.put("stopped", stopped);
    if (reason != null) m.put("reason", reason);
    if (pid != null) m.put("pid", pid);
    m.put("spec_cancelled", specCancelled);
    return m;
  }
}

/**
 * The latest run of a spec, embedded in board and spec-detail responses so a client can gate its
 * "open logs" button on provenance ({@code node}) without a second call.
 */
record RunSummary(
    String id,
    String node,
    String status,
    Integer exitCode,
    String principal,
    String owner,
    String sessionId,
    String sessionSource,
    String lastActivityAt,
    String presence)
    implements Mappable {
  static RunSummary from(RunStore.RunRow row) {
    return new RunSummary(
        row.id(),
        row.node(),
        row.status(),
        row.exitCode(),
        row.principal(),
        row.owner(),
        row.sessionId(),
        row.sessionSource(),
        DateTimeUtils.format(row.lastActivityAt()),
        RunPresence.of(row.status(), row.lastActivityAt(), DateTimeUtils.now()));
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("id", id);
    m.put("node", node);
    m.put("status", status);
    if (exitCode != null) m.put("exit_code", exitCode);
    if (principal != null) m.put("principal", principal);
    if (owner != null) m.put("owner", owner);
    if (sessionId != null) m.put("session_id", sessionId);
    if (sessionSource != null) m.put("session_source", sessionSource);
    if (lastActivityAt != null) m.put("last_activity_at", lastActivityAt);
    if (presence != null) m.put("presence", presence);
    return m;
  }
}
