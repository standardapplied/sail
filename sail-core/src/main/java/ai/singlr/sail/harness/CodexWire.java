/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.harness.HarnessChat.Heard;
import ai.singlr.sail.harness.HarnessChat.Image;
import ai.singlr.sail.harness.HarnessChat.Said;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;

/**
 * Codex's app server's side of a chat process's pipes, as 0.163.0 was recorded: JSON-RPC a message
 * a line, with no {@code jsonrpc} member. It opens with {@code initialize}; once that is answered
 * it says {@code initialized}, asks the models the sign-in may use ({@code model/list}) and starts
 * the chat's thread, or resumes the one a launch names, always in full access ({@code
 * approvalPolicy: never}, {@code sandbox: danger-full-access}, the pair its terminal's flag sets),
 * in which it was recorded asking nothing. A message said before the thread is named is held until
 * it is, asking nothing of its own while the opening is unanswered, and a thread it refused is
 * asked for again with the next message. A turn is {@code turn/start}, begun at {@code
 * turn/started} and ended by {@code turn/completed}, which says whether it completed, was
 * interrupted or failed; a tool it cut gets no end of its own (recorded), so its turn's end ends
 * it. Its words stream ({@code item/agentMessage/delta}), each message's first fragment a new
 * paragraph. There is no request that sets a model: it rides the next {@code turn/start}, and a
 * name the app server does not list is taken, fails the turn and stays the thread's (recorded), so
 * a model asked for is checked against the list first. Anything the app server asks of its client,
 * which full access was never recorded doing, is refused at once.
 *
 * <p>What it says that is none of these is shown by one rule: an item or a notice with a neutral
 * item of its own is that item (a retry, {@link ChatItem.Retrying}; a compaction, {@link
 * ChatItem.Compacted}); every other is no row at all, never a raw line: its reasoning and its plan,
 * which have no item of their own; a sub-agent's call, never recorded; its limits' state, kept only
 * for when a turn fails at one; hooks, warnings and the thread's own status.
 */
final class CodexWire implements HarnessChat.Wire {

  private static final int MAX_LINE_CHARS = 1 << 20;
  private static final String OPENING = "open";
  private static final String MODELS = "models";
  private static final String THREAD = "thread";
  private static final String TURN = "turn";
  private static final String SEARCH = "webSearch";

  /** JSON-RPC's code for a method its receiver does not serve. */
  private static final int NOT_SERVED = -32601;

  private final CodexItems items;
  private final HarnessChat.Launch launch;
  private final String provider;
  private final String mode;

  /** The input of each message held until the thread is named. */
  private final List<List<Object>> held = new ArrayList<>();

  /** The models asked for and not yet checked, each under the id its request was made as. */
  private final Map<String, String> modelsAsked = new HashMap<>();

  /** The tools begun in the open turn and not yet ended. */
  private final Set<String> running = new LinkedHashSet<>();

  /** The messages of the open turn whose words arrived as fragments, so are not said again. */
  private final Set<String> streamed = new HashSet<>();

  /** Whether the opening was answered: before it the app server takes no other request. */
  private boolean opened;

  private String thread;
  private boolean threadAsked;
  private String turn;

  /**
   * Whether the app server said the open turn started: only then does it take a stop of it. One
   * sent between the turn's naming and that was recorded refused ("no active turn to interrupt"),
   * and the turn ran on.
   */
  private boolean started;

  private boolean stopping;
  private int retries;

  /** When the sign-in's limit resets, as the app server last said, in epoch seconds; 0 unsaid. */
  private long limitResets;

  private String model;
  private long tokensIn;
  private long tokensOut;

  /**
   * The wire of a process of {@code chat} started with {@code launch}, its stored key's provider
   * {@code provider}, null when it signs in as the workspace is.
   */
  CodexWire(HarnessChat chat, HarnessChat.Launch launch, String provider) {
    this.items = new CodexItems(chat);
    this.launch = launch;
    this.provider = provider;
    this.mode = chat.modes().getFirst().name();
  }

  @Override
  public List<String> opening() {
    return List.of(
        request(
            OPENING,
            "initialize",
            object("clientInfo", object("name", "sail", "title", "Sail", "version", "1"))));
  }

