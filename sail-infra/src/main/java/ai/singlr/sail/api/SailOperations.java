/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.AccessRefused;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.ReadFilter;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.config.ComputerConfig;
import ai.singlr.sail.config.FileLimits;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.AgentProcess;
import ai.singlr.sail.engine.BoxIdentity;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.CheckedTokens;
import ai.singlr.sail.engine.CliOperator;
import ai.singlr.sail.engine.ContainerAgentProcess;
import ai.singlr.sail.engine.ContainerManager;
import ai.singlr.sail.engine.ContainerState;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.ProjectProvisioner;
import ai.singlr.sail.engine.ProjectResourceReconciler;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.SharedProjectFiles;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.engine.TemplateBuild;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.engine.WorkspaceOwner;
import ai.singlr.sail.engine.WorkspaceTemplate;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.store.ChannelComputers;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.FileStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.Sqlite;
import java.nio.file.Path;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.TreeMap;
import java.util.concurrent.Callable;
import java.util.function.BiFunction;
import java.util.function.BooleanSupplier;
import java.util.function.Predicate;
import java.util.function.Supplier;

public final class SailOperations implements HostOperations {

  /** What starts the server that keeps the stores and logs this box answers from. */
  static final Remedy START_SERVER =
      Remedy.of("Start the server with '", Remedy.sail("server start"), "'.");

  private final ShellExec shell;
  private final SessionYield sessionYield;
  private final ProjectStore projectStore;
  private final FdeStore fdeStore;
  private final AgentProcess chatProcesses;
  private final ProjectLoader projects;
  private final LoginOperations loginOps;
  private Supplier<String> boxHandle;
  private Sqlite controlPlane;
  private Path projectsDir;
  private Runnable closeAction = () -> {};
  private HostCatalog catalog;
  private HostIdentity identity;
  private HostPty pty;
  private ChatHost chats;
  private ChatListing chatListing;
  private HostSchema schema;
  private ProjectSkills projectSkills = ProjectSkills.none();
  private TemplateBuildService templateBuildService;
  private final TemplateMoves templateMoves = new TemplateMoves();
  private Predicate<String> asksForCredentials = new ShellExecutor(false)::asksForCredentials;

  public SailOperations() {
    this(new ShellExecutor(false), ProjectReader.ofCatalog(null));
  }

  public SailOperations(ShellExec shell, ProjectReader definitions) {
    this(
        shell,
        definitions,
        null,
        null,
        SessionYield.NONE,
        new ContainerAgentProcess(shell),
        Workspaces.onThisBox(shell),
        BoxIdentity::handle);
  }

  public SailOperations(
      ShellExec shell,
      ProjectReader definitions,
      ProjectStore projectStore,
      FdeStore fdeStore,
      SessionYield sessionYield) {
    this(
        shell,
        definitions,
        projectStore,
        fdeStore,
        sessionYield,
        new ContainerAgentProcess(shell),
        Workspaces.onThisBox(shell),
        BoxIdentity::handle);
  }

  public SailOperations(
      ShellExec shell,
      ProjectReader definitions,
      ProjectStore projectStore,
      FdeStore fdeStore,
      SessionYield sessionYield,
      AgentProcess chatProcesses,
      Workspaces workspaces,
      Supplier<String> boxHandle) {
    this.shell = shell;
    this.sessionYield = sessionYield;
    this.projectStore = projectStore;
    this.fdeStore = fdeStore;
    this.chatProcesses = chatProcesses;
    this.boxHandle = Objects.requireNonNull(boxHandle, "boxHandle");
    this.projects = new ProjectLoader(shell, definitions);
    this.loginOps =
        new LoginOperations(
            fdeStore,
            handle ->
                workspaces.refresh(
                    WorkspaceOwner.onThisBox(fdeStore, handle, this.boxHandle.get()),
                    projects::definition));
  }

  /** Wires {@code db}, {@code projectsDir}, and a custom {@code boxHandle} supplier. */
  public SailOperations useControlPlane(Sqlite db, Path projectsDir, Supplier<String> boxHandle) {
    this.boxHandle = Objects.requireNonNull(boxHandle, "boxHandle");
    return useControlPlane(db, projectsDir);
  }

