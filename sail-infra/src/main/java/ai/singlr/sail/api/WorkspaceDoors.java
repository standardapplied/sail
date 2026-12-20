/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.Refusal;
import ai.singlr.sail.access.Resource;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerState;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.WorkspaceOwner;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.pty.PtyAdmission;
import ai.singlr.sail.store.ChannelComputers;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.LoginStore;
import ai.singlr.sail.store.ProjectStore;
import java.io.IOException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.Callable;
import java.util.function.BiConsumer;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.Predicate;

/**
 * A person's doors to a workspace beside a terminal, at the CLI and the API alike: make their own,
 * start, stop or delete one. Each is decided as Enter a workspace on the workspace's owner (R10),
 * the bound actor being the caller, after the project's audience, on the instance the workspace's
 * locked entry found. On a node, a workspace nobody owns is its keeper's, the node's own person.
 */
public final class WorkspaceDoors {

  /** What the store says of threads' own computers ({@link ChannelComputers}). */
  public interface Members {

    /**
     * No thread's computer, nor one started by its thread: a door that admits by scope alone and
     * starts no thread's computer (the host's command line).
     */
    Members NONE =
        new Members() {
          @Override
          public boolean owns(String handle, String project, String workspace, String threadId) {
            return false;
          }

          @Override
          public Optional<ComputerStore.State> state(
              String project, String workspace, String threadId) {
            return Optional.empty();
          }
        };

    /** What {@code computers} says. */
    static Members of(ChannelComputers computers) {
      Objects.requireNonNull(computers, "computers");
      return new Members() {
        @Override
        public boolean owns(String handle, String project, String workspace, String threadId) {
          return computers.owns(handle, project, workspace, threadId);
        }

        @Override
        public Optional<ComputerStore.State> state(
            String project, String workspace, String threadId) {
          return computers.state(project, workspace, threadId);
        }
      };
    }

    /**
     * Whether workspace {@code workspace} of {@code project} is the own computer of thread {@code
     * threadId}, a thread the person {@code handle} owns in the channel whose Environment the
     * project is and of which they are still a member ({@link ChannelComputers#owns}).
     */
    boolean owns(String handle, String project, String workspace, String threadId);

    /**
     * The state of thread {@code threadId}'s own computer when it is workspace {@code workspace} of
     * {@code project}; starting or running when its thread began its start, under its owner's cap
     * ({@link ChannelComputers#state}).
     */
    Optional<ComputerStore.State> state(String project, String workspace, String threadId);
  }

  private final Workspaces workspaces;
  private final WorkspaceHoldings holdings;
  private final WorkspaceSignIns signIns;
  private final Function<String, WorkspaceOwner> owners;
  private final SessionYield sessions;
  private final BiConsumer<String, String> forget;
  private final String keeper;
  private final Members members;

  /**
   * @param workspaces the box's workspaces
   * @param shell runs the delete's read and the sign-ins' read in a workspace
   * @param owners the person, by handle, a workspace is given the credentials of
   * @param sessions ends the terminals of a workspace stopped or deleted with force, saying why
   * @param forget erases what this box keeps of a workspace it deleted, by project and name: its
   *     chats
   * @param keeper the node's own person on a node; null on main or a standalone box
   * @param members whose thread's own computer a workspace is, by the store: its owner, a member of
   *     the thread's channel, reaches it whatever their scope (V5 rule 5)
   */
  public WorkspaceDoors(
      Workspaces workspaces,
      ShellExec shell,
      Function<String, WorkspaceOwner> owners,
      SessionYield sessions,
      BiConsumer<String, String> forget,
      String keeper,
      Members members) {
    this.workspaces = Objects.requireNonNull(workspaces, "workspaces");
    this.holdings = new WorkspaceHoldings(shell);
    this.signIns = new WorkspaceSignIns(shell);
    this.owners = Objects.requireNonNull(owners, "owners");
    this.sessions = Objects.requireNonNull(sessions, "sessions");
    this.forget = Objects.requireNonNull(forget, "forget");
    this.keeper = keeper;
    this.members = Objects.requireNonNull(members, "members");
  }

