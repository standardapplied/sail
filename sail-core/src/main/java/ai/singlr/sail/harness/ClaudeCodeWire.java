/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.LiveChat;
import ai.singlr.sail.engine.LiveReply;
import ai.singlr.sail.engine.LiveStream;
import ai.singlr.sail.engine.LiveStream.Step;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;

/**
 * Claude Code's side of a chat process's pipes: its streaming mode as {@link LiveStream} reads it,
 * and the lines {@link LiveChat} and {@link LiveReply} write it. It opens by asking what Claude
 * Code tells a client at the start ({@code initialize}), which lists the models the sign-in may
 * use, and whose refusal is no word to the person, who asked nothing; a model asked for is the
 * chat's once Claude Code says that request done, and never once it refused it; a turn begins at
 * each {@code init} it says, and ends at its {@code result}; a request it cannot be shown whole is
 * refused at once, or, naming no id to refuse, stops its turn.
 */
final class ClaudeCodeWire implements HarnessChat.Wire {

  /** The id its opening asks under: one a process, the only one to ask it, never makes again. */
  private static final String OPENING = "initialize";

  private final HarnessChat chat;

  /** The models asked for and not yet answered, each under the id its request was made as. */
  private final Map<String, String> modelsAsked = new HashMap<>();

  /** The wire of a process of Claude Code's chat {@code chat}, whose words its items are in. */
  ClaudeCodeWire(HarnessChat chat) {
    this.chat = chat;
  }

  @Override
  public List<String> opening() {
    return List.of(LiveChat.initialize(OPENING));
  }

  @Override
  public HarnessChat.Heard read(String line) {
    var step = LiveStream.read(line);
    var items = LiveChat.items(step, chat);
    return switch (step) {
      case Step.Init init ->
          new HarnessChat.Heard(
              items,
              null,
              new HarnessChat.Said(init.sessionId(), init.mode()),
              true,
              false,
              List.of());
      case Step.Status status when status.mode() != null ->
          new HarnessChat.Heard(
              items, null, new HarnessChat.Said(null, status.mode()), false, false, List.of());
      case Step.Done done when modelsAsked.containsKey(done.requestId()) ->
          HarnessChat.Heard.of(
              List.of(new ChatItem.ModelChanged(modelsAsked.remove(done.requestId()))));
      case Step.Shown(ChatItem.Refused refused) when OPENING.equals(refused.id()) ->
          HarnessChat.Heard.of(List.of());
      case Step.Shown(ChatItem.Refused refused) when modelsAsked.remove(refused.id()) != null ->
          HarnessChat.Heard.of(items);
      case Step.Unreadable unreadable ->
          new HarnessChat.Heard(
              items,
              null,
              null,
              false,
              unreadable.requestId() == null,
              unreadable.requestId() == null
                  ? List.of()
                  : List.of(LiveChat.refuseUnreadable(unreadable)));
      default ->
          new HarnessChat.Heard(
              items, reply -> LiveReply.reply(step, reply, chat), null, false, false, List.of());
    };
  }

  @Override
  public List<String> message(String text, List<HarnessChat.Image> images) {
    return List.of(
        LiveStream.userMessage(
            text,
            images.stream()
                .map(image -> new LiveStream.Image(image.mediaType(), image.data()))
                .toArray(LiveStream.Image[]::new)));
  }

  @Override
  public Optional<String> interrupt(String id) {
    return Optional.of(LiveChat.interrupt(id));
  }

  @Override
  public Optional<String> mode(String id, String mode) {
    return Optional.of(LiveChat.setMode(id, mode));
  }

  @Override
  public String model(String id, String model) {
    modelsAsked.put(id, model);
    return LiveChat.setModel(id, model);
  }
}