  /** The host facets exist once the control-plane database is known; the web lane needs none. */
  public SailOperations useControlPlane(Sqlite db, Path projectsDir) {
    this.controlPlane = Objects.requireNonNull(db, "db");
    this.projectsDir = Objects.requireNonNull(projectsDir, "projectsDir");
    this.schema = new HostLanes.Schema(db);
    this.catalog = new HostLanes.Catalog(db, projectStore, schema, this::cliOperator);
    this.identity = new HostLanes.Identity(db, boxHandle, roles(), this::cliOperator);
    this.pty =
        new HostLanes.Pty(
            db,
            roles(),
            new BoxInstances(shell),
            Workspaces.onThisBox(shell),
            ProjectReader.ofCatalog(projectStore),
            identity::workspaceOwner,
            shell);
    var chatTiming = ChatTiming.real();
    this.chats =
        new ChatHost(
            new ChatStore(db),
            new ChatLaunch(
                pty,
                new FdeStore(db),
                ProjectReader.ofCatalog(projectStore),
                chatProcesses,
                shell,
                roles(),
                Harnesses::of),
            chatTiming);
    this.chatListing = new ChatListing(new ChatStore(db), new FdeStore(db), chatTiming);
    this.projectSkills = new ProjectSkills(this::projectFiles);
    return this;
  }

  @Override
  public String boxFde() {
    return roles().boxFde().orElse(null);
  }

  private RoleRule roles() {
    return new RoleRule(boxHandle, fdeStore);
  }

  private Actor cliOperator() {
    return CliOperator.of(boxHandle.get(), fdeStore);
  }

  @Override
  public HostCatalog catalog() {
    return requireHost(catalog);
  }

  @Override
  public HostIdentity identity() {
    return requireHost(identity);
  }

  @Override
  public HostPty pty() {
    return requireHost(pty);
  }

  @Override
  public ChatHost chats() {
    return requireHost(chats);
  }

  @Override
  public ChatListing chatListing() {
    return requireHost(chatListing);
  }

  @Override
  public HostSchema schema() {
    return requireHost(schema);
  }

  private static <T> T requireHost(T facet) {
    if (facet == null) {
      throw new IllegalStateException(
          "This operations instance has no control-plane database; open it through"
              + " OperationsFactory.");
    }
    return facet;
  }

  SailOperations closeWith(Runnable action) {
    this.closeAction = action;
    return this;
  }

  @Override
  public void close() {
    closeAction.run();
  }

  @Override
  public ProjectFiles projectFiles(String project) {
    return new SharedProjectFiles(
        new FileStore(controlPlane), projectsDir, readable(project), FileLimits.load());
  }

  @Override
  public SkillOperations skills() {
    return new SkillOperations(projectSkills, shell, projects, projectCatalog());
  }

  @Override
  public LoginOperations logins() {
    return loginOps;
  }

  @Override
  public PasskeyOperations passkeys() {
    return new PasskeyOperations(controlPlane);
  }

  @Override
  public PreferenceOperations preferences() {
    return new PreferenceOperations(controlPlane);
  }

  /**
   * The box's side of threads' computers: made and started through each owner's workspace doors on
   * this box, as the person the role rule says they act as.
   */
  public ThreadMachines threadMachines(BooleanSupplier defaultTemplateWarming) {
    requireHost(controlPlane);
    var roles = roles();
    return new ThreadMachines(
        new IncusComputers(
            this::workspaceDoors,
            Workspaces.onThisBox(shell),
            shell,
            SailPaths.locksDir(),
            projectCatalog(),
            ProjectReader.ofCatalog(projectStore),
            SailPaths::projectFilesDir,
            chats()::forgetWorkspace,
            new Presence(sessionYield, new BoxInstances(shell))),
        id ->
            fdeStore
                .byId(id)
                .flatMap(
                    fde ->
                        roles.principal(RoleRule.Credential.person(fde.handle(), Actor.Lane.API))),
        ComputerConfig.load().perPerson(ComputerRules.RUNNING_CAP),
        defaultTemplateWarming);
  }

  @Override
  public Result<HealthResponse> health() {
    return Result.success(new HealthResponse("ok"));
  }

  @Override
  public Result<ProjectListResponse> projects() {
    return safe(this::projectsValue);
  }

  @Override
  public Result<FdesResponse> fdes() {
    if (fdeStore == null) {
      return storeUnavailable("FDE roster").failure().asFailure();
    }
    return safe(this::fdesValue);
  }