  /**
   * The thread's request: a resumed one names this launch's provider, since a thread made under
   * another process's is refused without it ("Model provider … not found", recorded).
   */
  private String threadRequest() {
    threadAsked = true;
    var params = object("approvalPolicy", "never", "sandbox", "danger-full-access");
    if (launch.model() != null) {
      params.put("model", launch.model());
    }
    if (launch.resume().isEmpty()) {
      return request(THREAD, "thread/start", params);
    }
    params.put("threadId", launch.resumeSessionId());
    params.put("excludeTurns", true);
    if (provider != null) {
      params.put("modelProvider", provider);
    }
    return request(THREAD, "thread/resume", params);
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
    if (method == null) {
      return answered(String.valueOf(id), message);
    }
    if (id != null) {
      return new Heard(
          List.of(new ChatItem.Unreadable(false, false)),
          null,
          null,
          false,
          false,
          List.of(
              YamlUtil.dumpJson(
                  object(
                      "id",
                      id,
                      "error",
                      object("code", NOT_SERVED, "message", "Sail answers no request.")))));
    }
    var params = CodexChat.map(message.get("params"));
    return switch (String.valueOf(method)) {
      case "turn/started" -> named(CodexChat.map(params.get("turn")), true);
      case "item/started" -> Heard.of(started(CodexChat.map(params.get("item"))));
      case "item/agentMessage/delta" -> Heard.of(fragment(params));
      case "item/completed" -> Heard.of(completed(CodexChat.map(params.get("item"))));
      case "error" -> Heard.of(retrying(params));
      case "account/rateLimits/updated" -> limits(CodexChat.map(params.get("rateLimits")));
      case "thread/tokenUsage/updated" ->
          counted(CodexChat.map(CodexChat.map(params.get("tokenUsage")).get("last")));
      case "turn/completed" -> Heard.of(ended(CodexChat.map(params.get("turn"))));
      default -> Heard.of(List.of());
    };
  }

  private Heard answered(String id, Map<String, Object> message) {
    var result = CodexChat.map(message.get("result"));
    var refused = message.containsKey("error");
    var words = CodexChat.text(CodexChat.map(message.get("error")), "message");
    if (modelsAsked.containsKey(id)) {
      return Heard.of(List.of(modelAnswered(id, modelsAsked.remove(id), result)));
    }
    return switch (id) {
      case OPENING -> opened(refused, words);
      case MODELS ->
          Heard.of(refused ? List.of() : List.of(new ChatItem.Models(CodexItems.models(result))));
      case THREAD ->
          refused ? threadRefused(words) : threadNamed(CodexChat.map(result.get("thread")));
      case TURN ->
          refused
              ? Heard.of(closed(new ChatItem.Failed(words, null, false), Map.of()))
              : named(CodexChat.map(result.get("turn")), false);
      default -> Heard.of(List.of());
    };
  }

  /**
   * The opening answered: the thread is asked for, or, the opening refused, each message held is
   * failed in the app server's words as a refused thread's is, and the next asks for the thread,
   * which it then refuses in its own words.
   */
  private Heard opened(boolean refused, String words) {
    opened = true;
    return refused
        ? threadRefused(words)
        : new Heard(
            List.of(),
            null,
            null,
            false,
            false,
            List.of(
                YamlUtil.dumpJson(object("method", "initialized", "params", object())),
                request(MODELS, "model/list", object()),
                threadRequest()));
  }

  private Heard threadNamed(Map<String, Object> named) {
    thread = CodexChat.text(named, "id");
    var turns = held.stream().map(this::turnStart).toList();
    held.clear();
    return new Heard(
        List.of(
            new ChatItem.Session(
                CodexChat.text(named, "model"), mode, List.of(), List.of(), false)),
        null,
        new Said(thread, mode),
        false,
        false,
        turns);
  }

  /** A thread refused fails the turn of each message held for it, in Codex's own words. */
  private Heard threadRefused(String words) {
    threadAsked = false;
    var waiting = !held.isEmpty();
    held.clear();
    return Heard.of(
        waiting
            ? closed(new ChatItem.Failed(words, null, false), Map.of())
            : List.of(new ChatItem.Failed(words, null, false)));
  }

  /**
   * A turn named, by the answer to its request or, {@code underway}, as the app server says it
   * started: one a stop was asked of before that is stopped now.
   */
  private Heard named(Map<String, Object> named, boolean underway) {
    var began = turn == null;
    turn = CodexChat.text(named, "id");
    started |= underway;
    var stop = started && stopping;
    stopping &= !stop;
    return new Heard(List.of(), null, null, began, stop, List.of());
  }

  private List<ChatItem> started(Map<String, Object> item) {
    var type = String.valueOf(item.get("type"));
    if (!items.isTool(type) || SEARCH.equals(type)) {
      return List.of();
    }
    running.add(CodexChat.text(item, "id"));
    return List.of(items.tool(type, item));
  }

  /** A fragment of a message's words, the first of each message a new paragraph. */
  private List<ChatItem> fragment(Map<String, Object> params) {
    var words = CodexChat.text(params, "delta");
    if (words == null || words.isEmpty()) {
      return List.of();
    }
    var first = streamed.add(String.valueOf(params.get("itemId")));
    return List.of(new ChatItem.Text(null, words, first, false));
  }

  /**
   * A request to the model that failed and is tried again ({@code willRetry}), in the app server's
   * own count where its words end in one (recorded: "Reconnecting... 2/5"); one that is not tried
   * again says nothing here, since its turn's end says it.
   */
  private List<ChatItem> retrying(Map<String, Object> params) {
    if (!Boolean.TRUE.equals(params.get("willRetry"))) {
      return List.of();
    }
    return List.of(items.retrying(CodexChat.map(params.get("error")), ++retries));
  }

