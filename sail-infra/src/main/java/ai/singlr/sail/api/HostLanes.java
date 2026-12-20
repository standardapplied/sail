/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.ReadFilter;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.ContainerState;
import ai.singlr.sail.engine.HostAccess;
import ai.singlr.sail.engine.HostToken;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.engine.PersonAuthMount;
import ai.singlr.sail.engine.PersonAuthStore;
import ai.singlr.sail.engine.ProjectCatalogRename;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.SessionLogin;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.TemplateEdit;
import ai.singlr.sail.engine.WorkspaceOwner;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.pty.PtyAdmission;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.ssh.SshGateway;
import ai.singlr.sail.store.AgentAuthStore;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.ChannelComputers;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.FdeSshKeyStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.FileStore;
import ai.singlr.sail.store.LoginStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TemplateTypists;
import ai.singlr.sail.store.TerminalSessionTitleStore;
import ai.singlr.sail.store.TokenStore;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Duration;
import java.util.Collection;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.TimeoutException;
import java.util.function.Function;
import java.util.function.Supplier;

/** The host facets as thin adapters over the stores and the shared executors. */
final class HostLanes {
  private HostLanes() {}

  record Catalog(Sqlite db, ProjectStore projectStore, HostSchema schema, Supplier<Actor> operator)
      implements HostCatalog {
    @Override
    public Optional<ProjectStore.ProjectRow> project(String project) {
      return projectStore.findByName(project);
    }

    @Override
    public List<ProjectStore.ProjectRow> projects() {
      return projectStore.list();
    }

    @Override
    public Map<String, String> channels() {
      return EnvironmentStore.channelNames(db);
    }

    @Override
    public List<String> projectsWithFiles() {
      return ReadFilter.readable(
          Actor.reader(), List.copyOf(new FileStore(db).projectsWithFiles()), Function.identity());
    }

    @Override
    public ProjectStore.ProjectRow readable(String project) {
      return ProjectGate.readable(projectStore, project);
    }

    @Override
    public ProjectReader definitions() {
      schema.initialize();
      return ProjectReader.ofCatalog(projectStore);
    }

    @Override
    public Destroyed destroy(String name, boolean purge) {
      NameValidator.requireValidProjectName(name);
      if (!purge) {
        return new Destroyed(name, false);
      }
      schema.initialize();
      var purged =
          Actor.call(
              operator.get(),
              () -> {
                var files = new FileStore(db);
                var hadFiles = !files.idsForProject(name).isEmpty();
                for (var id : files.idsForProject(name)) {
                  files.eraseRow(id);
                }
                new ChatStore(db).eraseProject(name);
                var hadProject = projectStore.delete(name);
                return hadProject || hadFiles;
              });
      return new Destroyed(name, purged);
    }

    @Override
    public Renamed rename(String from, String to) {
      return Actor.call(operator.get(), () -> ProjectCatalogRename.rename(db, from, to));
    }

    @Override
    public void undoRename(Renamed renamed) {
      Actor.run(operator.get(), () -> ProjectCatalogRename.restore(db, renamed));
    }
  }

  record Identity(
      Sqlite db, Supplier<String> boxHandleSupplier, RoleRule roles, Supplier<Actor> cliOperator)
      implements HostIdentity {
    @Override
    public Actor operator() {
      return cliOperator.get();
    }

    @Override
    public List<TokenStore.TokenInfo> tokens() {
      return new TokenStore(db).list();
    }

    @Override
    public TokenStore.CreatedToken createToken(
        String name, String role, String fdeId, Duration ttl) {
      return new TokenStore(db).create(name, role, fdeId, ttl);
    }

    @Override
    public void mintHostToken(Path configPath) throws IOException {
      HostToken.mint(new TokenStore(db), TokenStore.DEFAULT_TTL, configPath);
    }

    @Override
    public String boxHandle() {
      return boxHandleSupplier.get();
    }

    @Override
    public boolean revokeToken(String name) {
      return new TokenStore(db).revoke(name);
    }

    @Override
    public Optional<FdeStore.Fde> fde(String handle) {
      return new FdeStore(db).byHandle(handle);
    }

    @Override
    public boolean activePerson(String fdeId) {
      return new FdeStore(db).byId(fdeId).filter(FdeStore.Fde::active).isPresent();
    }

    @Override
    public List<FdeSshKeyStore.SshKeyInfo> sshKeys() {
      return new FdeSshKeyStore(db).admitted();
    }

    @Override
    public WorkspaceOwner workspaceOwner(String handle) {
      return WorkspaceOwner.onThisBox(new FdeStore(db), handle, boxHandle());
    }

    @Override
    public Optional<Map<String, String>> gitTokens() {
      var fdes = new FdeStore(db);
      return Optional.ofNullable(boxHandle())
          .flatMap(fdes::byHandle)
          .map(fde -> fdes.logins().gitTokens(fde.id()));
    }

    @Override
    public Collection<String> templateTokens(String handle) {
      return TemplateTokens.of(new FdeStore(db), handle);
    }

    @Override
    public SshGateway.Decision authorizeGateway(String command, String handle) {
      return SshGateway.authorize(
          command, handle, new FdeStore(db), roles, new AuthSessionStore(db));
    }

    @Override
    public SshGateway.Decision authorizeGatewayById(String command, String fdeId) {
      return SshGateway.authorizeById(
          command, fdeId, new FdeStore(db), roles, new AuthSessionStore(db));
    }
  }

