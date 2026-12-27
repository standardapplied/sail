/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Action;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.AgentProcess;
import ai.singlr.sail.engine.AgentSession;
import ai.singlr.sail.engine.AgentUnit;
import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.LaunchEnv;
import ai.singlr.sail.engine.SessionLogin;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.HarnessChat;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.harness.SessionForm;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.mainloop.CompanySocketClient;
import ai.singlr.sail.pty.PtyAdmission;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.FdeStore;
import java.io.IOException;
import java.time.Duration;
import java.util.List;
import java.util.Locale;
import java.util.Objects;
import java.util.concurrent.TimeoutException;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.Supplier;

/**
 * How a chat is admitted and its process started, through the pty host's own doors ({@link
 * HostPty#admitWorkspace}, {@link HostPty#admitAgent}, {@link HostPty#enterWorkspace}, {@link
 * HostPty#handOver}, {@link HostPty#withdraw}), so a chat is refused exactly as a pty agent start
 * is, in its words, and signed in as it is: its login handed over as a file its launch reads and
 * removes, never on a command line.
 */
final class ChatLaunch {

  /** Where a chat's process runs. */
  static final String WORKSPACE = ContainerExec.DEV_WORKSPACE;

  /** How long a chat's process may stay idle with no turn open before ending. */
  static final Duration MAX_IDLE = Duration.ofMinutes(30);

  /**
   * A process started for a chat: its {@code handle}, the chat form it speaks ({@code form}) over
   * the {@code wire} made for its launch, its harness's name as a person reads it, the idle while
   * it ends after, what withdraws its login file once it is gone, and what reads a message's {@code
   * attachments} in its workspace.
   */
  record Started(
      AgentProcess.Handle handle,
      HarnessChat form,
      HarnessChat.Wire wire,
      String agent,
      Duration maxIdle,
      Runnable withdraw,
      Runnable captureAuth,
      ChatAttachments attachments) {}

  private final HostPty doors;
  private final FdeStore fdes;
  private final ProjectReader definitions;
  private final AgentProcess processes;
  private final ShellExec shell;
  private final RoleRule roles;
  private final Function<String, Harness> harnesses;
  private volatile Function<String, String> mcpConfig = ignored -> null;
  private volatile Function<String, String> companySocket = ignored -> null;

  /**
   * Admits through {@code doors}, as the FDEs {@code fdes} holds, chats of the projects {@code
   * definitions} reads, with the harness {@code harnesses} names ({@link Harnesses#of}), started as
   * {@code processes}; a process left over is asked after through {@code shell}, and an opener
   * acted as whom {@code roles} says they are.
   */
  ChatLaunch(
      HostPty doors,
      FdeStore fdes,
      ProjectReader definitions,
      AgentProcess processes,
      ShellExec shell,
      RoleRule roles,
      Function<String, Harness> harnesses) {
    this.doors = Objects.requireNonNull(doors, "doors");
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.definitions = Objects.requireNonNull(definitions, "definitions");
    this.processes = Objects.requireNonNull(processes, "processes");
    this.shell = Objects.requireNonNull(shell, "shell");
    this.roles = Objects.requireNonNull(roles, "roles");
    this.harnesses = Objects.requireNonNull(harnesses, "harnesses");
  }

  /**
   * Installs a resolver returning the materialized {@code mcp.json} path for an instance, or null.
   */
  void useMcpConfig(Function<String, String> resolver) {
    this.mcpConfig = Objects.requireNonNull(resolver, "resolver");
  }

  /**
   * Installs a resolver returning the container-side scoped company socket path for a thread chat
   * session id, or null when no company socket is mounted.
   */
  void useCompanySocket(Function<String, String> resolver) {
    this.companySocket = Objects.requireNonNull(resolver, "resolver");
  }

  /**
   * Admits the caller's chat with {@code harness} in {@code mode}, on {@code model} (null for the
   * harness's own, else a model's name a launch may pass on) in their workspace {@code workspace}
   * of {@code project}, signed in with their stored login or, {@code inside}, the harness's own
   * there: only a harness with a chat form, in one of its chat modes, inside only where its chat
   * signs in inside, and as a pty agent start of it is admitted; one with no chat form is sent to a
   * terminal only on a runner with a terminal door ({@code terminal}). Returns the caller's FDE id,
   * the chat's opener.
   */
  String admit(
      String project,
      String workspace,
      String harness,
      String mode,
      String model,
      boolean inside,
      boolean terminal) {
    var agent = harnesses.apply(Strings.requireNonBlank(harness, "harness"));
    Harness.Mode.named(form(agent, inside, terminal).modes(), mode, agent.displayName());
    new HarnessChat.Launch(mode, model, null);
    var person = person();
    ask(
        () -> {
          doors.admitWorkspace(project, workspace, Action.ENTER_WORKSPACE, person);
          return null;
        });
    ask(
        () ->
            doors.admitAgent(
                project, workspace, new PtyMessage.Agent(harness, mode, inside, false), person));
    return fdes.byHandle(person.actor().handle()).map(FdeStore.Fde::id).orElseThrow();
  }

