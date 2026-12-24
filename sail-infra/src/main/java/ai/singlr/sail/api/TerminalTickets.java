/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.ListenConfig;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.pty.PtyMessage;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * The ticket door: a caller asks for a ticket to open a terminal session in a project or to attach
 * to a session, and the terminal host answers. The host resolves the credential the caller
 * presented here itself, decides the request as it decides that open or attach, and issues the
 * ticket; this door answers it with the address to present it at. A refusal keeps the host's words
 * and its kind: not found is {@code 404}, refused {@code 403}, a cap reached {@code 429}, a stopped
 * workspace whose files were asked {@code 409}, and a host that cannot serve the request, or cannot
 * be reached, {@code 503}.
 */
public final class TerminalTickets {

  /** How the door asks the terminal host for a ticket, for the holder of a credential. */
  @FunctionalInterface
  public interface Host {

    /**
     * The host's answer to a ticket for the holder of {@code credential} to take {@code action} on
     * {@code target}, in {@code workspace} of it for an open (blank for the project's own
     * container): a {@link PtyMessage.Ticket} or a {@link PtyMessage.TicketRefused}; throws when
     * the host cannot be asked.
     */
    PtyMessage ticket(
        String credential, PtyMessage.TicketAction action, String target, String workspace)
        throws IOException;

    /**
     * The host's listing for the holder of {@code credential}, every page of it: the {@link
     * PtyMessage.Sessions} it may attach to, live or ended within the host's keeping, or a {@link
     * PtyMessage.TicketRefused} or {@link PtyMessage.Err} saying why not. A host that lists none
     * here says so by throwing, which is the terminal's outage.
     */
    default PtyMessage sessions(String credential) throws IOException {
      throw new IOException("This terminal host lists no sessions here.");
    }

    /**
     * Opens an authenticated {@code SAILPT10} stream to the local terminal host for {@code
     * credential}, positioned right before reading {@link PtyMessage.Welcome}. Used by
     * server-driven guided sign-in ({@link GuidedSignInPty}).
     */
    default GuidedSignInPty.WireStream openSignInStream(String credential) throws IOException {
      throw new IOException("This terminal host does not support server-driven sign-in.");
    }
  }

  private final Host host;
  private final InetSocketAddress address;
  private final String wsUrl;

  /** The door asking {@code host}, whose tickets are presented at {@code address}. */
  public TerminalTickets(Host host, InetSocketAddress address) {
    this(host, address, null);
  }

  /**
   * The door asking {@code host}, whose tickets are presented at {@code address} or via {@code
   * wsUrl} when a public WebSocket terminal tunnel is configured.
   */
  public TerminalTickets(Host host, InetSocketAddress address, String wsUrl) {
    this.host = host;
    this.address = address;
    this.wsUrl = wsUrl;
  }

  /**
   * Why no terminal opens on a runner that has no door: the ticket route's refusal, and the agents
   * route's when that leaves nothing to start.
   */
  static ApiException notOffered() {
    return new ApiException(
        ErrorCode.TERMINAL_NOT_OFFERED,
        "This runner offers no terminal over the network; ask an admin.");
  }

  /**
   * The ticket {@code request} asks for, {@code {"action": "open", "project": ..., "workspace":
   * ...}} ({@code workspace} absent, blank or {@code main} for the project's own container), {@code
   * {"action": "attach", "session": ...}}, or {@code {"action": "files", "project": ...,
   * "workspace": ...}}, which names a workspace, issued to the holder of {@code credential}, the
   * credential this request was authenticated by.
   */
  TicketResponse issue(String credential, Map<String, Object> request) {
    var action = action(request);
    var target =
        switch (action) {
          case OPEN, FILES -> {
            var project = text(request, "project");
            NameValidator.requireValidProjectName(project);
            yield project;
          }
          case ATTACH -> {
            var session = text(request, "session");
            NameValidator.requireValidSessionName(session);
            yield session;
          }
        };
    var workspace = action == PtyMessage.TicketAction.ATTACH ? null : text(request, "workspace");
    if (action == PtyMessage.TicketAction.FILES && PtyMessage.workspaceOf(workspace).isEmpty()) {
      throw new IllegalArgumentException(
          "A files ticket names a workspace of the project: the project's own container has none"
              + " of a person's files to read.");
    }
    if (workspace != null && !workspace.isBlank() && !workspace.equals("main")) {
      PtyMessage.requireValidPlace(workspace);
    }
    PtyMessage answer;
    try {
      answer = host.ticket(credential, action, target, Objects.toString(workspace, ""));
    } catch (IOException unreachable) {
      throw ApiException.of(ErrorCode.TERMINAL_UNAVAILABLE, unreachable);
    }
    return switch (answer) {
      case PtyMessage.Ticket(var ticket) ->
          new TicketResponse(
              ticket,
              ListenConfig.hostPort(address),
              DateTimeUtils.format(DateTimeUtils.now().plus(PtyMessage.TICKET_LIFE)),
              wsUrl);
      case PtyMessage.TicketRefused(var kind, var reason, var remedy) ->
          throw new ApiException(code(kind), reason, remedy);
      default ->
          throw new ApiException(
              ErrorCode.TERMINAL_UNAVAILABLE, "The terminal host answered no ticket.");
    };
  }