  /**
   * Whether {@code found}, workspace {@code name} of {@code project}, is the own computer of the
   * thread its instance is labelled for, and {@code members} says that thread is {@code actor}'s,
   * in a channel they are still a member of: the label names the thread, the store whose it is.
   */
  static boolean ownThreadComputer(
      Members members, Actor actor, String project, String name, BoxInstances.Instance found) {
    return found
        .key(BoxInstances.THREAD_KEY)
        .filter(thread -> members.owns(actor.handle(), project, name, thread))
        .isPresent();
  }

  /**
   * Refuses starting {@code found}, workspace {@code name} of {@code project}, for {@code handle}
   * when it is a thread's own computer that is not running and its thread did not begin this start,
   * as {@code members} says: a thread's computer is started on one path, its thread's ({@code
   * computer:start}, its Terminal, its agent's turn), which its owner's cap of computers running
   * decides (V5 rule 13). A door that names the workspace says so, its thread's last start that
   * failed as failed, and {@code act} is not done; its owner (by its label) is sent to the thread,
   * anyone else told only its owner starts it.
   */
  static void requireStartedByItsThread(
      Members members,
      String handle,
      String project,
      String name,
      BoxInstances.Instance found,
      String act) {
    if (found.state() instanceof ContainerState.Running) {
      return;
    }
    var thread = found.key(BoxInstances.THREAD_KEY).filter(Strings::isNotBlank);
    if (thread.isEmpty()) {
      return;
    }
    var owner = found.key(BoxInstances.OWNER_KEY).equals(Optional.ofNullable(handle));
    if (thread.get().startsWith(ChannelComputers.SIGN_IN_TAG_PREFIX)) {
      if (owner && members.owns(handle, project, name, thread.get())) {
        return;
      }
      throw new ApiException(
          ErrorCode.CONFLICT,
          "Sign-in workspace " + name + " is stopped, so " + act + ".",
          Remedy.of(NOT_THE_OWNERS));
    }
    var state = members.state(project, name, thread.get());
    if (state.filter(ComputerStore.State::up).isPresent()) {
      return;
    }
    var failed = state.filter(ComputerStore.State.FAILED::equals).isPresent();
    throw new ApiException(
        ErrorCode.CONFLICT,
        "Thread computer "
            + name
            + (failed ? " could not start" : " is stopped, and only its thread starts it")
            + ", so "
            + act
            + ".",
        Remedy.of(
            !owner
                ? NOT_THE_OWNERS
                : failed
                    ? "Start computer in its thread tries again."
                    : "Start it in its thread: Start computer, or open the thread's Terminal."));
  }

  /** What anyone but its owner is told of a thread's computer a door would not start. */
  static final String NOT_THE_OWNERS = "Only its thread's owner starts it, from the thread.";

  /**
   * Why {@code actor} may not enter workspace {@code name} of {@code project}, owned by {@code
   * owner} (none for no one's): empty when it may. On a node ({@code keeper} its own person, null
   * elsewhere) a workspace no one owns is the keeper's, and a person the node caps is told their
   * workspaces live on main. A project outside the actor's audience is refused as one this box does
   * not hold.
   */
  public static Optional<Refusal> refusal(
      Actor actor, String project, String name, String owner, String keeper) {
    return decided(
        actor, Action.ENTER_WORKSPACE, project, name, owner == null ? keeper : owner, keeper);
  }