  record Pty(
      Sqlite db,
      RoleRule roles,
      BoxInstances box,
      Workspaces workspaces,
      ProjectReader definitions,
      Function<String, WorkspaceOwner> owners,
      ShellExec shell)
      implements HostPty {

    /** How long a login's hand-over to a workspace may take. */
    static final Duration HAND_OVER = Duration.ofSeconds(30);

    @Override
    public PtyIdentity.Person identity(String token) throws IOException {
      return new HostAccess(db, roles).identity(token);
    }

    @Override
    public PtyIdentity.Person holder(String credentialHash) throws IOException {
      return new HostAccess(db, roles).holder(credentialHash);
    }

    @Override
    public void admitBox(PtyIdentity.Person who) throws IOException {
      new HostAccess(db, roles).box(who);
    }

    @Override
    public void admitProject(String project, PtyIdentity.Person who) throws IOException {
      admitProject(project, "", who);
    }

    @Override
    public void admitProject(String project, String workspace, PtyIdentity.Person who)
        throws IOException {
      var member =
          !workspace.isBlank()
              && new ChannelComputers(db).owns(who.actor().handle(), project, workspace, null);
      var catalog = new ProjectStore(db);
      try {
        Actor.call(
            who.actor(),
            () ->
                member
                    ? ProjectGate.readableByMember(catalog, project)
                    : ProjectGate.readable(catalog, project));
      } catch (ApiException absent) {
        throw Remedied.io(absent.reason(), absent.remedy());
      }
    }

    @Override
    public void admitInstance(String project) throws IOException {
      Optional<BoxInstances.Instance> instance;
      try {
        instance = box.lookup(project, Duration.ofSeconds(BoxInstances.LOOKUP_SECONDS));
      } catch (IOException | TimeoutException failed) {
        throw new PtyAdmission.Unavailable(failed);
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
        throw new PtyAdmission.Unavailable(interrupted);
      }
      var taken = BoxInstances.taken(project, instance);
      if (taken.isPresent()) {
        throw Remedied.io(taken.get().reason(), taken.get().remedy());
      }
    }

    @Override
    public void admitWorkspace(
        String project, String workspace, Action action, PtyIdentity.Person who)
        throws IOException {
      if (PtyMessage.TEMPLATE_PLACE.equals(workspace)) {
        admitEditor(project, who);
        return;
      }
      decide(project, workspace, found(project, workspace), who, action, WorkspaceDoors.TERMINAL);
    }

    private TemplateEdit.Editing admitEditor(String project, PtyIdentity.Person who)
        throws IOException {
      var mark =
          new TemplateTypists(db)
              .typing(who.actor(), project)
              .orElseThrow(() -> notTheEditor(project));
      return new TemplateEdit.Editing(mark.by(), mark.since());
    }

    private static IOException notTheEditor(String project) {
      return Remedied.io(
          "Only the person editing " + project + "'s template opens its terminal.",
          Remedy.of("Take the edit over in the channel's Environment, or ask its editor."));
    }

    @Override
    public void admitFiles(String project, String workspace, PtyIdentity.Person who)
        throws IOException {
      if (PtyMessage.TEMPLATE_PLACE.equals(workspace)) {
        throw Remedied.io(
            "A template's files are not opened here: its editor changes it in its terminal.",
            Remedy.NONE);
      }
      var found = found(project, workspace, workspaces::findOne);
      decide(project, workspace, found, who, Action.USE_WORKSPACE, WorkspaceDoors.FILES);
      if (!(found.state() instanceof ContainerState.Running)) {
        throw new PtyAdmission.Stopped(
            "Workspace "
                + workspace
                + " of "
                + project
                + " is stopped, and reading or changing its"
                + " files does not start it.",
            Remedy.of(
                "Start it with: ",
                Remedy.sail("project workspace start", project, workspace),
                "."));
      }
    }

    @Override
    public Optional<LoginStore.Login> admitAgent(
        String project, String workspace, PtyMessage.Agent agent, PtyIdentity.Person who)
        throws IOException {
      if (PtyMessage.TEMPLATE_PLACE.equals(workspace)) {
        throw Remedied.io("No agent starts in a template: it holds nobody's sign-in.", Remedy.NONE);
      }
      var found = found(project, workspace);
      var owner = personOf(found);
      var harness = Harnesses.of(agent.harness());
      var refused =
          WorkspaceDoors.labelledForAnother(
                  project, workspace, found, owners, WorkspaceDoors.AGENT, false)
              .or(() -> AgentStarts.notTheirs(workspace, owner, who.actor().handle()))
              .or(
                  () ->
                      AgentStarts.notInstalled(definitions.require(project), harness)
                          .map(AgentStarts.OfferRefusal::why));
      if (refused.isPresent()) {
        throw told(refused.get());
      }
      if (agent.inside()) {
        return Optional.empty();
      }
      try {
        return Optional.of(
            AgentStarts.login(
                new FdeStore(db), owners.apply(owner).id(), owner, harness, workspace));
      } catch (ApiException noLogin) {
        throw told(noLogin);
      }
    }

    private String personOf(BoxInstances.Instance instance) {
      return AgentStarts.person(instance, owners, null);
    }

    @Override
    public void handOver(
        String project, String workspace, String file, String lines, PtyIdentity.Person who)
        throws IOException {
      try {
        workspaces.underLock(
            project,
            workspace,
            instance -> who.actor().handle().equals(personOf(instance)),
            instance -> {
              var ran =
                  shell.execWithInput(asDev(instance, SessionLogin.HAND, file), lines, HAND_OVER);
              if (!ran.ok()) {
                throw new IOException("the hand-over ended " + ran.exitCode());
              }
            });
      } catch (TimeoutException late) {
        throw new IOException("the hand-over did not end within " + HAND_OVER.toSeconds() + " s");
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
        throw new IOException("the hand-over was interrupted");
      }
    }

    @Override
    public void withdraw(String instance, String file) {
      try {
        shell.exec(asDev(instance, SessionLogin.REMOVE, file));
      } catch (IOException | TimeoutException failed) {
        System.err.println("  [pty] a login file was not withdrawn: " + failed.getMessage());
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
      }
    }

    private static List<String> asDev(String instance, String script, String file) {
      return ContainerExec.asDevUser(
          instance, "/", Map.of(), List.of("sh", "-c", script, "sail-login", file));
    }

    @FunctionalInterface
    private interface Finder {
      Optional<BoxInstances.Instance> find(String project, String workspace)
          throws IOException, InterruptedException, TimeoutException;
    }

    private BoxInstances.Instance found(String project, String workspace) throws IOException {
      return found(project, workspace, workspaces::find);
    }

    private BoxInstances.Instance found(String project, String workspace, Finder finder)
        throws IOException {
      Optional<BoxInstances.Instance> found;
      try {
        found = finder.find(project, workspace);
      } catch (IOException | TimeoutException failed) {
        throw new PtyAdmission.Unavailable(failed);
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
        throw new PtyAdmission.Unavailable(interrupted);
      }
      if (found.isEmpty()) {
        var absent = Workspaces.absent(project, workspace);
        throw new PtyAdmission.Absent(absent.reason(), absent.remedy());
      }
      return found.get();
    }

    @Override
    public void enterWorkspace(String project, String workspace, PtyIdentity.Person who, String act)
        throws IOException {
      if (PtyMessage.TEMPLATE_PLACE.equals(workspace)) {
        enterTemplate(project, who);
        return;
      }
      try {
        workspaces.startExisting(
            definitions.require(project),
            workspace,
            owners,
            found -> {
              decide(project, workspace, found, who, Action.USE_WORKSPACE, act);
              WorkspaceDoors.requireStartedByItsThread(
                  WorkspaceDoors.Members.of(new ChannelComputers(db)),
                  who.actor().handle(),
                  project,
                  workspace,
                  found,
                  act);
            });
      } catch (Exception failed) {
        if (failed instanceof InterruptedException) {
          Thread.currentThread().interrupt();
        }
        throw told(failed);
      }
    }

    @Override
    public void enteredWorkspace(String project, String workspace, PtyIdentity.Person who)
        throws IOException {
      if (PtyMessage.TEMPLATE_PLACE.equals(workspace)) {
        admitEditor(project, who);
      }
    }

    @Override
    public void typingWorkspace(String project, String workspace, PtyIdentity.Person who)
        throws IOException {
      if (PtyMessage.TEMPLATE_PLACE.equals(workspace)
          && !new TemplateTypists(db).stillTyping(who.actor(), project)) {
        throw notTheEditor(project);
      }
    }

    private void enterTemplate(String project, PtyIdentity.Person who) throws IOException {
      var admitted = admitEditor(project, who);
      try {
        new TemplateEdit(
                shell,
                shell,
                SailPaths.locksDir(),
                SailPaths.projectsDir(),
                DateTimeUtils::now,
                System::nanoTime)
            .only(admitted)
            .resume(project);
      } catch (TemplateEdit.NotThatEdit takenSince) {
        throw notTheEditor(project);
      } catch (Exception failed) {
        if (failed instanceof InterruptedException) {
          Thread.currentThread().interrupt();
        }
        throw told(failed);
      }
    }

    private static IOException told(Exception failure) {
      return failure instanceof Remedied remedied
          ? Remedied.io(remedied.reason(), remedied.remedy(), remedied.code())
          : new PtyAdmission.Unavailable(PtyAdmission.Unavailable.UNFINISHED, failure);
    }

    private void decide(
        String project,
        String workspace,
        BoxInstances.Instance found,
        PtyIdentity.Person who,
        Action action,
        String act)
        throws IOException {
      var refused =
          Actor.call(
              who.actor(),
              () ->
                  WorkspaceDoors.accessRefusal(
                      Actor.current(),
                      action,
                      project,
                      workspace,
                      found,
                      owners,
                      null,
                      false,
                      WorkspaceDoors.ownThreadComputer(
                          WorkspaceDoors.Members.of(new ChannelComputers(db)),
                          Actor.current(),
                          project,
                          workspace,
                          found)));
      if (refused.isPresent()) {
        throw Remedied.io(refused.get().message(), refused.get().fix());
      }
    }

    @Override
    public boolean chat(String project, String workspace, String session, PtyIdentity.Person who) {
      var person = new FdeStore(db).byHandle(who.actor().handle()).map(FdeStore.Fde::id);
      return new ChatStore(db)
          .find(session)
          .filter(chat -> chat.thread() == null)
          .filter(chat -> !chat.ended())
          .filter(chat -> chat.project().equals(project) && chat.workspace().equals(workspace))
          .filter(chat -> person.filter(chat.opener()::equals).isPresent())
          .isPresent();
    }

    @Override
    public List<String> chats(String instance) {
      return new ChatStore(db).openIn(instance);
    }

    @Override
    public void notifyTerminalSessionsChanged(String project, String workspace, String ownerFde) {
      var targets = new ChannelComputers(db).threadsFor(ownerFde, project, workspace);
      for (var target : targets) {
        TerminalSessionTitleStore.notifySessionsChanged(
            db, target.ownerId(), target.threadId(), DateTimeUtils::now);
      }
    }

    @Override
    public void capturePersonAuth(String instance) {
      PersonAuthMount.captureAsync(shell, instance);
    }

    @Override
    public void captureSignInAuth(
        String instance, String ownerHandle, String harness, String reason) {
      if (!"exited(0)".equals(reason)
          || ownerHandle == null
          || ownerHandle.isBlank()
          || harness == null
          || harness.isBlank()) {
        return;
      }
      if (!PersonAuthMount.captureFromContainer(shell, instance)) {
        return;
      }
      var fdes = new FdeStore(db);
      var person = fdes.byHandle(ownerHandle).orElse(null);
      if (person == null) {
        return;
      }
      AgentAuthStore.recordCaptured(
          db,
          person.id(),
          harness,
          fdes.logins(),
          PersonAuthStore.beside(db.path()),
          DateTimeUtils.now());
    }

    @Override
    public void drainPersonAuthCaptures() {
      PersonAuthMount.drainCaptures();
    }
  }

  record Schema(Sqlite db) implements HostSchema {
    @Override
    public int version() {
      return new SchemaManager(db).currentVersion();
    }

    @Override
    public Migration initialize() {
      var manager = new SchemaManager(db);
      var before = manager.currentVersion();
      manager.migrate();
      return new Migration(before, manager.currentVersion());
    }
  }
}