  /**
   * Opens an authenticated {@code SAILPT10} stream for {@code credential} on the local terminal
   * host for server-driven guided sign-in.
   */
  GuidedSignInPty.WireStream openSignInStream(String credential) throws IOException {
    return host.openSignInStream(credential);
  }

  /**
   * Every session the terminal host lists for the holder of {@code credential}, translating host
   * errors and refusals identically to {@link #sessions}.
   */
  List<PtyMessage.SessionInfo> allSessions(String credential) {
    PtyMessage answer;
    try {
      answer = host.sessions(credential);
    } catch (IOException unreachable) {
      throw ApiException.of(ErrorCode.TERMINAL_UNAVAILABLE, unreachable);
    }
    return switch (answer) {
      case PtyMessage.Sessions(var sessions, var next) -> sessions;
      case PtyMessage.TicketRefused(var kind, var reason, var remedy) ->
          throw new ApiException(code(kind), reason, remedy);
      case PtyMessage.Err(var reason, var remedy, _) ->
          throw new ApiException(ErrorCode.TERMINAL_UNAVAILABLE, reason, remedy);
      default ->
          throw new ApiException(
              ErrorCode.TERMINAL_UNAVAILABLE, "The terminal host listed no sessions.");
    };
  }

  /**
   * The sessions in {@code workspace} of {@code project} ({@code main} for the project's own
   * container) the holder of {@code credential} may attach to, live or ended within the host's
   * keeping, newest first, no ended one made before {@code since}, the workspace's own start (a
   * live one can only be the present workspace's, whatever the wall clock said): the host lists
   * them for that credential as it decides its attach, and refuses one that stands for no one in a
   * ticket's words.
   */
  WorkspaceSessionsResponse sessions(
      String credential, String project, String workspace, Instant since) {
    NameValidator.requireValidProjectName(project);
    PtyMessage.requireValidPlace(workspace);
    var place = workspace.equals("main") ? "" : workspace;
    var listed = allSessions(credential);
    return new WorkspaceSessionsResponse(
        listed.stream()
            .filter(info -> info.project().equals(project) && info.workspace().equals(place))
            .filter(
                info ->
                    info.live() || since == null || info.createdAtMillis() >= since.toEpochMilli())
            .map(WorkspaceSessionsResponse.Session::of)
            .sorted(WorkspaceSessionsResponse.NEWEST)
            .toList(),
        List.of());
  }

  private static ErrorCode code(PtyMessage.TicketRefusal kind) {
    return switch (kind) {
      case INVALID -> ErrorCode.INVALID_REQUEST;
      case NOT_FOUND -> ErrorCode.NOT_FOUND;
      case FORBIDDEN -> ErrorCode.FORBIDDEN;
      case LIMITED -> ErrorCode.RATE_LIMITED;
      case UNAVAILABLE -> ErrorCode.TERMINAL_UNAVAILABLE;
      case STOPPED -> ErrorCode.WORKSPACE_STOPPED;
    };
  }

  private static PtyMessage.TicketAction action(Map<String, Object> request) {
    try {
      return PtyMessage.TicketAction.of(text(request, "action"));
    } catch (IOException neither) {
      throw new IllegalArgumentException(neither.getMessage());
    }
  }

  private static String text(Map<String, Object> request, String field) {
    return request.get(field) instanceof String value ? value : null;
  }
}