  /**
   * Access's refusal of {@code actor} entering workspace {@code name} of {@code project}, {@code
   * found}: decided on its labelled owner, the node's own person ({@code keeper}) keeping what no
   * one is labelled for ({@link #refusal}). One labelled for a person the node does not hold by id
   * ({@code another}, N1) is no one's to Access, never the node's person's, so it refuses only what
   * the actor may not do whoever owned it, and N1 says why no one acts on it. A thread's own
   * computer its owner reaches as a member of the thread's channel ({@code throughChannel}, a fact
   * its caller found in the store) is decided as such (V5 rule 5).
   */
  static Optional<Refusal> accessRefusal(
      Actor actor,
      Action action,
      String project,
      String name,
      BoxInstances.Instance found,
      Function<String, WorkspaceOwner> owners,
      String keeper,
      boolean another,
      boolean throughChannel) {
    if (!another) {
      return decided(
          actor,
          action,
          workspaceOf(
              name, project, Workspaces.ownerOf(found, owners).orElse(keeper), throughChannel),
          keeper);
    }
    return decided(actor, action, workspaceOf(name, project, null, throughChannel), keeper)
        .filter(refused -> refused.kind() != Refusal.Kind.NOT_OWNER);
  }

  private static Resource workspaceOf(
      String name, String project, String owner, boolean throughChannel) {
    var workspace = Resources.workspace(name, project, owner);
    return throughChannel ? Resources.throughChannel(workspace) : workspace;
  }

  private static Optional<Refusal> decided(
      Actor actor, Action action, String project, String name, String decided, String keeper) {
    return decided(actor, action, Resources.workspace(name, project, decided), keeper);
  }

  private static Optional<Refusal> decided(
      Actor actor, Action action, Resource workspace, String keeper) {
    var project = workspace.project();
    return switch (Access.decide(actor, action, workspace)) {
      case Decision.Allowed allowed -> Optional.empty();
      case Decision.NotFound unread -> throw ProjectReader.absent(project);
      case Decision.Refused refused ->
          Optional.of(
              onTheNode(
                  refused.refusal(),
                  actor,
                  keeper,
                  " creates or enters a workspace; another person's workspaces live on main.",
                  "Workspaces are created on main: create yours there."));
    };
  }

  /**
   * Refuses the bound actor building {@code project}'s template, as {@code catalog} holds it,
   * unless an admin, as Access's table has it: a member is told only an admin builds it, a node's
   * own person among them; on a node ({@code keeper} its own person, null elsewhere) a person the
   * node caps is told the templates of their workspaces are built on main.
   */
  static void requireBuild(ProjectStore catalog, String project, String keeper) {
    ProjectGate.refusing(catalog, Action.BUILD_TEMPLATE, project)
        .map(
            refusal ->
                refusal.kind() == Refusal.Kind.ADMIN_ONLY
                    ? new Refusal(
                        Refusal.Kind.ADMIN_ONLY,
                        "Only an admin builds " + project + "'s template.",
                        "Ask an admin to build it.")
                    : onTheNode(
                        refusal,
                        Actor.current(),
                        keeper,
                        " builds a template; "
                            + project
                            + "'s template for your workspaces is built on main.",
                        "Templates are built on main, where your workspaces are created."))
        .ifPresent(WorkspaceDoors::refuse);
  }

  /** Throws the refusal of {@link #refusal}, with its code, when there is one. */
  public static void requireEnter(
      Actor actor, String project, String name, String owner, String keeper) {
    refusal(actor, project, name, owner, keeper).ifPresent(WorkspaceDoors::refuse);
  }

  /**
   * The refusal a person a node caps to a viewer is given there: where their workspaces live,
   * rather than that their credential reads alone.
   */
  private static Refusal onTheNode(
      Refusal refusal, Actor actor, String keeper, String onlyTheKeeper, String fix) {
    if (keeper == null
        || refusal.kind() != Refusal.Kind.READ_ONLY
        || keeper.equals(actor.handle())) {
      return refusal;
    }
    return new Refusal(
        Refusal.Kind.READ_ONLY,
        "This box is " + keeper + "'s node, where only " + keeper + onlyTheKeeper,
        fix);
  }

