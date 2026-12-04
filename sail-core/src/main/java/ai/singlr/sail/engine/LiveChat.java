/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.LiveStream.Step;
import ai.singlr.sail.harness.HarnessChat;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * A chat's side of Claude Code's live stream ({@link LiveStream}): what a person is shown of each
 * step it reads, as {@link ChatItem}s, and the lines a chat writes on Claude Code's stdin besides a
 * message: its answers to Claude Code's requests and its own requests to Claude Code. Each line is
 * one Claude Code 2.1.332 was written and acted on (the S0 probe's recordings), and each request
 * names an id the caller chooses, which Claude Code's answer names again.
 */
public final class LiveChat {

  /** The most models a chat lists: a harness that names more is read to here. */
  public static final int MODELS = 64;

  private LiveChat() {}

  /**
   * What a person is shown of {@code step}, of a process of the harness {@code chat} speaks for;
   * none for many. The host keeps the step itself: what it answers a request with, the call's input
   * and the harness's own suggestions, is the step's, never an item's.
   */
  public static List<ChatItem> items(Step step, HarnessChat chat) {
    return items(step, chat, null);
  }

  private static List<ChatItem> items(Step step, HarnessChat chat, String under) {
    return switch (step) {
      case Step.Init init ->
          List.of(
              new ChatItem.Session(
                  init.model(), init.mode(), init.commands(), init.skills(), false));
      case Step.TextStarted _ -> List.of(new ChatItem.Text(under, "", true, false));
      case Step.Text text -> List.of(new ChatItem.Text(under, text.text(), false, false));
      case Step.Said said -> List.of(new ChatItem.Text(under, said.text(), true, false));
      case Step.ToolCalls called ->
          called.calls().stream().<ChatItem>map(call -> row(call, chat, under)).toList();
      case Step.ToolResults returned ->
          returned.results().stream()
              .<ChatItem>map(
                  result ->
                      new ChatItem.ToolDone(
                          under, result.callId(), result.output(), result.error(), false))
              .toList();
      case Step.Subagent subagent -> items(subagent.step(), chat, subagent.callId());
      case Step.Permission asked -> List.of(permission(asked, chat));
      case Step.Question asked ->
          List.of(new ChatItem.Question(asked.requestId(), asked.callId(), asked.questions()));
      case Step.Plan asked ->
          List.of(new ChatItem.Plan(asked.requestId(), asked.callId(), asked.plan(), false));
      case Step.Shown shown -> List.of(shown.item());
      case Step.Unreadable unreadable ->
          List.of(new ChatItem.Unreadable(unreadable.tooLarge(), unreadable.requestId() == null));
      case Step.Status status ->
          status.mode() == null
              ? List.of()
              : List.of(new ChatItem.ModeChanged(status.mode(), false));
      case Step.Result result -> ended(result);
      case Step.Done done -> models(done.response().get("models"));
      case Step.Working _, Step.Other _ -> List.of();
    };
  }

  /**
   * The models {@code listed} names (Claude Code's answer to {@code initialize}), none when it
   * lists none: at most {@link #MODELS} of them, each by the name a choice of it is asked by
   * ({@code value}), which only one a launch may pass on is, so a choice is never one the harness
   * would read as an option; read as its {@code displayName}, or its name where it gives none.
   */
  private static List<ChatItem> models(Object listed) {
    var models =
        (listed instanceof List<?> all ? all : List.of())
            .stream()
                .filter(Map.class::isInstance)
                .map(Map.class::cast)
                .filter(
                    model ->
                        model.get("value") instanceof String name
                            && HarnessChat.Launch.isModel(name))
                .limit(MODELS)
                .map(
                    model ->
                        new ChatItem.Model(
                            (String) model.get("value"),
                            model.get("displayName") instanceof String label
                                ? label
                                : (String) model.get("value"),
                            model.get("description") instanceof String about ? about : null,
                            model.get("resolvedModel") instanceof String resolved ? resolved : null,
                            false))
                .toList();
    return models.isEmpty() ? List.of() : List.of(new ChatItem.Models(models));
  }

  /**
   * A call's row: in the words Claude Code gives it ({@code description}), else its first string
   * argument.
   */
  private static ChatItem row(LiveStream.ToolCall call, HarnessChat chat, String under) {
    var words =
        call.input().get("description") instanceof String described && !described.isBlank()
            ? described
            : LiveStream.first(call.input());
    return new ChatItem.Tool(
        under,
        call.id(),
        chat.kind(call.tool()),
        words,
        chat.detail(call.tool(), call.input()),
        false);
  }

  private static ChatItem permission(Step.Permission asked, HarnessChat chat) {
    return new ChatItem.Permission(
        asked.requestId(),
        asked.callId(),
        asked.agentId(),
        chat.kind(asked.tool()),
        Strings.isNotBlank(asked.description()) ? asked.description() : asked.displayName(),
        asked.reason(),
        chat.detail(asked.tool(), asked.input()),
        chat.always(asked.tool(), asked.input(), asked.suggestions()),
        false);
  }

  /**
   * How a turn ended: stopped by a person or failed, then what it cost. A stopped turn is flagged
   * an error by Claude Code, and is no failure. Who began it is said at its start ({@link
   * ChatItem.SelfStarted}), never here.
   */
  private static List<ChatItem> ended(Step.Result result) {
    var items = new ArrayList<ChatItem>();
    if (result.interrupted()) {
      items.add(new ChatItem.Interrupted());
    } else if (result.error()) {
      items.add(
          new ChatItem.Failed(
              result.text().isBlank()
                  ? Objects.requireNonNullElse(result.reason(), "")
                  : result.text(),
              result.login(),
              false));
    }
    items.add(result.turn());
    return items;
  }

  /** Allows the call Claude Code asked about, run with {@code input}: its own, or a changed one. */
  public static String allow(String requestId, Map<String, Object> input) {
    return respond(
        requestId,
        LiveStream.ordered("behavior", "allow", "updatedInput", Objects.requireNonNull(input)));
  }

  /**
   * Allows the call and every one like it from now on: with {@code permissions}, the request's own
   * suggestions handed back as they came, which its item's one {@link ChatItem.Always} said; a host
   * offers this only when the item has one. Claude Code keeps a rule it suggests for {@code
   * localSettings} in {@code ~/workspace/.claude/settings.local.json}, a file it makes inside the
   * workspace, and a suggested mode switches the session's mode at once (2.1.332, recorded).
   *
   * @throws IllegalArgumentException when Claude Code suggested nothing to keep
   */
  public static String allowAlways(
      String requestId, Map<String, Object> input, List<Object> permissions) {
    if (permissions.isEmpty()) {
      throw new IllegalArgumentException(
          "Claude Code offered no way to allow this always; allow it once instead.");
    }
    return respond(
        requestId,
        LiveStream.ordered(
            "behavior",
            "allow",
            "updatedInput",
            Objects.requireNonNull(input),
            "updatedPermissions",
            permissions));
  }

  /**
   * Answers a question: its {@code input}, the questions as asked, with {@code answers}, each
   * question's text to the label chosen, exactly as the step holds them ({@link
   * Step.Question#questions}, whole, since a question any part of which would be cut is never
   * asked).
   */
  public static String answer(
      String requestId, Map<String, Object> input, Map<String, String> answers) {
    var answered = new LinkedHashMap<>(input);
    answered.put("answers", Objects.requireNonNull(answers));
    return allow(requestId, answered);
  }

  /**
   * Refuses a request that could not be read whole, or that is too large to show a person whole
   * ({@link Step.Unreadable}), at once, so its turn goes on: the agent is told why in plain words,
   * and to split one too large into smaller steps.
   *
   * @throws IllegalArgumentException for one that names no request id: stop its turn instead
   */
  public static String refuseUnreadable(Step.Unreadable unreadable) {
    return deny(
        unreadable.requestId(),
        unreadable.tooLarge()
            ? "This is too large to show a person whole, so no person was asked and it is refused."
                + " Split it into smaller steps, such as a shorter command or a large file written"
                + " in parts."
            : "Sail could not read this request whole, so no person was asked and it is refused."
                + " Ask again in another way if it is still needed.");
  }

  /** Refuses the call, a question or a plan, saying why to the agent in {@code message}. */
  public static String deny(String requestId, String message) {
    return respond(
        requestId,
        LiveStream.ordered(
            "behavior", "deny", "message", Strings.requireNonBlank(message, "message")));
  }

  /**
   * Stops the turn in progress. Claude Code withdraws a request it is waiting on ({@link
   * ChatItem.Withdrawn}), and the turn ends interrupted; the process stays, and takes the next
   * message as a new turn (2.1.332, recorded). A process that ends instead takes every request it
   * held with it, and a resume replays none (recorded): the host withdraws each itself.
   */
  public static String interrupt(String requestId) {
    return ask(requestId, LiveStream.ordered("subtype", "interrupt"));
  }

  /**
   * Puts the session in {@code mode}, one of the harness's chat modes by name; Claude Code says so
   * in a {@link Step.Status} (2.1.332, recorded), and a switch it refuses is a {@link
   * ChatItem.Refused} naming {@code requestId}.
   */
  public static String setMode(String requestId, String mode) {
    return ask(
        requestId,
        LiveStream.ordered(
            "subtype", "set_permission_mode", "mode", Strings.requireNonBlank(mode, "mode")));
  }

  /**
   * Asks Claude Code what a client of its streaming mode is told at the start, the models the
   * sign-in may use among it ({@link ChatItem.Models}): answered at once, before any turn (2.1.335,
   * recorded).
   */
  public static String initialize(String requestId) {
    return ask(requestId, LiveStream.ordered("subtype", "initialize"));
  }

  /**
   * Puts the session on {@code model}, one it listed, from its next turn, in the same process and
   * conversation; Claude Code answers {@code requestId} done ({@link Step.Done}), and a model it
   * refuses is a {@link ChatItem.Refused} naming it, the model before staying (2.1.335, recorded).
   */
  public static String setModel(String requestId, String model) {
    return ask(
        requestId,
        LiveStream.ordered(
            "subtype", "set_model", "model", Strings.requireNonBlank(model, "model")));
  }

  private static String respond(String requestId, Map<String, Object> response) {
    return YamlUtil.dumpJson(
        LiveStream.ordered(
            "type",
            "control_response",
            "response",
            LiveStream.ordered(
                "subtype",
                "success",
                "request_id",
                Strings.requireNonBlank(requestId, "requestId"),
                "response",
                response)));
  }

  private static String ask(String requestId, Map<String, Object> request) {
    return YamlUtil.dumpJson(
        LiveStream.ordered(
            "type",
            "control_request",
            "request_id",
            Strings.requireNonBlank(requestId, "requestId"),
            "request",
            request));
  }
}
