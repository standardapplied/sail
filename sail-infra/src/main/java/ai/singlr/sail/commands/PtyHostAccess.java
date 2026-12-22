/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.api.HostOperations;
import ai.singlr.sail.api.OperationsFactory;
import ai.singlr.sail.api.WorkspaceDoors;
import ai.singlr.sail.engine.PersonAuthCapturer;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.pty.PtyAdmission;
import ai.singlr.sail.pty.PtyEvents;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.pty.PtySession;
import ai.singlr.sail.store.LoginStore;
import java.io.IOException;
import java.util.List;
import java.util.Optional;
import java.util.function.Supplier;

/**
 * The pty host's door to the control plane: whom a connection stands for, and where it may open a
 * session, each read afresh through this box's operations.
 *
 * <p>A gateway-minted session token resolves through the sessions table to its FDE; a blank token
 * is the box's own person (its sync handle). A ticket's credential, named by its hash, resolves to
 * the FDE of a login session or an API token. A terminal opens only on a box its caller operates.
 * Never a client claim: the token is validated, the box's person read from this box's own
 * configuration, and the role and scope from the FDE roster.
 *
 * <p>A project must be one the caller holds on this box: its catalog holds it and the caller's
 * scope admits it, whatever the caller's role. A room must sit in the session's project, and the
 * caller must be allowed to post in the room's conversation ({@link Access}, {@link Action#POST}),
 * exactly as a room message is. Only then may the session run in the project's container, or the
 * room id enter the child's environment or the room's event history.
 */
final class PtyHostAccess
    implements PtyIdentity.Resolver, PtyIdentity.Holders, PtyAdmission, PtyEvents, AutoCloseable {

  private final Supplier<HostOperations> operations;
  private final PersonAuthCapturer authCapturer = new PersonAuthCapturer();
  private final TerminalSessionsDebouncer programChanges;

  /** The door over the operations {@code operations} opens for each question. */
  PtyHostAccess(Supplier<HostOperations> operations) {
    this(operations, new TerminalSessionsDebouncer());
  }

  PtyHostAccess(Supplier<HostOperations> operations, TerminalSessionsDebouncer programChanges) {
    this.operations = operations;
    this.programChanges = programChanges;
  }

  /** The door over this box's control plane. */
  static PtyHostAccess here() {
    return new PtyHostAccess(() -> OperationsFactory.open(SailPaths.controlPlaneDb()));
  }

  @Override
  public PtyIdentity.Person resolve(String token) throws IOException {
    try (var opened = operations.get()) {
      return opened.pty().identity(token);
    }
  }

  @Override
  public PtyIdentity.Person holder(String credentialHash) throws IOException {
    try (var opened = operations.get()) {
      return opened.pty().holder(credentialHash);
    }
  }

  @Override
  public void box(PtyIdentity.Person who) throws IOException {
    try (var opened = operations.get()) {
      opened.pty().admitBox(who);
    }
  }

  @Override
  public void project(String project, PtyIdentity.Person who) throws IOException {
    try (var opened = operations.get()) {
      opened.pty().admitProject(project, who);
    }
  }

  @Override
  public void project(String project, String workspace, PtyIdentity.Person who) throws IOException {
    try (var opened = operations.get()) {
      opened.pty().admitProject(project, workspace, who);
    }
  }

  @Override
  public void instance(String project) throws IOException {
    try (var opened = operations.get()) {
      opened.pty().admitInstance(project);
    }
  }

  @Override
  public void workspace(String project, String workspace, PtyIdentity.Person who)
      throws IOException {
    try (var opened = operations.get()) {
      opened.pty().admitWorkspace(project, workspace, Action.USE_WORKSPACE, who);
    }
  }

  @Override
  public void files(String project, String workspace, PtyIdentity.Person who) throws IOException {
    try (var opened = operations.get()) {
      opened.pty().admitFiles(project, workspace, who);
    }
  }

  @Override
  public void enter(String project, String workspace, PtyIdentity.Person who) throws IOException {
    try (var opened = operations.get()) {
      opened.pty().enterWorkspace(project, workspace, who, WorkspaceDoors.TERMINAL);
    }
  }

  @Override
  public void entered(String project, String workspace, PtyIdentity.Person who) throws IOException {
    try (var opened = operations.get()) {
      opened.pty().enteredWorkspace(project, workspace, who);
    }
  }

  @Override
  public void typing(String project, String workspace, PtyIdentity.Person who) throws IOException {
    try (var opened = operations.get()) {
      opened.pty().typingWorkspace(project, workspace, who);
    }
  }

  @Override
  public Optional<LoginStore.Login> agent(
      String project, String workspace, PtyMessage.Agent agent, PtyIdentity.Person who)
      throws IOException {
    try (var opened = operations.get()) {
      return opened.pty().admitAgent(project, workspace, agent, who);
    }
  }

  @Override
  public void handOver(
      String project, String workspace, String file, String lines, PtyIdentity.Person who)
      throws IOException {
    try (var opened = operations.get()) {
      opened.pty().handOver(project, workspace, file, lines, who);
    }
  }

  @Override
  public void withdraw(String instance, String file) {
    try (var opened = operations.get()) {
      opened.pty().withdraw(instance, file);
    }
  }

  @Override
  public boolean chat(String project, String workspace, String session, PtyIdentity.Person who) {
    try (var opened = operations.get()) {
      return opened.pty().chat(project, workspace, session, who);
    }
  }

  @Override
  public List<String> chats(String instance) {
    try (var opened = operations.get()) {
      return opened.pty().chats(instance);
    }
  }

  @Override
  public void room(String roomId, String project, PtyIdentity.Person who) throws IOException {
    throw new IOException("Rooms have been removed.");
  }

  @Override
  public void sessionStarted(PtySession.Origin origin) {}

  @Override
  public void sessionAttached(PtySession.Origin origin, String fde) {}

  @Override
  public void beforeSessionEnded(PtySession.Origin origin, String reason) {
    if ("exited(0)".equals(reason)
        && origin.agent().signIn()
        && !origin.project().isBlank()
        && !origin.workspace().isBlank()
        && !PtyMessage.TEMPLATE_PLACE.equals(origin.workspace())) {
      try (var opened = operations.get()) {
        opened
            .pty()
            .captureSignInAuth(
                origin.instance(), origin.ownerFde(), origin.agent().harness(), reason);
      }
    }
  }

  @Override
  public void sessionEnded(PtySession.Origin origin, String reason) {
    var workspaceSession =
        !origin.agent().signIn()
            && !origin.project().isBlank()
            && !PtyMessage.TEMPLATE_PLACE.equals(origin.workspace());
    if (workspaceSession && origin.agent().inside()) {
      authCapturer.submit(
          origin.instance(),
          () -> {
            try (var opened = operations.get()) {
              opened.pty().capturePersonAuth(origin.instance());
            }
          });
    }
    if (workspaceSession) {
      TerminalSessionsDebouncer.notifyChanged(origin, operations);
    }
  }

  @Override
  public void attachmentChanged(PtySession.Origin origin) {
    if (!origin.agent().signIn()) {
      TerminalSessionsDebouncer.notifyChanged(origin, operations);
    }
  }

  @Override
  public void programChanged(PtySession.Origin origin) {
    programChanges.scheduleChanged(origin, operations);
  }

  @Override
  public void attentionChanged(PtySession.Origin origin) {
    programChanges.scheduleChanged(origin, operations);
  }

  @Override
  public void close() {
    programChanges.close();
    authCapturer.close();
  }
}