  /**
   * {@code door}'s answer, its refusals as the API says them: a busy runner, a refusal of what the
   * workspace or the request is, and Incus failing, each with its own code. Only words written for
   * a person ({@link Remedied}) reach one: any other failure, a tool's output say, goes to the log,
   * and the person reads {@link PtyAdmission.Unavailable#UNFINISHED}.
   */
  static <T> T answered(Callable<T> door) {
    try {
      return door.call();
    } catch (ApiException | IllegalArgumentException refused) {
      throw refused;
    } catch (Workspaces.Busy busy) {
      throw new ApiException(ErrorCode.RUNNER_BUSY, busy.getMessage());
    } catch (Workspaces.Absent absent) {
      throw ApiException.of(ErrorCode.NOT_FOUND, absent);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw new ApiException(ErrorCode.INTERNAL, "Interrupted.", interrupted);
    } catch (Exception failed) {
      if (failed instanceof Remedied) {
        throw ApiException.of(
            failed instanceof IllegalStateException
                ? ErrorCode.CONFLICT
                : ErrorCode.CONTAINER_ERROR,
            failed);
      }
      ApiLog.unexpected("a workspace door", failed);
      throw new ApiException(
          ErrorCode.CONTAINER_ERROR,
          PtyAdmission.Unavailable.UNFINISHED,
          PtyAdmission.Unavailable.REMEDY,
          failed);
    }
  }

  /**
   * Makes workspace {@code name} of {@code config}'s project, the bound actor's own, labelled with
   * {@code keys} besides: a credential that names no person makes none.
   */
  public Workspaces.Created create(
      ProjectDefinition config, String name, Path files, Predicate<String> held, List<String> keys)
      throws Exception {
    var actor = Actor.current();
    if (Strings.isBlank(actor.handle())) {
      throw new ApiException(
          ErrorCode.FORBIDDEN,
          "This credential names no person, and a workspace is created for the person who asks.");
    }
    if ((name.startsWith(THREADS_PREFIX)
            || name.startsWith(ChannelComputers.SIGN_IN_WORKSPACE_PREFIX))
        && keys.stream().noneMatch(key -> key.startsWith(BoxInstances.THREAD_KEY + "="))) {
      throw new FieldsRefused(THREADS_NAMES, Map.of("name", THREADS_NAMES));
    }
    var thread =
        keys.stream()
            .filter(key -> key.startsWith(BoxInstances.THREAD_KEY + "="))
            .map(key -> key.substring(BoxInstances.THREAD_KEY.length() + 1))
            .filter(id -> members.owns(actor.handle(), config.name(), name, id))
            .findFirst();
    decided(
            actor,
            Action.ENTER_WORKSPACE,
            workspaceOf(name, config.name(), actor.handle(), thread.isPresent()),
            keeper)
        .ifPresent(WorkspaceDoors::refuse);
    return workspaces.createFromCurrent(config, name, files, actor.handle(), owners, held, keys);
  }

  /** Starts workspace {@code name}, given its owner's credentials again. */
  public Workspaces.Changed start(ProjectDefinition config, String name) throws Exception {
    return workspaces.start(config, name, owners, found -> entering(config.name(), name, found));
  }

  /** Starts workspace {@code name} for a shell, and answers its instance. */
  public String startExisting(ProjectDefinition config, String name) throws Exception {
    var project = config.name();
    return workspaces.startExisting(
        config,
        name,
        owners,
        found -> {
          decide(project, name, found, Action.USE_WORKSPACE, TERMINAL);
          requireStartedByItsThread(
              members, Actor.current().handle(), project, name, found, TERMINAL);
        });
  }

  /**
   * Stops workspace {@code name}, unless a run of its spec ({@code live}) lives in it; its open
   * terminals are told who stopped it.
   */
  public Workspaces.Changed stop(String project, String name, Predicate<String> live)
      throws Exception {
    return workspaces.stop(
        project,
        name,
        live,
        found -> decide(project, name, found, Action.ENTER_WORKSPACE, STOPPED),
        found -> endTerminals(project, name, "stopped"));
  }