  private FdesResponse fdesValue() {
    var reader = Actor.current();
    var grants =
        Access.decide(reader, Action.MANAGE_PEOPLE, Resources.people()) instanceof Decision.Allowed;
    var roster =
        fdeStore.visibleTo(reader.actingFde(), Access.audience(reader)).stream()
            .map(
                fde ->
                    new FdeSummaryView(
                        fde.handle(),
                        fde.displayName(),
                        fde.email(),
                        fde.role(),
                        grants ? fdeStore.scopeOf(fde.handle()) : null))
            .toList();
    return new FdesResponse(roster);
  }

  @Override
  public Result<AgentsResponse> agents() {
    return Result.success(AgentsResponse.known());
  }

  @Override
  public Result<ProjectResponse> project(String project) {
    return safe(() -> projectValue(readable(project)));
  }

  @Override
  public Result<ProjectDefinitionResponse> projectDefinition(String project) {
    return safe(() -> definitions().definition(project));
  }

  @Override
  public Result<ProjectDefinitionResponse> createProject(Map<String, Object> document) {
    return safe(() -> definitions().create(document));
  }

  @Override
  public Result<ProjectDefinitionResponse> writeProjectSection(
      String project, String section, Object value, String ifMatch) {
    return safe(() -> definitions().writeSection(project, section, value, ifMatch));
  }

  private ProjectDefinitionOperations definitions() {
    return new ProjectDefinitionOperations(projectCatalog(), new BoxInstances(shell));
  }

  @Override
  public Result<WorkspaceListResponse> workspaces(String project) {
    return safe(
        () -> {
          var readable = readable(project);
          try {
            return new WorkspaceListResponse(
                readable,
                Workspaces.onThisBox(shell)
                    .list(
                        readable,
                        id ->
                            fdeStore != null
                                && fdeStore.byId(id).filter(FdeStore.Fde::active).isPresent(),
                        callerId())
                    .workspaces());
          } catch (Exception unread) {
            if (unread instanceof InterruptedException) {
              Thread.currentThread().interrupt();
            }
            throw ApiException.of(ErrorCode.CONTAINER_ERROR, unread);
          }
        });
  }

  private String callerId() {
    return fdeStore == null
        ? null
        : fdeStore
            .byHandle(Actor.current().handle())
            .filter(FdeStore.Fde::active)
            .map(FdeStore.Fde::id)
            .orElse(null);
  }

