/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.SailVersion;
import ai.singlr.sail.common.PrivateDirectory;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.pty.Account;
import ai.singlr.sail.pty.PtyAdmission;
import ai.singlr.sail.pty.PtyChildShim;
import ai.singlr.sail.pty.PtyEvents;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtySession;
import ai.singlr.sail.pty.PtySessionHost;
import ai.singlr.sail.pty.PtyWire;
import ai.singlr.sail.store.LoginStore;
import ai.singlr.sail.store.RunnerStore;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.StandardProtocolFamily;
import java.net.UnixDomainSocketAddress;
import java.nio.channels.Channels;
import java.nio.channels.SocketChannel;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicBoolean;
import jdk.net.ExtendedSocketOptions;

/**
 * Worker-side embedded {@link PtySessionHost} bound strictly to a private {@code 0700} Unix domain
 * socket (zero TCP ports exposed on the worker). Serves full-fidelity {@code SAILPT10} terminal,
 * files, {@code OscAttention} (L1), detached {@code OSC 7501;?} auto-reply (L2), and {@code
 * sign_in} sessions over {@link RunnerStreamMux} streams initiated by the control plane.
 */
public final class RunnerPtyHost implements AutoCloseable {

  private static final System.Logger LOG = System.getLogger(RunnerPtyHost.class.getName());
  private static final long JOURNAL_CAPACITY = 4L * 1024 * 1024;
  private static final int BUFFER_BYTES = 16 * 1024;
  private static final int MAX_LIST_LIMIT = 200;
  private static final int MAX_LIST_FRAME_BYTES = 1024 * 1024;
  private static final String HANDLE_PREFIX = "handle:";

  private final RunnerStore.Kind kind;
  private final RunnerComputerExecutor computers;
  private final Path socketPath;
  private final PtySessionHost host;
  private final RemoteCompanySocketProxy.ReverseCaller reverseCaller;
  private final AtomicBoolean closed = new AtomicBoolean(false);
  private final Thread sweepThread;

  public RunnerPtyHost(
      RunnerStore.Kind kind,
      RunnerComputerExecutor computers,
      Path runtimeDir,
      RemoteCompanySocketProxy.ReverseCaller reverseCaller)
      throws IOException {
    this.kind = Objects.requireNonNull(kind, "kind");
    this.computers = Objects.requireNonNull(computers, "computers");
    Objects.requireNonNull(runtimeDir, "runtimeDir");
    this.reverseCaller = reverseCaller;
    PrivateDirectory.ensure(runtimeDir);
    var sessionsDir = runtimeDir.resolve("sessions");
    PrivateDirectory.ensure(sessionsDir);
    this.socketPath = runtimeDir.resolve("pty.sock");
    var selfUser = Account.current().name();
    var adapter = new WorkerPtyAdapter(selfUser);
    var handoff =
        new PtySessionHost.Handoff(
            ai.singlr.sail.pty.SdNotify.NONE, Map.of(), RunnerPtyHost::shimCommand);
    this.host =
        new PtySessionHost(
            socketPath,
            sessionsDir,
            JOURNAL_CAPACITY,
            adapter,
            adapter,
            new WorkerPtyEvents(),
            SailVersion.version(),
            handoff,
            PtySessionHost.Network.NONE);
    this.host.start();
    this.sweepThread =
        Thread.ofVirtual()
            .name("sail-runner-pty-sweep")
            .start(
                () -> {
                  while (!closed.get()) {
                    try {
                      Thread.sleep(30_000L);
                      host.sweep(System.nanoTime());
                    } catch (InterruptedException e) {
                      Thread.currentThread().interrupt();
                      break;
                    } catch (RuntimeException ignored) {
                      var unused = ignored;
                    }
                  }
                });
  }

