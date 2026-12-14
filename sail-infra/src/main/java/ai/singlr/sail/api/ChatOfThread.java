/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.store.ChatStore;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Consumer;
import java.util.function.Predicate;

/**
 * A thread's conversation, as the thread's host reaches it: a chat of its owner's, in the owner's
 * workspace, that {@link ChatHost} holds as it holds any chat (one process, one lock, the same
 * admission and start) and that none of a person's own chat routes answers for. It is opened and
 * spoken to as its owner, so nothing is admitted here that the owner's own chat would not be; it is
 * stopped and ended by Sail, since the owner may no longer be there to act.
 */
final class ChatOfThread {

  /** How a message is handed to a chat's process: {@link ChatHost}'s one way. */
  @FunctionalInterface
  interface Hand {
    ChatHost.Sent to(
        String session, String said, String clientId, List<String> attachments, ApiException ended);
  }

  /** One page of a turn's items, and the seq to read on from when more remain, else null. */
  record Page(List<Map<String, Object>> items, Long next) {}

  private final ChatStore store;
  private final ChatLaunch launch;
  private final ChatTiming timing;
  private final Hand hand;
  private final Predicate<String> stop;
  private final Consumer<String> finish;
  private final ChatAnswers answers;

  /**
   * The conversations among the chats {@code store} holds, admitted through {@code launch}, handed
   * a message by {@code hand}, their turn stopped by {@code stop}, ended by {@code finish} and
   * requests answered through {@code answers}: each the host's own way for any chat.
   */
  ChatOfThread(
      ChatStore store,
      ChatLaunch launch,
      ChatTiming timing,
      Hand hand,
      Predicate<String> stop,
      Consumer<String> finish,
      ChatAnswers answers) {
    this.store = Objects.requireNonNull(store, "store");
    this.launch = Objects.requireNonNull(launch, "launch");
    this.timing = Objects.requireNonNull(timing, "timing");
    this.hand = Objects.requireNonNull(hand, "hand");
    this.stop = Objects.requireNonNull(stop, "stop");
    this.finish = Objects.requireNonNull(finish, "finish");
    this.answers = Objects.requireNonNull(answers, "answers");
  }

  /** Thread {@code thread}'s open conversation with {@code harness}, if it has one. */
  Optional<ChatStore.Chat> openSession(String thread, String harness) {
    return ChatStore.ThreadSessions.openFor(store, thread, harness);
  }

  /** All open conversations of thread {@code thread}. */
  List<ChatStore.Chat> openSessions(String thread) {
    return ChatStore.ThreadSessions.openAll(store, thread);
  }

  /**
   * Whether conversation {@code session} is at rest: no turn open and no process started for it
   * that is not known gone, so nothing will hand on what waits in its log.
   */
  boolean idle(String session) {
    return store.find(session).filter(chat -> !chat.launched() && !chat.turnOpen()).isPresent();
  }

  /**
   * Opens thread {@code thread}'s conversation with {@code harness} in its owner {@code owner}'s
   * workspace {@code workspace} of {@code project}: admitted, as the owner, exactly as a chat they
   * open there is ({@link ChatLaunch#admit}), in the harness's first chat mode, on its own model.
   * It signs in with the owner's stored login when they have one for the harness ({@code stored}),
   * else with the harness's own sign-in in the workspace where its chat takes that, else with
   * neither, which the admission refuses as it refuses any chat with no stored login. No process
   * starts until it is said something. Returns its session.
   *
   * @throws ApiException or IllegalArgumentException as {@link ChatHost#open} refuses
   */
  String open(
      String thread,
      String owner,
      String project,
      String workspace,
      String harness,
      boolean stored) {
    return launch.asPerson(
        owner,
        () -> {
          var mode = launch.firstMode(harness);
          var inside = !stored && launch.signsInInside(harness);
          var opener = launch.admit(project, workspace, harness, mode, null, inside, false);
          var session = Ids.newId().toString();
          store.open(
              new ChatStore.Chat(
                  session,
                  opener,
                  project,
                  workspace,
                  harness,
                  mode,
                  inside,
                  null,
                  false,
                  false,
                  0,
                  timing.clock().get(),
                  null,
                  thread));
          return session;
        });
  }

  /**
   * Says {@code text} to conversation {@code session} under {@code clientId}, as its owner: handed
   * as {@link ChatHost#send} hands a person's message, so a process is started for it as its owner
   * starts one, and the same id sent again is taken once.
   *
   * @throws ApiException as a chat's start is refused, or when the conversation has ended
   */
  void say(String session, String text, String clientId) {
    var chat = threadChat(session);
    launch.asPerson(
        chat.opener(),
        () ->
            hand.to(
                session,
                text,
                ChatWire.clientId(clientId),
                List.of(),
                ChatAnswers.ended(chat, "message")));
  }

  /**
   * Answers request {@code requestId} of thread conversation {@code session} with {@code reply}, as
   * its owner, through {@link ChatAnswers#answerThread}.
   *
   * @throws ApiException when the conversation is gone or ended, or the harness no longer waits
   * @throws IllegalArgumentException when {@code reply} is not a decision the request takes
   */
  void answer(String session, String requestId, ChatWire.Reply reply) {
    var chat = threadChat(session);
    launch.asPerson(chat.opener(), () -> answers.answerThread(session, requestId, reply));
  }

  /** Stops thread {@code thread}'s open conversation with {@code harness}, if one is live. */
  void stopThread(String thread, String harness) {
    openSession(thread, harness).map(ChatStore.Chat::id).ifPresent(this::stop);
  }

  private ChatStore.Chat threadChat(String session) {
    return store
        .find(session)
        .filter(found -> found.thread() != null)
        .orElseThrow(
            () ->
                new ApiException(
                    ErrorCode.NOT_FOUND,
                    "This thread's conversation is gone; the next message here starts a new"
                        + " one."));
  }

  /** Stops conversation {@code session}'s open turn; whether one is stopping. */
  boolean stop(String session) {
    return stop.test(session);
  }

  /** Ends conversation {@code session} and its process: Sail's own doing, no person's. */
  void end(String session) {
    finish.accept(session);
  }

  /** Whether conversation {@code session}'s log holds a message said under {@code clientId}. */
  boolean sent(String session, String clientId) {
    return store.byClientId(session, ChatLog.MESSAGE, clientId).isPresent();
  }

  /**
   * The items {@code from} to {@code to} of conversation {@code session} after {@code after}, as a
   * reader of a chat is given them and within a read's bounds ({@link ChatHost#PAGE}, {@link
   * ChatHost#PAGE_CHARS}); none when the chat's log is gone.
   */
  Optional<Page> items(String session, long from, long to, long after) {
    if (store.find(session).isEmpty()) {
      return Optional.empty();
    }
    if (after >= to) {
      return Optional.of(new Page(List.of(), null));
    }
    var held = store.items().between(session, Math.max(from, after + 1L), to, ChatHost.PAGE + 1);
    var page = ChatLog.page(held.subList(0, Math.min(held.size(), ChatHost.PAGE)));
    var next = held.size() > page.size() ? page.getLast().seq() : null;
    return Optional.of(new Page(page.stream().map(ChatLog::wire).toList(), next));
  }
}
