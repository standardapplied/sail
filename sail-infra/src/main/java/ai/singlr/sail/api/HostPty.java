/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Action;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.LoginStore;
import java.io.IOException;
import java.util.List;
import java.util.Optional;

/**
 * What the pty host asks of the control plane: who a session is, who a ticket's credential is,
 * whether a terminal may open on this box at all, and where it may open and what it may join.
 */
public interface HostPty {
  PtyIdentity.Person identity(String token) throws IOException;

  PtyIdentity.Person holder(String credentialHash) throws IOException;

  void admitBox(PtyIdentity.Person who) throws IOException;

  void admitProject(String project, PtyIdentity.Person who) throws IOException;

  /**
   * As {@link #admitProject(String, PtyIdentity.Person)}, for a session in workspace {@code
   * workspace} of the project (blank for the project's own): a thread's own computer admits its
   * owner, a member of the thread's channel, whatever their scope (V5 rule 5).
   */
  void admitProject(String project, String workspace, PtyIdentity.Person who) throws IOException;

  void admitInstance(String project) throws IOException;

  /**
   * Refuses {@code who} taking {@code action} in workspace {@code workspace} of {@code project}, as
   * the table decides it on the workspace's owner: {@link Action#ENTER_WORKSPACE} for opening a
   * chat, theirs or an admin's; {@link Action#USE_WORKSPACE} for a terminal and for a chat already
   * open, theirs alone; {@link PtyAdmission.Absent} when the project has no such workspace here.
   */
  void admitWorkspace(String project, String workspace, Action action, PtyIdentity.Person who)
      throws IOException;

  /**
   * As {@link #admitWorkspace}, for reading its files: {@link PtyAdmission.Stopped} when it is not
   * running, which nothing starts.
   */
  void admitFiles(String project, String workspace, PtyIdentity.Person who) throws IOException;

  /**
   * As {@link #admitWorkspace}, then readies it for {@code act} (what is not done when it is
   * refused, a terminal's or an agent's): started when stopped, given its owner's; a thread's own
   * computer only when its thread began that start (V5 rule 13).
   */
  void enterWorkspace(String project, String workspace, PtyIdentity.Person who, String act)
      throws IOException;

  /**
   * {@link PtyAdmission#entered}: asked once {@code who}'s session runs in the workspace, and
   * refused when it is theirs to have there no more.
   */
  void enteredWorkspace(String project, String workspace, PtyIdentity.Person who)
      throws IOException;

  /**
   * {@link PtyAdmission#typing}: asked on each sweep of {@code who}'s session that runs in the
   * workspace, and refused once it is theirs to have there no more.
   */
  void typingWorkspace(String project, String workspace, PtyIdentity.Person who) throws IOException;

  /**
   * {@link PtyAdmission#agent}: the stored login an agent starts with in {@code who}'s workspace.
   */
  Optional<LoginStore.Login> admitAgent(
      String project, String workspace, PtyMessage.Agent agent, PtyIdentity.Person who)
      throws IOException;

  /** {@link PtyAdmission#handOver}. */
  void handOver(String project, String workspace, String file, String lines, PtyIdentity.Person who)
      throws IOException;

  /** {@link PtyAdmission#withdraw}. */
  void withdraw(String instance, String file);

  /** {@link PtyAdmission#chat}. */
  boolean chat(String project, String workspace, String session, PtyIdentity.Person who);

  /** {@link PtyAdmission#chats}. */
  List<String> chats(String instance);

  /**
   * Appends a person-only {@code terminal.sessions.changed} stream event for every live thread
   * computer backed by {@code workspace} of {@code project} owned by {@code ownerFde}.
   */
  void notifyTerminalSessionsChanged(String project, String workspace, String ownerFde);

  /**
   * Best-effort coalesced async capture of updated harness subscription logins from {@code
   * instance} back into its owner's mounted per-person auth directory. No-op for templates or
   * stopped containers.
   */
  void capturePersonAuth(String instance);

  /**
   * Synchronous durable capture of subscription credentials from {@code instance} after an
   * interactive {@code sign_in} session exits cleanly ({@code "exited(0)"}), clearing any prior
   * signed-out marker and emitting personal {@code agent_auth.changed} strictly before {@code
   * SessionEnded} is delivered.
   */
  void captureSignInAuth(String instance, String ownerHandle, String harness, String reason);

  /** Waits briefly for any in-flight background person auth captures to finish. */
  void drainPersonAuthCaptures();
}