  /**
   * Deletes workspace {@code name} once {@code confirm} returns, unless a run of its spec ({@code
   * live}) lives in it, whatever {@code force}, all under the workspace's lock. Without force, what
   * the workspace holds is read first ({@link WorkspaceHoldings}, a stopped one started for the
   * read and stopped again when the delete is refused), and the delete is refused naming it, with
   * {@code forced} as the remedy; with it, its open terminals are told who deleted it. Once it is
   * deleted, what the box keeps of it goes too: its chats.
   */
  public Workspaces.Changed delete(
      ProjectDefinition config,
      String name,
      Predicate<String> live,
      boolean force,
      Remedy forced,
      Consumer<String> confirm)
      throws Exception {
    var project = config.name();
    var deleted =
        workspaces.delete(
            project,
            name,
            live,
            found -> decide(project, name, found, Action.ENTER_WORKSPACE, DELETED),
            found -> {
              if (!force) {
                workspaces.whileRunning(
                    found,
                    running ->
                        holdings.requireNothingIn(
                            config, running, whose(project, name, found), forced));
              }
              confirm.accept(found.name());
              if (force) {
                endTerminals(project, name, "deleted");
              }
            });
    forget.accept(project, name);
    return deleted;
  }

  /**
   * What can start in workspace {@code name} of {@code config}'s project for the bound actor, who
   * may enter it: nothing, said why, when it is not theirs or its person is gone; else each harness
   * Sail knows, with its person's default key from {@code fdes}, if any, and why one the project
   * does not install does not start. The same decisions a terminal Create of an agent makes ({@link
   * AgentStarts}), on the workspace's instance as Incus answers for it alone ({@link
   * Workspaces#findOne}), never a list of every instance's state, since a person waits on this
   * answer to see New session. Whether a running workspace holds each installed harness's own
   * sign-in is read in it ({@link WorkspaceSignIns}) only when asked ({@code readSignIns}), since
   * that runs each harness's status there and New session does not wait for it; a stopped one is
   * not started to read it. A harness that read finds not in the workspace, which its template was
   * built without, does not start, said why ({@link AgentStarts#notInWorkspace}). Each offer holds
   * the forms this runner opens, a terminal only with its door ({@code terminal}), as {@link
   * AgentOffersResponse#opening} keeps them, and the answer says whether it has that door.
   */
  public AgentOffersResponse agents(
      ProjectDefinition config, String name, FdeStore fdes, boolean terminal, boolean readSignIns)
      throws Exception {
    var project = config.name();
    var found =
        workspaces.findOne(project, name).orElseThrow(() -> Workspaces.absent(project, name));
    decide(project, name, found, Action.ENTER_WORKSPACE, AGENT);
    var person = AgentStarts.person(found, owners, keeper);
    var running = found.state() instanceof ContainerState.Running;
    var refused =
        labelledForAnother(project, name, found, owners, AGENT, keeper != null)
            .or(() -> AgentStarts.notTheirs(name, person, Actor.current().handle()));
    if (refused.isPresent()) {
      return new AgentOffersResponse(
          project, name, person, running, terminal, refused.get().error(), List.of());
    }
    var fdeId = owners.apply(person).id();
    var refusals = new HashMap<Harness, AgentStarts.OfferRefusal>();
    for (var harness : Harnesses.all()) {
      AgentStarts.notInstalled(config, harness)
          .ifPresent(refusal -> refusals.put(harness, refusal));
    }
    var installed =
        Harnesses.all().stream().filter(harness -> !refusals.containsKey(harness)).toList();
    var held =
        running && readSignIns
            ? signIns.held(found.name(), installed)
            : Optional.<Map<String, WorkspaceSignIns.Held>>empty();
    var offered = new ArrayList<AgentOffer>();
    for (var harness : Harnesses.all()) {
      var read = held.map(answers -> answers.get(harness.yamlName()));
      if (read.filter(WorkspaceSignIns.Held.NOT_INSTALLED::equals).isPresent()) {
        refusals.put(harness, AgentStarts.notInWorkspace(harness));
      }
      if (refusals.containsKey(harness)) {
        offered.add(new AgentOffer(harness, null, false, null, refusals.get(harness), terminal));
        continue;
      }
      var signedIn = read.map(WorkspaceSignIns.Held.SIGNED_IN::equals).orElse(null);
      var key = fdes.logins().defaultFor(fdeId, harness).map(LoginStore.Login::row).orElse(null);
      offered.add(new AgentOffer(harness, key, true, signedIn, null, terminal));
    }
    return AgentOffersResponse.opening(project, name, person, running, terminal, offered);
  }