  /** Lists live sessions visible to {@code handle}, optionally filtered by project/workspace. */
  public Map<String, Object> listSessions(String handle, String project, String workspace)
      throws IOException {
    var safeHandle = Strings.requireNonBlank(handle, "handle");
    var sessions = new ArrayList<Map<String, Object>>();
    try (var channel = SocketChannel.open(StandardProtocolFamily.UNIX)) {
      channel.connect(UnixDomainSocketAddress.of(socketPath));
      PtyWire.handshake(channel, channel);
      PtyWire.write(channel, new PtyMessage.Hello(HANDLE_PREFIX + safeHandle));
      if (!(PtyWire.read(channel, MAX_LIST_FRAME_BYTES) instanceof PtyMessage.Welcome)) {
        return Map.of("sessions", sessions);
      }
      String after = "";
      while (true) {
        PtyWire.write(channel, new PtyMessage.ListSessions(after, MAX_LIST_LIMIT, ""));
        var reply = PtyWire.read(channel, MAX_LIST_FRAME_BYTES);
        if (!(reply instanceof PtyMessage.Sessions(var page, var next))) {
          break;
        }
        for (var info : page) {
          if (Strings.isNotBlank(project) && !project.equals(info.project())) {
            continue;
          }
          if (Strings.isNotBlank(workspace) && !workspace.equals(info.workspace())) {
            continue;
          }
          sessions.add(PtySessionCodec.encode(info));
        }
        if (Strings.isBlank(next)) {
          break;
        }
        after = next;
      }
    }
    return Map.of("sessions", sessions);
  }

  /**
   * Opens a raw {@code SAILPT10} stream bridged directly to the embedded {@link PtySessionHost}
   * Unix socket using a single-use scoped ticket that enforces the exact {@code action}/{@code
   * project}/{@code workspace}/{@code session} bounds authorized by the control plane.
   */
  public void openStream(Map<String, Object> header, RunnerStreamMux.MultiplexedStream stream)
      throws IOException {
    var handle = header.get("handle") instanceof String s && !s.isBlank() ? s : null;
    var action = header.get("action") instanceof String s && !s.isBlank() ? s : null;
    var project = header.get("project") instanceof String s ? s : "";
    var workspace = header.get("workspace") instanceof String s ? s : "";
    var session = header.get("session") instanceof String s ? s : "";
    if (handle == null || action == null) {
      throw new IllegalArgumentException("PTY stream header requires 'handle' and 'action'.");
    }
    PtyMessage.TicketAction ticketAction;
    String target;
    String ticketWorkspace;
    switch (action) {
      case "open" -> {
        if (Strings.isBlank(project) || Strings.isBlank(workspace)) {
          throw new IllegalArgumentException(
              "PTY 'open' stream header requires 'project' and 'workspace'.");
        }
        ticketAction = PtyMessage.TicketAction.OPEN;
        target = project;
        ticketWorkspace = workspace;
      }
      case "attach" -> {
        if (Strings.isBlank(session)) {
          throw new IllegalArgumentException("PTY 'attach' stream header requires 'session'.");
        }
        ticketAction = PtyMessage.TicketAction.ATTACH;
        target = session;
        ticketWorkspace = "";
      }
      case "files" -> {
        if (Strings.isBlank(project) || Strings.isBlank(workspace)) {
          throw new IllegalArgumentException(
              "PTY 'files' stream header requires 'project' and 'workspace'.");
        }
        ticketAction = PtyMessage.TicketAction.FILES;
        target = project;
        ticketWorkspace = workspace;
      }
      default -> throw new IllegalArgumentException("Unsupported PTY stream action: " + action);
    }
    var scopedTicket =
        host.issueScopedTicket(HANDLE_PREFIX + handle, ticketAction, target, ticketWorkspace);
    SocketChannel channel = null;
    try {
      channel = SocketChannel.open(StandardProtocolFamily.UNIX);
      channel.connect(UnixDomainSocketAddress.of(socketPath));
      PtyWire.handshake(channel, channel);
      PtyWire.write(channel, new PtyMessage.Hello(scopedTicket));
    } catch (IOException | RuntimeException e) {
      host.revokeScopedTicket(scopedTicket);
      if (channel != null) {
        try {
          channel.close();
        } catch (IOException ignored) {
          var unused = ignored;
        }
      }
      throw e;
    }
    var sock = channel;
    var sockIn = Channels.newInputStream(sock);
    var sockOut = Channels.newOutputStream(sock);
    Thread.ofVirtual()
        .name("sail-runner-pty-mux-to-host")
        .start(() -> pump(stream.inputStream(), sockOut, sock, stream));
    Thread.ofVirtual()
        .name("sail-runner-pty-host-to-mux")
        .start(() -> pump(sockIn, stream.outputStream(), sock, stream));
  }

