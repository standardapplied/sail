/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import static ai.singlr.sail.harness.AntigravityItems.object;
import static ai.singlr.sail.harness.AntigravityItems.outcome;
import static ai.singlr.sail.harness.AntigravityItems.request;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.harness.HarnessChat.Heard;
import ai.singlr.sail.harness.HarnessChat.Image;
import ai.singlr.sail.harness.HarnessChat.Said;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;

/**
 * agy's side of a chat process's pipes in the Agent Client Protocol, as 1.5.24 was recorded:
 * JSON-RPC 2.0 a message a line. It opens with {@code initialize}, offering no file system and no
 * terminal; once that is answered it is told to take a stored key ({@code authenticate}, {@code
 * gemini-api-key}, which reads the key from its environment) when its launch is handed one, and
 * starts the chat's session ({@code session/new}) or resumes the one a launch names ({@code
 * session/resume}). A session refused for want of a sign-in ("Authentication required") is the
 * workspace's sign-in not made. A message said before the session is named is held until it is, and
 * a session refused is asked for again with the next message. A turn is one {@code session/prompt},
 * ended by its answer, which says why it stopped and what it took; its words, its tools and its
 * mode arrive as {@code session/update}s. What agy asks before a call ({@code
 * session/request_permission}) is a person's to answer, allowed once or denied: it offers nothing
 * else. Anything else it asks of its client is refused at once. It lists models, but a choice of
 * one is not offered: none was recorded. A process launched with agy's flag that asks nothing
 * ({@link Antigravity#SKIPS_PERMISSIONS}) is kept in agy's own mode and said to be in the flag's,
 * whatever agy says, since the flag holds for the process's life; a change across the flag is a new
 * process's ({@link #relaunches}).
 *
 * <p>What it says that is none of these is no row: its thoughts, its usage, its commands, its
 * session's title and its options.
 */
final class AntigravityWire implements HarnessChat.Wire {

  private static final int MAX_LINE_CHARS = 1 << 20;
  private static final String OPENING = "initialize";
  private static final String SIGN_IN = "authenticate";
  private static final String SESSION = "session";
  private static final String PROMPT = "prompt";
  private static final String LAUNCH_MODE = "mode";

  /** agy's own mode, the one {@code session/new} says it starts in (1.5.25, measured). */
  private static final String OWN_MODE = "default";

  /** JSON-RPC's code for a method its receiver does not serve. */
  private static final int NOT_SERVED = -32601;

  /** agy's code for a session asked for with no sign-in (1.5.24, recorded). */
  private static final int SIGNED_OUT = -32000;

  private final AntigravityItems items;
  private final HarnessChat.Launch launch;

  /** Whether the process was launched with agy's flag that asks nothing. */
  private final boolean skipping;

  /** The prompt of each message held until the session is named. */
  private final List<List<Object>> held = new ArrayList<>();

  /** The tools begun in the open turn and not yet ended. */
  private final Set<String> running = new LinkedHashSet<>();

  /** The id of each request of agy's not yet answered, by the id its card names. */
  private final Map<String, Object> pending = new LinkedHashMap<>();

  /** The ids the host asked a change of mode as, not yet answered. */
  private final Set<String> modesAsked = new HashSet<>();

  private boolean opened;
  private boolean signedIn;
  private boolean asking;
  private String session;
  private String wanted;
  private boolean prompting;
  private boolean stopping;

  /** Whether the open turn's words are under way, so the next fragment continues them. */
  private boolean speaking;

  /** The wire of a process of {@code chat} started with {@code launch}. */
  AntigravityWire(AntigravityChat chat, HarnessChat.Launch launch) {
    this.items = new AntigravityItems(chat);
    this.launch = launch;
    this.skipping = AntigravityChat.skipsPermissions(launch.mode());
    this.wanted = skipping ? OWN_MODE : launch.mode();
  }

  @Override
  public List<String> opening() {
    return List.of(
        request(
            OPENING,
            "initialize",
            object(
                "protocolVersion",
                1,
                "clientCapabilities",
                object(
                    "fs", object("readTextFile", false, "writeTextFile", false), "terminal", false),
                "clientInfo",
                object("name", "sail", "title", "Sail", "version", "1"))));
  }

  /** A line that cannot be read, or is past the frame's ceiling, says nothing. */
  @Override
  public Heard read(String line) {
    Map<String, Object> message;
    try {
      message = YamlUtil.parseJsonLine(line, MAX_LINE_CHARS);
    } catch (IllegalArgumentException | StackOverflowError unread) {
      return Heard.of(List.of());
    }
    var id = message.get("id");
    var method = message.get("method");
    var params = AntigravityChat.map(message.get("params"));
    if (method == null) {
      return answered(String.valueOf(id), message);
    }
    if (id != null) {
      return "session/request_permission".equals(method)
          ? permission(id, params)
          : new Heard(
              List.of(new ChatItem.Unreadable(false, false)),
              null,
              null,
              false,
              false,
              List.of(
                  YamlUtil.dumpJson(
                      object(
                          "jsonrpc",
                          "2.0",
                          "id",
                          id,
                          "error",
                          object("code", NOT_SERVED, "message", "Sail serves no " + method)))));
    }
    return "session/update".equals(method)
        ? updated(AntigravityChat.map(params.get("update")))
        : Heard.of(List.of());
  }

