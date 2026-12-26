/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.LoginStore;
import ai.singlr.sail.store.RunnerStore;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Consumer;
import java.util.function.Predicate;

/**
 * A thread's conversation, as the thread's host reaches it: a chat of its owner's, in the owner's
 * workspace, that {@link ChatHost} holds as it holds any chat (one process, one lock, the same
 * admission and start) and that none of a person's own chat routes answers for. When wired with
 * {@link #withRemote}, threads assigned to a remote runner route through {@link
 * RemoteChatDispatch}.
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
  private final RemoteChatDispatch remote;

  ChatOfThread(
      ChatStore store,
      ChatLaunch launch,
      ChatTiming timing,
      Hand hand,
      Predicate<String> stop,
      Consumer<String> finish,
      ChatAnswers answers) {
    this(store, launch, timing, hand, stop, finish, answers, null);
  }

  private ChatOfThread(
      ChatStore store,
      ChatLaunch launch,
      ChatTiming timing,
      Hand hand,
      Predicate<String> stop,
      Consumer<String> finish,
      ChatAnswers answers,
      RemoteChatDispatch remote) {
    this.store = Objects.requireNonNull(store, "store");
    this.launch = Objects.requireNonNull(launch, "launch");
    this.timing = Objects.requireNonNull(timing, "timing");
    this.hand = Objects.requireNonNull(hand, "hand");
    this.stop = Objects.requireNonNull(stop, "stop");
    this.finish = Objects.requireNonNull(finish, "finish");
    this.answers = Objects.requireNonNull(answers, "answers");
    this.remote = remote;
  }

  /**
   * Returns a view of this seam that routes runner-assigned threads via {@link RemoteChatDispatch}.
   */
  ChatOfThread withRemote(RunnerStore runners, RunnerRegistry registry) {
    return withRemote(runners, registry, null, null, false);
  }

  ChatOfThread withRemote(
      RunnerStore runners,
      RunnerRegistry registry,
      LoginStore logins,
      ChatLogs logs,
      boolean remoteCompanySocket) {
    return new ChatOfThread(
        store,
        launch,
        timing,
        hand,
        stop,
        finish,
        answers,
        new RemoteChatDispatch(runners, registry, logins, logs, remoteCompanySocket));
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

  String open(
      String thread,
      String owner,
      String project,
      String workspace,
      String harness,
      boolean stored) {
    return open(thread, owner, project, workspace, harness, null, stored);
  }

  String open(
      String thread,
      String owner,
      String project,
      String workspace,
      String harness,
      String ownerAgent,
      boolean stored) {
    if (isRemote(thread)) {
      var mode = launch.firstMode(harness);
      var inside = !stored && launch.signsInInside(harness);
      var session = remote.open(thread, owner, project, workspace, harness, mode, stored);
      store.open(
          new ChatStore.Chat(
              session,
              owner,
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
              thread,
              ownerAgent));
      return session;
    }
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
                  thread,
                  ownerAgent));
          return session;
        });
  }

  void say(String session, String text, String clientId) {
    var chat = threadChat(session);
    if (isRemote(chat.thread())) {
      remote.say(store, chat, session, text, clientId);
      return;
    }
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

  void answer(String session, String requestId, ChatWire.Reply reply) {
    answer(session, requestId, reply, ignored -> {});
  }

  void answer(
      String session, String requestId, ChatWire.Reply reply, Consumer<String> onRemoteFailure) {
    var chat = threadChat(session);
    if (isRemote(chat.thread())) {
      remote.answer(() -> threadChat(session), launch, session, requestId, reply, onRemoteFailure);
      return;
    }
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
    var chat = remoteChat(session);
    if (chat.isPresent()) {
      return remote.stop(chat.get(), session);
    }
    return stop.test(session);
  }

  /** Ends conversation {@code session} and its process: Sail's own doing, no person's. */
  void end(String session) {
    var chat = remoteChat(session);
    if (chat.isPresent()) {
      try {
        remote.end(chat.get(), session);
      } finally {
        store.ended(session, timing.clock().get());
      }
      return;
    }
    finish.accept(session);
  }

  /** Whether conversation {@code session}'s log holds a message said under {@code clientId}. */
  boolean sent(String session, String clientId) {
    return store.byClientId(session, ChatLog.MESSAGE, clientId).isPresent();
  }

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

  private boolean isRemote(String threadId) {
    return remote != null && remote.isRemote(threadId);
  }

  private Optional<ChatStore.Chat> remoteChat(String session) {
    if (remote == null) {
      return Optional.empty();
    }
    return store
        .find(session)
        .filter(chat -> chat.thread() != null && remote.isRemote(chat.thread()));
  }
}
