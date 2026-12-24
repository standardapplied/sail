/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.auth.Passkeys;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.TemplateBuildService;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.harness.SessionForm;
import ai.singlr.sail.harness.SignIn;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.LoginStore;
import ai.singlr.sail.store.WebauthnCredentialStore;
import java.time.Instant;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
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
 * terminal host at {@code address} (or over WebSocket binary frames at {@code wsUrl} when a public
 * HTTPS tunnel is configured), it admits that connection for what it was issued for.
 */
record TicketResponse(String ticket, String address, String expiresAt, String wsUrl)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("ticket", ticket);
    m.put("address", address);
    if (wsUrl != null && !wsUrl.isBlank()) {
      m.put("ws_url", wsUrl);
    }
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
      String endedReason,
      PtyMessage.Program program,
      PtyMessage.Attention attention)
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
          Strings.isBlank(info.endedReason()) ? null : info.endedReason(),
          info.program(),
          info.attention());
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

    /**
     * Thread-terminal wire shape: {@code name}, optional {@code title}, {@code opener}, {@code
     * attached}, {@code created_at}, {@code command}, {@code agent}, optional {@code program}, and
     * optional {@code attention}.
     */
    Map<String, Object> toThreadSessionMap(String title) {
      var m = new LinkedHashMap<String, Object>();
      m.put("name", name);
      if (title != null) {
        m.put("title", title);
      }
      m.put("opener", opener);
      m.put("attached", attached);
      m.put("created_at", DateTimeUtils.format(createdAt));
      m.put("command", command);
      m.put(
          "agent",
          agent.none()
              ? null
              : WorkspaceSessionsResponse.agent(
                  agent.harness(), agent.mode(), agent.inside(), agent.signIn()));
      if (!program.isEmpty()) {
        m.put("program", Map.of("argv0", program.argv0(), "argv1", program.argv1()));
      }
      if (!attention.isEmpty()) {
        m.put("attention", attentionMap(attention));
      }
      return m;
    }

    private static Map<String, Object> attentionMap(PtyMessage.Attention attention) {
      var a = new LinkedHashMap<String, Object>();
      a.put("kind", attention.kind());
      if (!attention.why().isEmpty()) {
        a.put("why", attention.why());
      }
      if (!attention.title().isEmpty()) {
        a.put("title", attention.title());
      }
      if (!attention.body().isEmpty()) {
        a.put("body", attention.body());
      }
      a.put("at", DateTimeUtils.format(DateTimeUtils.ofMillis(attention.atMillis())));
      return a;
    }

    /**
     * True when {@code handle} may attach to this terminal session (live, opened by them, not a
     * sign-in prompt).
     */
    boolean attachableBy(String handle) {
      return live && !agent.signIn() && opener.equals(handle);
    }

    /**
     * Picks {@code handle}'s matching sign-in session for {@code harness} from {@code all} (newest
     * live when {@code requestedSession == null}, or exact name including freshly ended when
     * non-null so reconnects replay {@code SessionEnded}).
     */
    static PtyMessage.SessionInfo matchSignIn(
        List<PtyMessage.SessionInfo> all, String handle, String harness, String requestedSession) {
      var allowEnded = requestedSession != null;
      return all.stream()
          .filter(
              info ->
                  !info.project().isBlank()
                      && !info.workspace().isBlank()
                      && (info.live() || allowEnded)
                      && info.agent().signIn()
                      && harness.equals(info.agent().harness())
                      && info.opener().equals(handle))
          .sorted(
              Comparator.comparingLong(PtyMessage.SessionInfo::createdAtMillis)
                  .reversed()
                  .thenComparing(PtyMessage.SessionInfo::name))
          .filter(info -> requestedSession == null || info.name().equals(requestedSession))
          .findFirst()
          .orElse(null);
    }

    /** Owner's live attachable sessions from a workspace listing, newest first, as wire maps. */
    static List<Map<String, Object>> threadSessions(
        List<Session> listed, String handle, Map<String, String> titles) {
      return listed.stream()
          .filter(row -> row.attachableBy(handle))
          .sorted(Comparator.comparing(Session::createdAt).reversed().thenComparing(Session::name))
          .map(row -> row.toThreadSessionMap(titles.get(row.name())))
          .toList();
    }

    /**
     * Owner's live attachable sessions in one workspace from an all-sessions host listing, newest
     * first.
     */
    static List<Map<String, Object>> threadSessionsFor(
        List<PtyMessage.SessionInfo> all,
        String project,
        String workspace,
        String handle,
        Map<String, String> titles) {
      return all.stream()
          .filter(
              info ->
                  info.live()
                      && !info.agent().signIn()
                      && info.opener().equals(handle)
                      && info.project().equals(project)
                      && info.workspace().equals(workspace))
          .sorted(
              Comparator.comparingLong(PtyMessage.SessionInfo::createdAtMillis)
                  .reversed()
                  .thenComparing(PtyMessage.SessionInfo::name))
          .map(info -> of(info).toThreadSessionMap(titles.get(info.name())))
          .toList();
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

/** Body of {@code GET /v1/projects/{p}}. */
record ProjectResponse(String name, String containerStatus, AgentConfigView agent)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("name", name);
    m.put("container_status", containerStatus);
    m.put("agent", agent);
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

record ErrorResponse(ApiError error) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("error", error);
    return m;
  }
}

/** One installable agent CLI, for {@code GET /v1/agents}. */
record AgentView(Harness harness) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("name", harness.yamlName());
    m.put("display_name", harness.displayName());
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
 * one's name ({@code step_names}, step n the n-th, as {@code build.step} counts), its last build
 * (running or ended, with {@code joined}), {@code outcome: current} when a build built nothing, and
 * when present the hand-saved facts ({@code saved_by}, {@code saved_at}, {@code note}) and any open
 * edit session ({@code editing}).
 */
record TemplateResponse(TemplateBuildService.Status status) implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    return status.toMap();
  }
}

/**
 * The answer to {@code POST /v1/projects/{project}/template:edit}: the template as {@link
 * TemplateResponse} says it, and {@code already_open}, whether the edit the caller is now in was
 * open before they asked.
 */
record TemplateEditResponse(TemplateBuildService.Status status, boolean alreadyOpen)
    implements Mappable {
  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<>(status.toMap());
    m.put("already_open", alreadyOpen);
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
  static final Remedy CHAT_SIGN_IN = Remedy.of("You sign in when the chat opens.");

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