  /**
   * Whether {@code chat} is the caller's, its opener's; when it is, the caller must still be one
   * who may use its workspace, or is refused as the door refuses.
   */
  boolean opens(ChatStore.Chat chat) {
    var caller = fdes.byHandle(Actor.current().handle()).map(FdeStore.Fde::id);
    if (caller.filter(chat.opener()::equals).isEmpty()) {
      return false;
    }
    ask(
        () -> {
          doors.admitWorkspace(chat.project(), chat.workspace(), Action.USE_WORKSPACE, person());
          return null;
        });
    return true;
  }

  /**
   * The mode a chat with {@code harness} that no person chose a mode for is in: its chat form's
   * first.
   */
  String firstMode(String harness) {
    return form(harnesses.apply(Strings.requireNonBlank(harness, "harness")), false, false)
        .modes()
        .getFirst()
        .name();
  }

  /** Whether {@code harness}'s chat takes the sign-in a person made inside their workspace. */
  boolean signsInInside(String harness) {
    return form(harnesses.apply(harness), false, false).signsInInside();
  }

  /**
   * {@code work} done as the person whose FDE id is {@code fdeId}, a chat's opener, as their own
   * credential acts ({@link RoleRule#principal}): no one is there to ask.
   *
   * @throws ApiException when they may no longer act on this box, or are no longer on its roster
   */
  <T> T asPerson(String fdeId, Supplier<T> work) {
    var handle =
        fdes.byId(fdeId)
            .map(FdeStore.Fde::handle)
            .orElseThrow(
                () ->
                    new ApiException(
                        ErrorCode.FORBIDDEN,
                        "The person this chat was opened by is no longer on this box's roster."));
    var person =
        roles
            .principal(RoleRule.Credential.person(handle, Actor.Lane.API))
            .orElseThrow(
                () ->
                    new ApiException(
                        ErrorCode.FORBIDDEN, handle + " may no longer act on this box."));
    return Actor.call(person, work::get);
  }

  /**
   * Starts the process for {@code chat}, as its opener: admitted and signed in as a pty agent start
   * is, its workspace entered (started when stopped), resuming the conversation the harness last
   * named, in the mode it last said, on {@code model} (the person's choice, null for the harness's
   * own), and signed in inside only while its chat form still signs in inside, as at its open.
   * Whatever process its pid file names is halted first ({@link #halted}), however the last one's
   * client ended, and the start refused while it is not proved gone: one conversation, one process.
   * {@code launched} is told {@code true} as the process is about to start, and {@code false} when
   * it then did not, or that {@code true} failed; nothing after the start can fail it, so a process
   * that started is always held. A start has no request to say whether this runner has a terminal
   * door, so a harness that lost its chat form is sent nowhere.
   */
  Started start(ChatStore.Chat chat, String model, Consumer<Boolean> launched) {
    var harness = harnesses.apply(chat.harness());
    var form = form(harness, chat.inside(), false);
    var person = person();
    var project = chat.project();
    var workspace = chat.workspace();
    var login =
        ask(
            () ->
                doors.admitAgent(
                    project,
                    workspace,
                    new PtyMessage.Agent(chat.harness(), chat.mode(), chat.inside(), false),
                    person));
    ask(
        () -> {
          doors.enterWorkspace(project, workspace, person, WorkspaceDoors.AGENT);
          return null;
        });
    if (!halted(chat)) {
      throw new ApiException(
          ErrorCode.AGENT_ALREADY_RUNNING,
          harness.displayName()
              + "'s earlier process for this chat in workspace "
              + workspace
              + " has not ended yet, so the message was not sent.",
          "Send it again in a minute: Sail ends that process first.");
    }
    var idle = MAX_IDLE;
    var file = SessionLogin.file(Ids.newId().toString());
    var instance = instance(chat);
    var unit = AgentUnit.chat(chat.id());
    ask(
        () -> {
          doors.handOver(
              project,
              workspace,
              file,
              login
                  .map(LaunchEnv::loginLines)
                  .orElseGet(() -> LaunchEnv.subscriptionLines(harness)),
              person);
          return null;
        });
    try {
      launched.accept(true);
      var attachments = new ChatAttachments(shell, instance);
      attachments.folder(chat.id());
      var threadChat = chat.thread() != null;
      var launch =
          new HarnessChat.Launch(
              chat.mode(),
              model,
              chat.conversation(),
              AgentUnit.dropsDir(chat.id()),
              login.isPresent(),
              threadChat ? mcpConfig.apply(instance) : null,
              threadChat);
      var wire = form.wire(launch);
      var companySock = threadChat ? companySocket.apply(chat.id()) : null;
      var extraEnv = new java.util.LinkedHashMap<String, String>();
      if (!Strings.isBlank(companySock)) {
        extraEnv.put(CompanySocketClient.SOCKET_ENV, companySock);
      }
      if (threadChat && "claude-code".equals(chat.harness())) {
        extraEnv.put(HarnessChat.DISABLE_CLAUDEAI_MCP_ENV, "false");
      }
      return new Started(
          processes.start(
              instance,
              WORKSPACE,
              extraEnv,
              form.argv(launch),
              unit.pidPath(),
              unit.logPath(),
              file),
          form,
          wire,
          harness.displayName(),
          idle,
          () -> doors.withdraw(instance, file),
          () -> doors.capturePersonAuth(instance),
          attachments);
    } catch (IOException | RuntimeException failed) {
      launched.accept(false);
      doors.withdraw(instance, file);
      throw new ApiException(
          ErrorCode.AGENT_LAUNCH_FAILED,
          harness.displayName() + " did not start in workspace " + workspace + ".",
          "Check that the workspace is running and answers, then send the message again.",
          failed);
    }
  }

