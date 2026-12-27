/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.regex.Pattern;

/**
 * A harness a person chats with ({@link Harness#chat}): how a process of it is started for a chat
 * ({@link #argv}) and spoken with ({@link #wire}), the modes a person may choose, the models too
 * where it has any (its wire lists them, {@link ChatItem.Models}, and one that lists none has none
 * to choose), and what of its own names a person is shown in a chat's items, in words no client has
 * to know the harness to read. It is handed a person's messages a turn at a time, asks that person
 * before what its mode does not allow, and says what it does; how it is written to and read, and
 * where a turn begins and ends, are its wire's alone, so a host knows nothing of them.
 */
public interface HarnessChat {

  /**
   * Environment variable set to {@code "false"} on company thread launches so Claude Code does not
   * fetch or expose personal {@code claude.ai} cloud connectors (such as Claude Docs).
   */
  String DISABLE_CLAUDEAI_MCP_ENV = "ENABLE_CLAUDEAI_MCP_SERVERS";

  /**
   * Returns {@code true} when {@code rawToolName} targets a personal cloud connector synced from a
   * user's own account (such as {@code mcp__claude_ai_*}), which must be hard-denied inside company
   * threads so company work cannot silently leave Sail for a personal account.
   */
  static boolean isDisallowedPersonalConnector(String rawToolName) {
    if (rawToolName == null || rawToolName.isBlank()) {
      return false;
    }
    var lower = rawToolName.trim().toLowerCase(java.util.Locale.ROOT);
    return lower.startsWith("mcp__claude_ai_") || lower.startsWith("claude_ai_");
  }

  /**
   * Returns {@code true} when {@code request} is a tool permission targeting a personal cloud
   * connector ({@link #isDisallowedPersonalConnector(String)}).
   */
  static boolean isDisallowedPersonalConnector(ChatItem.Request request) {
    if (!(request instanceof ChatItem.Permission permission)) {
      return false;
    }
    var toolName =
        permission.detail() instanceof ChatItem.Detail.Other other
            ? other.name()
            : permission.words();
    return isDisallowedPersonalConnector(toolName);
  }

  /**
   * Environment variables added when launching a company thread session to isolate personal cloud
   * connectors or account state. Harnesses with no extra isolation variables return an empty map.
   */
  default Map<String, String> isolatedThreadEnv() {
    return Map.of();
  }

  /**
   * A request the harness asked, as its wire answers it: the line that tells the harness the
   * person's {@code reply}, held to what was asked.
   */
  @FunctionalInterface
  interface Asked {

    /**
     * @throws IllegalArgumentException for a reply the request does not take, which leaves it asked
     */
    String answer(ChatWire.Reply reply);
  }

  /** The conversation a harness named ({@code conversation}) and the mode it said it is in. */
  record Said(String conversation, String mode) {}

  /**
   * What one line a harness wrote says: what a person is shown of it ({@code items}); how a request
   * among them is answered ({@code asked}, null when none asks); the conversation and mode it named
   * ({@code said}, null when it named neither); whether it began a turn ({@code began}); whether
   * the open turn is to be stopped ({@code stop}), since it waits on what no answer reaches; and
   * what is written back to it at once ({@code replies}), in order.
   */
  record Heard(
      List<ChatItem> items,
      Asked asked,
      Said said,
      boolean began,
      boolean stop,
      List<String> replies) {

    /**
     * @throws IllegalArgumentException for a request heard with no way to answer it
     */
    public Heard {
      items = List.copyOf(items);
      replies = List.copyOf(replies);
      if (asked == null && items.stream().anyMatch(ChatItem.Request.class::isInstance)) {
        throw new IllegalArgumentException("A request is heard with how it is answered.");
      }
    }

    /** A line that says {@code items} and asks nothing else of its host. */
    public static Heard of(List<ChatItem> items) {
      return new Heard(items, null, null, false, false, List.of());
    }
  }

  /**
   * One process's side of a chat's pipes, the only way a host speaks to the harness: the lines
   * written before any other, what each line it writes says, and the lines that hand it a message,
   * stop its turn, change its mode or its model and, through {@link Asked}, answer what it asked. A
   * host writes each line whole, in the order it is given them, and calls a wire under its
   * process's guard, one call at a time, so a wire keeps what its exchange needs between lines (an
   * id it sent, a message held until its harness is ready) with no lock of its own.
   */
  interface Wire {