  private Heard answered(String id, Map<String, Object> message) {
    var result = AntigravityChat.map(message.get("result"));
    var error = AntigravityChat.map(message.get("error"));
    var refused = message.containsKey("error");
    var words = AntigravityChat.text(error, "message");
    if (modesAsked.remove(id)) {
      return Heard.of(refused ? List.of(new ChatItem.Refused(id, words, false)) : List.of());
    }
    return switch (id) {
      case OPENING -> {
        opened = true;
        yield refused ? sessionRefused(new ChatItem.Failed(words, null, false)) : asked();
      }
      case SIGN_IN -> {
        signedIn = !refused;
        yield refused ? sessionRefused(new ChatItem.Failed(words, null, false)) : asked();
      }
      case SESSION ->
          refused
              ? sessionRefused(
                  AntigravityChat.count(error.get("code")) == SIGNED_OUT
                      ? new ChatItem.SignedOut()
                      : new ChatItem.Failed(words, null, false))
              : sessionNamed(result);
      case PROMPT ->
          Heard.of(
              refused ? closed(new ChatItem.Failed(words, null, false), Map.of()) : ended(result));
      case LAUNCH_MODE ->
          Heard.of(refused ? List.of(new ChatItem.Refused(null, words, false)) : List.of());
      default -> Heard.of(List.of());
    };
  }

  /** The next of the opening's requests: the key taken where one is handed, then the session. */
  private Heard asked() {
    asking = true;
    return new Heard(List.of(), null, null, false, false, List.of(next()));
  }

  private String next() {
    if (launch.stored() && !signedIn) {
      return request(SIGN_IN, "authenticate", object("methodId", "gemini-api-key"));
    }
    var params = object("cwd", ContainerExec.DEV_WORKSPACE, "mcpServers", List.of());
    if (launch.resume().isEmpty()) {
      return request(SESSION, "session/new", params);
    }
    params.put("sessionId", launch.resumeSessionId());
    return request(SESSION, "session/resume", params);
  }

  /**
   * The session named: its mode set to the one wanted where it is in another, then each message
   * held handed on, or, a stop asked before it was named, each one's turn ended stopped.
   */
  private Heard sessionNamed(Map<String, Object> named) {
    asking = false;
    session = AntigravityChat.text(named, "sessionId");
    var mode = AntigravityChat.text(AntigravityChat.map(named.get("modes")), "currentModeId");
    var model =
        AntigravityChat.maps(named.get("configOptions")).stream()
            .filter(option -> "model".equals(option.get("id")))
            .map(option -> AntigravityChat.text(option, "currentValue"))
            .findFirst()
            .orElse(null);
    var items = new ArrayList<ChatItem>();
    items.add(new ChatItem.Session(model, said(mode), List.of(), List.of(), false));
    var replies = new ArrayList<String>();
    if (!wanted.equals(mode)) {
      replies.add(setMode(LAUNCH_MODE, wanted));
    }
    if (stopping && !held.isEmpty()) {
      items.add(new ChatItem.Interrupted());
      items.add(new ChatItem.TurnEnded(null, 0, 0, 0));
    } else {
      held.forEach(prompt -> replies.add(prompt(prompt)));
    }
    held.clear();
    stopping = false;
    return new Heard(items, null, new Said(session, said(mode)), false, false, replies);
  }

  /**
   * A session not named, {@code why}: the turn of each message held for it ends so, and the next
   * message asks for it again.
   */
  private Heard sessionRefused(ChatItem why) {
    asking = false;
    var waiting = !held.isEmpty();
    held.clear();
    stopping = false;
    return Heard.of(waiting ? closed(why, Map.of()) : List.of(why));
  }

  private Heard updated(Map<String, Object> update) {
    return switch (String.valueOf(update.get("sessionUpdate"))) {
      case "agent_message_chunk" -> Heard.of(fragment(AntigravityChat.map(update.get("content"))));
      case "tool_call" -> Heard.of(begun(update));
      case "tool_call_update" -> Heard.of(done(update));
      case "current_mode_update" -> {
        var mode = said(AntigravityChat.text(update, "currentModeId"));
        yield new Heard(
            List.of(new ChatItem.ModeChanged(mode, false)),
            null,
            new Said(null, mode),
            false,
            false,
            List.of());
      }
      default -> Heard.of(List.of());
    };
  }

  /** The mode the chat is in where agy says {@code mode}: the flag's, while it is launched so. */
  private String said(String mode) {
    return skipping ? Antigravity.SKIPS_PERMISSIONS.name() : mode;
  }

  /** A fragment of its words, the first since the turn began or a tool ran a new paragraph. */
  private List<ChatItem> fragment(Map<String, Object> content) {
    var words = AntigravityChat.text(content, "text");
    if (!"text".equals(content.get("type")) || words == null || words.isEmpty()) {
      return List.of();
    }
    var first = !speaking;
    speaking = true;
    return List.of(new ChatItem.Text(null, words, first, false));
  }