  /**
   * How a thread's own computer is named ({@code ComputerRules.nameOf}), and no other workspace.
   */
  static final String THREADS_PREFIX = "t-";

  /** What a workspace named like a thread's computer is refused with. */
  static final String THREADS_NAMES =
      "A workspace name starting t- is kept for threads' computers: choose another name.";

  /** What a door does, as its refusal says it is not done. */
  static final String STARTED = "it is not started";

  static final String STOPPED = "it is not stopped";
  static final String DELETED = "it is not deleted";
  public static final String TERMINAL = "no terminal opens in it";
  static final String AGENT = "no agent starts in it";
  public static final String FILES = "its files are not read or changed";

  /**
   * Refuses the bound actor workspace {@code found} unless {@code action} on it is theirs (Enter a
   * workspace to start, stop, delete it or ask what starts there; Use a workspace for a shell in
   * it); and on a node (N1), one labelled for a person this box does not hold by id, whoever may
   * otherwise enter it there, so {@code act} is never done in it as the node's own person.
   */
  private void decide(
      String project, String name, BoxInstances.Instance found, Action action, String act) {
    var another =
        keeper == null
            ? Optional.<ApiException>empty()
            : labelledForAnother(project, name, found, owners, act, true);
    var actor = Actor.current();
    accessRefusal(
            actor,
            action,
            project,
            name,
            found,
            owners,
            keeper,
            another.isPresent(),
            ownThreadComputer(members, actor, project, name, found))
        .ifPresent(WorkspaceDoors::refuse);
    another.ifPresent(
        refused -> {
          throw refused;
        });
  }

  /**
   * As {@link #decide} for starting the workspace, and refused when its owner is no longer active
   * here, so none is given, and when it is a thread's computer its thread did not start ({@link
   * #requireStartedByItsThread}).
   */
  private void entering(String project, String name, BoxInstances.Instance found) {
    decide(project, name, found, Action.ENTER_WORKSPACE, STARTED);
    Workspaces.goneOwner(found, owners)
        .ifPresent(
            gone -> {
              throw goneOwner(project, name, found, gone, STARTED, keeper != null);
            });
    requireStartedByItsThread(members, Actor.current().handle(), project, name, found, STARTED);
  }