  @Override
  public void close() {
    if (!closed.compareAndSet(false, true)) {
      return;
    }
    sweepThread.interrupt();
    host.stop("runner stopped");
  }

  private static void pump(
      InputStream in,
      OutputStream out,
      SocketChannel channel,
      RunnerStreamMux.MultiplexedStream stream) {
    try {
      var buf = new byte[BUFFER_BYTES];
      int n;
      while ((n = in.read(buf)) != -1) {
        out.write(buf, 0, n);
        out.flush();
      }
    } catch (IOException ignored) {
      var unused = ignored;
    } finally {
      stream.closeQuietly();
      try {
        channel.close();
      } catch (IOException ignored) {
        var unused = ignored;
      }
    }
  }

  private static List<String> shimCommand(Path exitFile) {
    if (System.getProperty("org.graalvm.nativeimage.imagecode") != null) {
      var exe =
          ProcessHandle.current()
              .info()
              .command()
              .orElse(ai.singlr.sail.engine.SailPaths.binaryPath().toString());
      return List.of(exe, "_pty-child", "--exit", exitFile.toString(), "--");
    }
    return PtyChildShim.onClassPath(exitFile);
  }

  private final class WorkerPtyAdapter implements PtyIdentity.Resolver, PtyAdmission {

    private final String selfUser;

    WorkerPtyAdapter(String selfUser) {
      this.selfUser = selfUser;
    }

    @Override
    public void admit(SocketChannel connection) throws IOException {
      var peer = connection.getOption(ExtendedSocketOptions.SO_PEERCRED).user().getName();
      if (!selfUser.equals(peer)) {
        throw new IOException("Refusing runner PTY connection from user '" + peer + "'.");
      }
    }

    @Override
    public PtyIdentity.Person resolve(String token) throws IOException {
      if (token == null || !token.startsWith(HANDLE_PREFIX)) {
        throw new IOException("Invalid runner PTY credential.");
      }
      var handle = token.substring(HANDLE_PREFIX.length()).strip();
      if (handle.isEmpty()) {
        throw new IOException("Missing runner PTY handle.");
      }
      return new PtyIdentity.Person(
          new RoleRule(() -> handle, null)
              .principal(RoleRule.Credential.token(handle, "member"))
              .orElseThrow());
    }

    @Override
    public void box(PtyIdentity.Person who) {}

    @Override
    public void project(String project, PtyIdentity.Person who) throws IOException {
      try {
        NameValidator.requireValidProjectName(project);
      } catch (IllegalArgumentException bad) {
        throw new IOException(bad.getMessage());
      }
    }

    @Override
    public void room(String room, String project, PtyIdentity.Person who) {}

    @Override
    public void workspace(String project, String workspace, PtyIdentity.Person who)
        throws IOException {
      try {
        NameValidator.requireValidProjectName(project);
        NameValidator.requireValidWorkspaceName(workspace);
        var inspected = computers.inspect(project, workspace);
        if (!Boolean.TRUE.equals(inspected.get("exists"))) {
          throw new PtyAdmission.Absent(
              "Workspace '" + workspace + "' of '" + project + "' does not exist on this runner.",
              Remedy.NONE);
        }
      } catch (IOException e) {
        throw e;
      } catch (Exception e) {
        throw new IOException(e.getMessage(), e);
      }
    }

    @Override
    public void enter(String project, String workspace, PtyIdentity.Person who) throws IOException {
      workspace(project, workspace, who);
    }