  /**
   * Halts the process started for {@code chat} that no pipe of this sail reaches, through the pid
   * file in the chat's own folder, as a live member's left from before a restart is; whether it is
   * known gone. A workspace that does not answer proves nothing.
   */
  boolean halted(ChatStore.Chat chat) {
    var instance = instance(chat);
    var unit = AgentUnit.chat(chat.id());
    return ProcessEnd.halted(
        shell,
        instance,
        unit,
        () ->
            new AgentSession(shell).presence(instance, unit) instanceof AgentSession.Presence.Gone);
  }

  /**
   * Checks that each of {@code paths}, which {@code chat}'s person attaches, is there in its
   * workspace ({@link ChatAttachments#present}).
   */
  void attached(ChatStore.Chat chat, List<String> paths) {
    new ChatAttachments(shell, instance(chat)).present(paths);
  }

  /**
   * Removes {@code chat}'s folder in its workspace, and what its person attached, its process gone:
   * nothing reads them again.
   */
  void forget(ChatStore.Chat chat) {
    try {
      shell.exec(
          ContainerExec.asDevUser(
              instance(chat),
              List.of(
                  "rm",
                  "-rf",
                  "--one-file-system",
                  "--",
                  AgentUnit.dropsDir(chat.id()),
                  AgentUnit.chatDir(chat.id()))));
    } catch (IOException | TimeoutException unanswered) {
      System.err.println(
          "  [chat] the folder of chat " + chat.id() + " stays: " + unanswered.getMessage());
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    }
  }

  /** Drains any in-flight background person auth captures on host shutdown. */
  void closeAuthCapturer() {
    doors.drainPersonAuthCaptures();
  }

  private static String instance(ChatStore.Chat chat) {
    return chat.project() + "-" + chat.workspace();
  }

  /**
   * Why {@code harness} has no chat: sent to a terminal only where this runner opens one for it, by
   * the rule its offer keeps its forms by ({@link AgentOffer#opens}), and to nothing else.
   */
  private static String noChat(Harness harness, boolean terminal) {
    return AgentOffer.opens(harness, terminal).contains(SessionForm.TERMINAL)
        ? harness.displayName() + " has no chat form; start it in a terminal."
        : harness.displayName() + " has no chat form.";
  }

  /**
   * {@code harness}'s chat form, for a chat signed in {@code inside} the workspace only when that
   * form signs in inside ({@link HarnessChat#signsInInside}), on a runner with a terminal door or
   * not ({@code terminal}).
   *
   * @throws IllegalArgumentException for a harness with no chat form, or an inside sign-in its chat
   *     does not take
   */
  static HarnessChat form(Harness harness, boolean inside, boolean terminal) {
    var form =
        harness.chat().orElseThrow(() -> new IllegalArgumentException(noChat(harness, terminal)));
    if (inside && !form.signsInInside()) {
      throw new IllegalArgumentException(
          harness.displayName()
              + "'s chat takes your stored API key here, not the sign-in made in the workspace.");
    }
    return form;
  }

  private static PtyIdentity.Person person() {
    return new PtyIdentity.Person(Actor.current());
  }

  /** A door of the pty host's that answers, asked as a route asks. */
  @FunctionalInterface
  private interface Door<T> {
    T ask() throws IOException;
  }

  /**
   * What {@code door} answers, or its refusal as the API says it: its own code when it names one,
   * its words as they are.
   */
  private static <T> T ask(Door<T> door) {
    try {
      return door.ask();
    } catch (IOException refused) {
      throw switch (refused) {
        case PtyAdmission.Absent absent -> ApiException.of(ErrorCode.NOT_FOUND, absent);
        case PtyAdmission.Unavailable unavailable ->
            ApiException.of(ErrorCode.CONTAINER_ERROR, unavailable);
        case Remedied remedied when Strings.isNotBlank(remedied.code()) ->
            ApiException.of(ErrorCode.valueOf(remedied.code().toUpperCase(Locale.ROOT)), refused);
        default -> ApiException.of(ErrorCode.FORBIDDEN, refused);
      };
    }
  }
}