  @Override
  public Result<TemplateResponse> template(String project) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () ->
                    new TemplateResponse(
                        templateBuildService().status(projects.definition(readable(project))))));
  }

  @Override
  public Result<TemplateResponse> buildTemplate(String project) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () -> {
                  NameValidator.requireValidProjectName(project);
                  WorkspaceDoors.requireBuild(projectCatalog(), project, null);
                  var definition = projects.definition(project);
                  var joined = templateBuildService().joining(definition);
                  if (joined.isPresent()) {
                    return new TemplateResponse(joined.get());
                  }
                  var config = TemplateBuild.requireResources(definition);
                  var host = TemplateBuild.hostOf(SailPaths.hostConfigPath());
                  var caller = Actor.current().handle();
                  var tokens =
                      CheckedTokens.of(
                          config,
                          Optional.of(caller),
                          gitTokensOf(caller),
                          asksForCredentials,
                          Map.of());
                  var provision =
                      TemplateBuild.provision(shell, host, config, tokens, projectSkills);
                  return new TemplateResponse(
                      templateBuildService()
                          .start(
                              config,
                              started ->
                                  templateBuild()
                                      .source(
                                          config,
                                          TemplateBuild.poolOf(host),
                                          held -> projectCatalog().findByName(held).isPresent(),
                                          tokens.values(),
                                          SailPaths.templateProvisionState(project),
                                          caller,
                                          templateMoves.steps(project),
                                          provision,
                                          started,
                                          false)));
                }));
  }

  @Override
  public Result<TemplateEditResponse> editTemplate(String project) {
    return templateEditDoor(
        project,
        () -> templateEdit().open(project, Actor.current().handle()),
        (opened, status) -> new TemplateEditResponse(status, opened.alreadyOpen()));
  }

  @Override
  public Result<TemplateResponse> saveTemplate(String project, String note) {
    return templateEditDoor(
        project,
        () ->
            templateEdit()
                .save(
                    project,
                    Actor.current().handle(),
                    note,
                    handle -> TemplateTokens.of(fdeStore, handle)),
        (saved, status) -> new TemplateResponse(status));
  }

  @Override
  public Result<TemplateResponse> discardTemplate(String project) {
    return templateEditDoor(
        project,
        () -> templateEdit().discard(project),
        (restored, status) -> new TemplateResponse(status));
  }

  private <T, R> Result<R> templateEditDoor(
      String project, Callable<T> action, BiFunction<T, TemplateBuildService.Status, R> answer) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () -> {
                  NameValidator.requireValidProjectName(project);
                  WorkspaceDoors.requireBuild(projectCatalog(), project, null);
                  TemplateEditDoor.requireOwn(controlPlane, project);
                  var done = action.call();
                  templateMoves.moved(project);
                  return answer.apply(
                      done, templateBuildService().status(projects.definition(project)));
                }));
  }

  private TemplateEdit templateEdit() {
    return new TemplateEdit(
        shell.observer(),
        shell,
        SailPaths.locksDir(),
        projectsDir,
        DateTimeUtils::now,
        System::nanoTime);
  }

  SailOperations useCredentialProbe(Predicate<String> asks) {
    this.asksForCredentials = Objects.requireNonNull(asks, "asks");
    return this;
  }

  public AutoCloseable cleanCutTemplateBuilds() {
    return cleanCutTemplateBuilds(TemplateBuildService.CLEANUP_EVERY);
  }

  AutoCloseable cleanCutTemplateBuilds(Duration every) {
    var passes = new PeriodicPass("templates", this::endCutShortTemplateBuilds);
    passes.runIfIdle();
    passes.start(every);
    return passes;
  }

  private void endCutShortTemplateBuilds() {
    templateBuildService()
        .endCutShort(projectCatalog().list().stream().map(ProjectStore.ProjectRow::name).toList());
  }

  private TemplateBuild templateBuild() {
    return new TemplateBuild(SailPaths.locksDir(), projectsDir, DateTimeUtils::now);
  }

  private synchronized TemplateBuildService templateBuildService() {
    if (templateBuildService == null) {
      templateBuildService =
          new TemplateBuildService(
              templateBuild(),
              new WorkspaceTemplate(shell.observer(), shell, SailPaths.locksDir()),
              shell,
              handle -> gitTokensOf(handle).values(),
              failed -> ApiLog.unexpected("a template build", failed),
              templateMoves::moved);
    }
    return templateBuildService;
  }

  public EnvironmentBox environmentBox() {
    return new EnvironmentBox(
        this::templateStatuses,
        definition ->
            ProjectResourceReconciler.onThisBox(shell.observer(), shell).reconcile(definition),
        templateMoves,
        new BoxTemplates(
            this,
            this::templateEdit,
            this::templateBuild,
            new BoxTemplates.Reads(
                handle -> TemplateTokens.of(fdeStore, handle),
                new Presence(sessionYield, new BoxInstances(shell.observer())),
                handle -> roles().principal(RoleRule.Credential.person(handle, Actor.Lane.API)))));
  }

  private Map<String, TemplateBuildService.Status> templateStatuses(
      List<ProjectDefinition> definitions) throws Exception {
    var statuses = new LinkedHashMap<String, TemplateBuildService.Status>();
    for (var definition : definitions) {
      statuses.put(definition.name(), templateBuildService().status(definition));
    }
    return statuses;
  }

  private Map<String, String> gitTokensOf(String handle) {
    return fdeStore
        .byHandle(handle)
        .map(fde -> fdeStore.logins().gitTokens(fde.id()))
        .orElse(Map.of());
  }

  @Override
  public Result<WorkspaceCreateResponse> createWorkspace(String project, String name) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () -> {
                  var config = projects.definition(readable(project));
                  var created =
                      workspaceDoors()
                          .create(
                              config,
                              name,
                              SailPaths.projectFilesDir(project),
                              held -> projectCatalog().findByName(held).isPresent(),
                              List.of());
                  return new WorkspaceCreateResponse(
                      created,
                      Actor.current().handle(),
                      !ProjectProvisioner.inputs(config, Optional.empty())
                          .equals(created.template().inputs()));
                }));
  }

  @Override
  public Result<WorkspaceChangeResponse> startWorkspace(String project, String name) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () ->
                    new WorkspaceChangeResponse(
                        workspaceDoors().start(projects.definition(readable(project)), name))));
  }

  @Override
  public Result<AgentOffersResponse> workspaceAgents(
      String project, String name, boolean terminal, boolean signIns) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () ->
                    workspaceDoors()
                        .agents(
                            projects.definition(readable(project)),
                            name,
                            fdeStore,
                            terminal,
                            signIns)));
  }

  @Override
  public Result<WorkspaceChangeResponse> stopWorkspace(String project, String name) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () ->
                    new WorkspaceChangeResponse(
                        workspaceDoors().stop(readable(project), name, spec -> false))));
  }

  @Override
  public Result<WorkspaceChangeResponse> deleteWorkspace(
      String project, String name, boolean force) {
    return safe(
        () ->
            WorkspaceDoors.answered(
                () ->
                    new WorkspaceChangeResponse(
                        workspaceDoors()
                            .delete(
                                projects.definition(readable(project)),
                                name,
                                Boolean.FALSE::equals,
                                force,
                                Remedy.of(
                                    Remedy.sail(
                                        "project workspace delete", project, name, "--force")),
                                instance -> {}))));
  }

  private WorkspaceDoors workspaceDoors() {
    return new WorkspaceDoors(
        Workspaces.onThisBox(shell),
        shell,
        identity()::workspaceOwner,
        sessionYield,
        chats()::forgetWorkspace,
        null,
        WorkspaceDoors.Members.of(new ChannelComputers(controlPlane)));
  }

  static ApiException storeUnavailable(String store) {
    return new ApiException(ErrorCode.INTERNAL, store + " not available.", START_SERVER);
  }

  private String readable(String project) {
    NameValidator.requireValidProjectName(project);
    if (projectStore != null) {
      ProjectGate.readable(projectStore, project);
    } else {
      ProjectGate.requireReads(project);
    }
    return project;
  }

  private ProjectStore projectCatalog() {
    if (projectStore == null) {
      throw storeUnavailable("project catalog");
    }
    return projectStore;
  }

  private ProjectResponse projectValue(String project) {
    var loaded = projects.load(project);
    var declared = loaded.config().agent();
    var agent = declared == null ? null : AgentConfigView.from(loaded.config());
    return new ProjectResponse(project, statusName(loaded.state()), agent);
  }

  private ProjectListResponse projectsValue() {
    var statuses = new TreeMap<String, String>();
    if (projectStore != null) {
      for (var row : projectStore.list()) {
        statuses.put(row.name(), statusName(new ContainerState.NotCreated()));
      }
    }
    for (var container : listContainers()) {
      statuses.put(container.name(), statusName(container.state()));
    }
    var readable =
        ReadFilter.readable(Actor.reader(), List.copyOf(statuses.keySet()), name -> name);
    var templates = templateStates(readable);
    return new ProjectListResponse(
        readable.stream()
            .map(name -> new ProjectListItemView(name, statuses.get(name), templates.get(name)))
            .toList());
  }

  private Map<String, TemplateBuildService.State> templateStates(List<String> names) {
    if (projectsDir == null || names.isEmpty()) {
      return Map.of();
    }
    try {
      return templateBuildService().states(names);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new ApiException(ErrorCode.INTERNAL, "Interrupted.", e);
    } catch (Exception e) {
      throw new ApiException(ErrorCode.COMMAND_FAILED, "Failed to read project templates.", e);
    }
  }

  private List<ContainerManager.ContainerInfo> listContainers() {
    try {
      return new BoxInstances(shell).plain().stream().map(BoxInstances.Instance::info).toList();
    } catch (Exception e) {
      throw new ApiException(ErrorCode.COMMAND_FAILED, "Failed to list project containers.", e);
    }
  }

  private static String statusName(ContainerState state) {
    return switch (state) {
      case ContainerState.Running ignored -> "running";
      case ContainerState.Stopped ignored -> "stopped";
      case ContainerState.Frozen ignored -> "frozen";
      case ContainerState.NotCreated ignored -> "not_created";
      case ContainerState.Error ignored -> "error";
    };
  }

  private static <T> Result<T> safe(Supplier<T> supplier) {
    try {
      return Result.success(supplier.get());
    } catch (ApiException e) {
      return e.failure().asFailure();
    } catch (AccessRefused e) {
      return Refusals.failure(e.refusal());
    } catch (IllegalArgumentException e) {
      return ApiException.of(ErrorCode.INVALID_REQUEST, e).failure().asFailure();
    } catch (Exception e) {
      if (e instanceof Remedied) {
        return ApiException.of(ErrorCode.INTERNAL, e).failure().asFailure();
      }
      ApiLog.unexpected("an API operation", e);
      return Result.failure(ErrorCode.INTERNAL, "sail API operation failed.", e);
    }
  }
}