  /**
   * Why {@code act} is not done in workspace {@code name} of {@code project}, {@code found}, for
   * anyone, when its label names a person this box does not hold by the id it stores: one gone from
   * the box ({@code owner_gone}), or another person of the label's handle, or a label with no id
   * ({@code not_your_workspace}). Empty for a workspace labelled for a person here by id, or for no
   * one. Only the box's pass makes such a workspace nobody's; on a node ({@code onNode}) no door is
   * offered for it, and on main an admin may delete it.
   */
  public static Optional<ApiException> labelledForAnother(
      String project,
      String name,
      BoxInstances.Instance found,
      Function<String, WorkspaceOwner> owners,
      String act,
      boolean onNode) {
    var handle = found.key(BoxInstances.OWNER_KEY).filter(Strings::isNotBlank);
    if (handle.isEmpty() || Workspaces.ownerOf(found, owners).isPresent()) {
      return Optional.empty();
    }
    var gone = Workspaces.goneOwner(found, owners);
    if (gone.isPresent()) {
      return Optional.of(goneOwner(project, name, found, gone.get(), act, onNode));
    }
    var labelled =
        found.key(BoxInstances.OWNER_ID_KEY).isEmpty()
            ? "labelled for " + handle.get() + " without the id that says which " + handle.get()
            : "labelled for a person this box does not know as " + handle.get();
    return Optional.of(
        new ApiException(
            ErrorCode.NOT_YOUR_WORKSPACE,
            name + " is " + labelled + ", so " + act + thePass(found),
            Remedy.NONE));
  }

  /**
   * What the box's pass does of workspace {@code found}, labelled for a person it does not hold, as
   * the end of a sentence about an act refused there: once a strip of it has failed and that was
   * written on it, that it has not been able to leave it nobody's, for the reason the strip gave,
   * and when it tries again; otherwise only what is true whether or not a try has failed unwritten,
   * that the act waits for the pass.
   */
  private static String thePass(BoxInstances.Instance found) {
    return Workspaces.Unreached.of(found)
        .map(
            unreached ->
                "; the box's pass has not been able to leave it nobody's ("
                    + unreached.reason()
                    + ") and tries again at "
                    + DateTimeUtils.format(unreached.retry())
                    + ".")
        .orElse(" until the box's pass leaves it nobody's.");
  }

  /**
   * Why {@code act} is not done in workspace {@code name} of {@code project}, {@code found},
   * labelled for {@code gone}, no longer active here, and on main ({@code onNode} false) how an
   * admin is rid of it meanwhile.
   */
  static ApiException goneOwner(
      String project,
      String name,
      BoxInstances.Instance found,
      String gone,
      String act,
      boolean onNode) {
    return new ApiException(
        ErrorCode.OWNER_GONE,
        name
            + " is "
            + gone
            + "'s workspace, and "
            + gone
            + " is no longer active here, so "
            + act
            + thePass(found),
        onNode
            ? Remedy.NONE
            : Remedy.of(
                "Delete it meanwhile with: ",
                Remedy.sail("project workspace delete", project, name, "--force"),
                "."));
  }

  /**
   * Ends the open terminals of workspace {@code name}, each told the workspace is being {@code
   * done} and by whom: run under the workspace's lock once every check that could refuse the act
   * has passed, just before it, so the line is true whether the act then succeeds or Incus fails it
   * (the act's failure goes to whoever asked for it). A host that cannot be told leaves them to end
   * with the workspace, and that is said on the server's log.
   */
  private void endTerminals(String project, String name, String done) {
    var who = Objects.requireNonNullElse(Actor.current().handle(), "an admin");
    try {
      var workspace = "Workspace " + name + " of " + project;
      sessions.endIn(
          project,
          name,
          new SessionYield.Ending(
              workspace + " is being " + done + " by " + who + ", which ends this terminal.",
              workspace + " was " + done + " by " + who + "."));
    } catch (IOException untold) {
      System.err.println(
          "  [workspaces] the terminals of workspace "
              + name
              + " of "
              + project
              + " end without being told why: "
              + Remedied.reasonOf(untold));
    }
  }

  /** "workspace try of acme", and the owner's name beside it when the caller is not the owner. */
  private String whose(String project, String name, BoxInstances.Instance found) {
    var owner = Workspaces.ownerOf(found, owners);
    var theirs =
        owner.isPresent() && !owner.get().equals(Actor.current().handle())
            ? ", " + owner.get() + "'s,"
            : "";
    return "workspace " + name + " of " + project + theirs;
  }

  private static void refuse(Refusal refusal) {
    throw Refusals.exception(refusal);
  }
}