  private List<ChatItem> begun(Map<String, Object> call) {
    speaking = false;
    var id = AntigravityChat.text(call, "toolCallId");
    return id != null && running.add(id) ? List.of(items.tool(call)) : List.of();
  }

  /** A call's end, by its status: completed or failed. */
  private List<ChatItem> done(Map<String, Object> call) {
    var status = String.valueOf(call.get("status"));
    var ended = "completed".equals(status) || "failed".equals(status);
    return ended && running.remove(AntigravityChat.text(call, "toolCallId"))
        ? List.of(AntigravityItems.done(call))
        : List.of();
  }

  /**
   * What agy asks before a call: a person's card, answered once or not at all, as it offers; the
   * request open until answered or its turn ends.
   */
  private Heard permission(Object rawId, Map<String, Object> params) {
    var id = String.valueOf(rawId);
    pending.put(id, rawId);
    return new Heard(
        List.of(items.permission(id, AntigravityChat.map(params.get("toolCall")))),
        reply -> {
          var line = items.answer(rawId, params, reply);
          pending.remove(id);
          return line;
        },
        null,
        false,
        false,
        List.of());
  }

  private List<ChatItem> ended(Map<String, Object> result) {
    var usage = AntigravityChat.map(result.get("usage"));
    return closed(
        "cancelled".equals(result.get("stopReason")) ? new ChatItem.Interrupted() : null, usage);
  }

  /**
   * The open turn's end: each tool still running ended failed (a question agy asked with no way to
   * answer it stays pending past its turn, recorded), how it ended, then what it took.
   */
  private List<ChatItem> closed(ChatItem how, Map<String, Object> usage) {
    var items = new ArrayList<ChatItem>();
    running.forEach(id -> items.add(new ChatItem.ToolDone(null, id, null, true, false)));
    running.clear();
    pending.clear();
    speaking = false;
    prompting = false;
    if (how != null) {
      items.add(how);
    }
    items.add(
        new ChatItem.TurnEnded(
            null,
            AntigravityChat.count(usage.get("inputTokens"))
                + AntigravityChat.count(usage.get("cachedReadTokens"))
                + AntigravityChat.count(usage.get("cachedWriteTokens")),
            AntigravityChat.count(usage.get("outputTokens")),
            0));
    return items;
  }

  /** Images ride as the protocol's image content, which agy says it takes. */
  @Override
  public List<String> message(String text, List<Image> images) {
    var prompt = new ArrayList<Object>();
    prompt.add(object("type", "text", "text", text));
    images.forEach(
        image ->
            prompt.add(
                object("type", "image", "mimeType", image.mediaType(), "data", image.data())));
    if (session != null) {
      return List.of(prompt(prompt));
    }
    held.add(prompt);
    return opened && !asking ? List.of(askAgain()) : List.of();
  }

  private String askAgain() {
    asking = true;
    return next();
  }

  private String prompt(List<Object> prompt) {
    prompting = true;
    speaking = false;
    return request(PROMPT, "session/prompt", object("sessionId", session, "prompt", prompt));
  }

  /**
   * The cancel of the open turn, and, since the protocol has a client answer every request of the
   * turn it cancels, each one held answered cancelled: lines the host writes as one, each on its
   * own line. Before the session is named nothing is written and the stop is kept for then.
   */
  @Override
  public Optional<String> interrupt(String id) {
    if (session == null) {
      stopping = !held.isEmpty();
      return Optional.empty();
    }
    if (!prompting) {
      return Optional.empty();
    }
    var lines = new ArrayList<String>();
    lines.add(
        YamlUtil.dumpJson(
            object(
                "jsonrpc",
                "2.0",
                "method",
                "session/cancel",
                "params",
                object("sessionId", session))));
    pending.values().forEach(asked -> lines.add(outcome(asked, object("outcome", "cancelled"))));
    pending.clear();
    return Optional.of(String.join("\n", lines));
  }

  /**
   * The mode set, or, before the session is named, kept to be set once it is; nothing under agy's
   * flag that asks nothing, whose process is in that mode alone.
   */
  @Override
  public Optional<String> mode(String id, String mode) {
    if (skipping) {
      return Optional.empty();
    }
    if (session == null) {
      wanted = mode;
      return Optional.empty();
    }
    modesAsked.add(id);
    return Optional.of(setMode(id, mode));
  }

  /** A change across agy's flag that asks nothing, which only its launch sets. */
  @Override
  public boolean relaunches(String mode) {
    return skipping != AntigravityChat.skipsPermissions(mode);
  }

  /**
   * @throws IllegalStateException always: no model of agy's is offered a person to choose
   */
  @Override
  public String model(String id, String model) {
    throw new IllegalStateException("An Antigravity chat offers no models to choose.");
  }

  private String setMode(String id, String mode) {
    return request(id, "session/set_mode", object("sessionId", session, "modeId", mode));
  }
}