    /** The lines written before any other: none for a harness that needs no opening. */
    List<String> opening();

    /** What {@code line}, one the harness wrote, says. */
    Heard read(String line);

    /**
     * The lines that hand the harness a person's {@code text} as a turn, with the {@code images} it
     * carries: none while it is not yet ready for one, the line that makes it ready then writing
     * them ({@link Heard#replies}).
     */
    List<String> message(String text, List<Image> images);

    /**
     * The line that stops the turn in progress, named {@code id} where the harness names one: none
     * while the harness has no turn it can stop yet, whose wire then asks for the stop itself as
     * soon as it has ({@link Heard#stop}).
     */
    Optional<String> interrupt(String id);

    /**
     * The line that puts the process in {@code mode} between turns, asked as {@code id}: none for a
     * harness that is told nothing of it, whose mode it is from then on.
     */
    Optional<String> mode(String id, String mode);

    /**
     * Whether putting the process in {@code mode} takes a process of its own: a mode only a launch
     * sets, or one a process launched in such a mode cannot leave. A host then asks no line of
     * {@link #mode}, keeps {@code mode} as the one the next process starts in, and ends this one
     * between turns. None by default.
     */
    default boolean relaunches(String mode) {
      return false;
    }

    /**
     * The line that puts the process on {@code model} between turns, asked as {@code id}: one of
     * the models the harness listed ({@link ChatItem.Models}), by its name there. Its harness then
     * says the chat is on it ({@link ChatItem.ModelChanged}) or refuses it ({@link
     * ChatItem.Refused}). Never called for a harness that lists no models, which has none to
     * choose.
     */
    String model(String id, String model);
  }

  /**
   * An image a message carries, as any harness is handed one: its media type and its bytes in
   * base64. What a harness takes of it is its wire's to say.
   */
  record Image(String mediaType, String data) {}

  /**
   * One chat's launch: the mode it starts in, by the harness's own name, an optional model, the
   * recorded conversation to resume ({@code null} for a fresh one) and the folder beyond its
   * workspace it reads without asking ({@code reads}, {@code null} for none), and whether it is
   * handed a person's stored key ({@code stored}) rather than signing in as the workspace is, which
   * a harness that takes a key only as its launch declares needs to know. A fresh chat starts in
   * one of the chat {@link #modes}, the one a person chose; a resumed chat starts in the mode its
   * harness last said it was in, not the one it first started in, even one that is no chat mode (a
   * workspace's settings may set another default): it is the harness's own word, so it is passed on
   * as it is, once it is known to be a mode's name and no option.
   */
  record Launch(
      String mode,
      String model,
      String resumeSessionId,
      String reads,
      boolean stored,
      String mcpConfig,
      boolean isolateMcp) {

    /**
     * A folder of the dev user's home, by its whole path: no part of it {@code .} or {@code ..}.
     */
    private static final Pattern SAFE_FOLDER =
        Pattern.compile("/home/dev(/(?!\\.{1,2}(/|$))[A-Za-z0-9._][A-Za-z0-9._-]*)+");

    private static final Pattern SAFE_MODE = Pattern.compile("[A-Za-z][A-Za-z0-9_-]{0,63}");

    private static final Pattern SAFE_MODEL =
        Pattern.compile("[A-Za-z0-9][A-Za-z0-9._:\\[\\]-]{0,63}");

    /** Whether {@code name} is a model's name a launch may pass on: never one read as an option. */
    public static boolean isModel(String name) {
      return name != null && SAFE_MODEL.matcher(name).matches();
    }

    /**
     * @throws IllegalArgumentException for a mode that is not a mode's name, a model that is not a
     *     model's name (one starting with a dash would be read as an option), or a session id that
     *     is not {@link Harness#requireSafeSessionId safe}, or a folder that is none of the dev
     *     user's home
     */
    public Launch {
      if (mode == null || !SAFE_MODE.matcher(mode).matches()) {
        throw new IllegalArgumentException(
            "A chat's mode is a mode's name, such as 'default' or 'acceptEdits'.");
      }
      if (model != null && !isModel(model)) {
        throw new IllegalArgumentException(
            "A chat's model is a model's name, such as 'sonnet' or 'claude-sonnet-5-5'.");
      }
      if (resumeSessionId != null) {
        Harness.requireSafeSessionId(resumeSessionId);
      }
      if (reads != null && !SAFE_FOLDER.matcher(reads).matches()) {
        throw new IllegalArgumentException(
            "The folder a chat reads is one of the dev user's home, by its whole path.");
      }
      if (mcpConfig != null && !SAFE_FOLDER.matcher(mcpConfig).matches()) {
        throw new IllegalArgumentException(
            "The MCP config a chat loads is a file in the dev user's home, by its whole path.");
      }
    }

    /** A launch with an optional MCP config file and default (non-strict) MCP loading. */
    public Launch(
        String mode,
        String model,
        String resumeSessionId,
        String reads,
        boolean stored,
        String mcpConfig) {
      this(mode, model, resumeSessionId, reads, stored, mcpConfig, false);
    }

    /** A launch without an MCP config file. */
    public Launch(String mode, String model, String resumeSessionId, String reads, boolean stored) {
      this(mode, model, resumeSessionId, reads, stored, null, false);
    }

    /** A launch that reads no folder beyond its workspace, signed in as the workspace is. */
    public Launch(String mode, String model, String resumeSessionId) {
      this(mode, model, resumeSessionId, null, false, null, false);
    }

    /** The recorded conversation this launch resumes, or empty for a fresh one. */
    public Optional<String> resume() {
      return Optional.ofNullable(resumeSessionId);
    }
  }