  private Heard limits(Map<String, Object> limits) {
    limitResets = CodexChat.count(CodexChat.map(limits.get("primary")).get("resetsAt"));
    return Heard.of(List.of());
  }

  private List<ChatItem> completed(Map<String, Object> item) {
    var type = String.valueOf(item.get("type"));
    var id = CodexChat.text(item, "id");
    if ("agentMessage".equals(type)) {
      return streamed.remove(id)
          ? List.of()
          : List.of(new ChatItem.Text(null, CodexChat.text(item, "text"), true, false));
    }
    if ("contextCompaction".equals(type)) {
      return List.of(new ChatItem.Compacted(null, 0, 0, false));
    }
    if (SEARCH.equals(type)) {
      return List.of(items.tool(type, item), CodexItems.done(type, item));
    }
    return running.remove(id) ? List.of(CodexItems.done(type, item)) : List.of();
  }

  private Heard counted(Map<String, Object> last) {
    tokensIn += CodexChat.count(last.get("inputTokens"));
    tokensOut += CodexChat.count(last.get("outputTokens"));
    return Heard.of(List.of());
  }

  private List<ChatItem> ended(Map<String, Object> ended) {
    var error = CodexChat.map(ended.get("error"));
    return switch (String.valueOf(ended.get("status"))) {
      case "interrupted" -> closed(new ChatItem.Interrupted(), ended);
      case "failed" ->
          closed(
              new ChatItem.Failed(
                  CodexChat.text(error, "message"),
                  CodexItems.login(error.get("codexErrorInfo"), limitResets),
                  false),
              ended);
      default -> closed(null, ended);
    };
  }

  /** The open turn's end: each tool still running ended, how it ended, then what it took. */
  private List<ChatItem> closed(ChatItem how, Map<String, Object> ended) {
    var items = new ArrayList<ChatItem>();
    running.forEach(id -> items.add(new ChatItem.ToolDone(null, id, null, true, false)));
    running.clear();
    streamed.clear();
    started = false;
    retries = 0;
    if (how != null) {
      items.add(how);
    }
    items.add(
        new ChatItem.TurnEnded(
            null, tokensIn, tokensOut, CodexChat.count(ended.get("durationMs"))));
    tokensIn = 0;
    tokensOut = 0;
    turn = null;
    stopping = false;
    return items;
  }

  private ChatItem modelAnswered(String id, String asked, Map<String, Object> result) {
    if (CodexItems.models(result).stream().noneMatch(listed -> listed.name().equals(asked))) {
      return new ChatItem.Refused(id, asked + " is not a model this sign-in may use.", false);
    }
    model = asked;
    return new ChatItem.ModelChanged(asked);
  }

  @Override
  public List<String> message(String text, List<Image> images) {
    var input = new ArrayList<Object>();
    input.add(object("type", "text", "text", text));
    images.forEach(
        image ->
            input.add(
                object(
                    "type",
                    "image",
                    "url",
                    "data:" + image.mediaType() + ";base64," + image.data())));
    if (thread != null) {
      return List.of(turnStart(input));
    }
    held.add(input);
    return opened && !threadAsked ? List.of(threadRequest()) : List.of();
  }

  private String turnStart(List<Object> input) {
    var params = object("threadId", thread, "input", input);
    if (model != null) {
      params.put("model", model);
      model = null;
    }
    return request(TURN, "turn/start", params);
  }

  /**
   * The turn's interrupt, once the app server said the turn started; before that nothing is written
   * and the stop is kept for then ({@link #named}), since an interrupt naming no turn is answered
   * as done and stops nothing, and one naming a turn not yet started is refused (both recorded).
   */
  @Override
  public Optional<String> interrupt(String id) {
    stopping = !started;
    return started
        ? Optional.of(request(id, "turn/interrupt", object("threadId", thread, "turnId", turn)))
        : Optional.empty();
  }

  /** Nothing: its one mode is the one it is in, and the app server is told nothing of it. */
  @Override
  public Optional<String> mode(String id, String mode) {
    return Optional.empty();
  }

  /** The models it lists, asked again: {@code model} is the chat's once it is among them. */
  @Override
  public String model(String id, String model) {
    modelsAsked.put(id, model);
    return request(id, "model/list", object());
  }

  private static String request(String id, String method, Map<String, Object> params) {
    return YamlUtil.dumpJson(object("method", method, "id", id, "params", params));
  }

  private static Map<String, Object> object(Object... pairs) {
    var object = new LinkedHashMap<String, Object>();
    for (var index = 0; index < pairs.length; index += 2) {
      object.put((String) pairs[index], pairs[index + 1]);
    }
    return object;
  }
}