    @Override
    public void files(String project, String workspace, PtyIdentity.Person who) throws IOException {
      try {
        NameValidator.requireValidProjectName(project);
        NameValidator.requireValidWorkspaceName(workspace);
        var inspected = computers.inspect(project, workspace);
        if (!Boolean.TRUE.equals(inspected.get("exists"))) {
          throw new PtyAdmission.Absent(
              "Workspace '" + workspace + "' of '" + project + "' does not exist on this runner.",
              Remedy.NONE);
        }
        if (!Boolean.TRUE.equals(inspected.get("running"))) {
          throw new PtyAdmission.Stopped(
              "Workspace '" + workspace + "' of '" + project + "' is stopped.", Remedy.NONE);
        }
      } catch (IOException e) {
        throw e;
      } catch (Exception e) {
        throw new IOException(e.getMessage(), e);
      }
    }

    @Override
    public Optional<LoginStore.Login> agent(
        String project, String workspace, PtyMessage.Agent agent, PtyIdentity.Person who)
        throws IOException {
      workspace(project, workspace, who);
      return Optional.empty();
    }

    @Override
    public Folder folder(Path named, PtyIdentity.Person who) throws IOException {
      if (kind != RunnerStore.Kind.PERSONAL_MAC) {
        throw new IOException("Folder sessions are only supported on personal_mac runners.");
      }
      var account = Account.current();
      return new Folder(
          named,
          List.of(account.shell().toString(), "-l"),
          Map.of(
              "HOME",
              account.home().toString(),
              "USER",
              account.name(),
              "LOGNAME",
              account.name(),
              "SHELL",
              account.shell().toString()));
    }
  }

  private final class WorkerPtyEvents implements PtyEvents {

    @Override
    public void sessionStarted(PtySession.Origin origin) {
      notifyChange(origin);
    }

    @Override
    public void sessionAttached(PtySession.Origin origin, String fde) {}

    @Override
    public void beforeSessionEnded(PtySession.Origin origin, String reason) {
      if (kind != RunnerStore.Kind.CLOUD_INCUS
          || reverseCaller == null
          || !origin.agent().signIn()
          || !"exited(0)".equals(reason)) {
        return;
      }
      if (Strings.isBlank(origin.project()) || Strings.isBlank(origin.workspace())) {
        return;
      }
      try {
        var inspected = computers.inspect(origin.project(), origin.workspace());
        var threadId = inspected.get("thread_id") instanceof String t ? t : "";
        var captured = computers.captureAuth(origin.project(), origin.workspace(), threadId);
        if (captured.get("files") instanceof Map<?, ?> files && !files.isEmpty()) {
          reverseCaller
              .call(
                  "auth.capture",
                  Map.of(
                      "project",
                      origin.project(),
                      "workspace",
                      origin.workspace(),
                      "thread_id",
                      threadId,
                      "harness",
                      origin.agent().harness(),
                      "files",
                      files),
                  Duration.ofSeconds(15))
              .get();
        }
      } catch (Exception failed) {
        if (failed instanceof InterruptedException) {
          Thread.currentThread().interrupt();
        }
        LOG.log(
            System.Logger.Level.WARNING,
            "Failed to capture remote sign-in auth for "
                + origin.project()
                + "/"
                + origin.workspace()
                + ": "
                + failed.getMessage(),
            failed);
      }
    }

    @Override
    public void sessionEnded(PtySession.Origin origin, String reason) {
      notifyChange(origin);
    }

    @Override
    public void attachmentChanged(PtySession.Origin origin) {
      notifyChange(origin);
    }

    @Override
    public void programChanged(PtySession.Origin origin) {
      notifyChange(origin);
    }

    @Override
    public void attentionChanged(PtySession.Origin origin) {
      notifyChange(origin);
    }

    private void notifyChange(PtySession.Origin origin) {
      if (reverseCaller == null
          || origin.agent().signIn()
          || Strings.isBlank(origin.project())
          || PtyMessage.TEMPLATE_PLACE.equals(origin.workspace())) {
        return;
      }
      var workspace = Strings.isBlank(origin.workspace()) ? "main" : origin.workspace();
      Thread.ofVirtual()
          .name("sail-runner-pty-notify")
          .start(
              () -> {
                try {
                  reverseCaller.call(
                      "terminal.event",
                      Map.of("project", origin.project(), "workspace", workspace),
                      Duration.ofSeconds(5));
                } catch (RuntimeException ignored) {
                  var unused = ignored;
                }
              });
    }
  }
}