  /**
   * The argv of a chat, to be run as a list of arguments, never through a shell: a model's name may
   * hold {@code [} and {@code ]}, which a shell reads as a pattern.
   */
  List<String> argv(Launch launch);

  /** The wire of a process started with {@code launch} ({@link #argv}), made for it alone. */
  Wire wire(Launch launch);

  /**
   * The modes a person may choose for a chat, each with what a person is shown for it ({@code
   * label}) and what it does ({@code about}), the first the one a chat starts in until a person
   * chooses. A mode's {@code name} is the harness's own, as it says which mode it is in. A host
   * takes a person's choice only from these ({@link Harness.Mode#named}).
   */
  List<Harness.Mode> modes();

  /**
   * Whether the harness asks a person before a call it was not allowed. One that never asks does
   * whatever it is told with its owner's sign-in, so in a thread it is directed by its owner alone.
   */
  boolean asks();

  /**
   * Whether a chat may use the sign-in a person made inside their workspace ({@link
   * Harness#signIn}), which Sail never holds, copies or relays; a stored key is always taken.
   */
  boolean signsInInside();

  /**
   * What a person types in a session of the harness to sign in to it, which a chat never sends: its
   * process, given messages over pipes, runs no sign-in, so a client opens the harness's own
   * ({@link SignIn#command}) instead.
   */
  String signInWord();

  /** What a call of the harness's tool {@code tool} does, as a person reads its row. */
  ChatItem.ToolKind kind(String tool);

  /** What a call of {@code tool} with {@code input} works on. */
  ChatItem.Detail detail(String tool, Map<String, Object> input);

  /**
   * The ways to allow the call of {@code tool} with {@code input} always that the harness's own
   * {@code suggestions} offer, each said whole in plain words: what is allowed or changed, and
   * where. None when any suggestion is a shape that cannot be said so, since every suggestion is
   * kept together, or when the call is one the harness was recorded asking for again whatever is
   * kept: a person is never offered more than holds. The one decision for a request's card and for
   * the answer that takes it.
   */
  List<ChatItem.Always> always(String tool, Map<String, Object> input, List<Object> suggestions);

  /**
   * Why a person asking to allow always the call of {@code tool} with {@code input}, for which
   * {@link #always} offers none, is refused, in words a person reads: what the harness offered, and
   * why Sail withholds it when it did.
   */
  String noAlways(String tool, Map<String, Object> input, List<Object> suggestions);
}
