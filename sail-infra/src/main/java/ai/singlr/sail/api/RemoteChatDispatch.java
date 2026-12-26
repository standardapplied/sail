/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.runner.HybridChatOfThread;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.LoginStore;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.ThreadAgents;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Consumer;
import java.util.function.Supplier;

/**
 * Remote-runner turn dispatcher backing {@link ChatOfThread}: routes {@code open}, {@code say},
 * {@code stop}, {@code end}, and serialized fast-accept {@code answer} calls to a connected runner
 * over {@link HybridChatOfThread}.
 */
final class RemoteChatDispatch {

  @FunctionalInterface
  private interface RemoteCall<T> {
    T run() throws Exception;
  }

  private final RunnerStore runners;
  private final HybridChatOfThread hybrid;
  private final LoginStore logins;
  private final ChatLogs logs;
  private final boolean remoteCompanySocket;
  private final ConcurrentHashMap<String, Object> answerLocks = new ConcurrentHashMap<>();

  RemoteChatDispatch(
      RunnerStore runners,
      RunnerRegistry registry,
      LoginStore logins,
      ChatLogs logs,
      boolean remoteCompanySocket) {
    this.runners = Objects.requireNonNull(runners, "runners");
    this.hybrid =
        new HybridChatOfThread(
            HybridChatOfThread.LocalDelegate.REMOTE_ONLY,
            this.runners,
            Objects.requireNonNull(registry, "registry"));
    this.logins = logins;
    this.logs = logs;
    this.remoteCompanySocket = remoteCompanySocket;
  }

  boolean isRemote(String threadId) {
    return runners.runnerOfThread(threadId).isPresent();
  }

  String open(
      String thread,
      String owner,
      String project,
      String workspace,
      String harness,
      String mode,
      boolean stored) {
    var loginEnv =
        stored
            ? RemoteTurnIngest.resolveLoginEnv(logins, owner, harness)
            : Map.<String, String>of();
    return callRemote(
        () ->
            hybrid.open(
                context(thread, owner, owner),
                project,
                workspace,
                harness,
                mode,
                null,
                stored,
                loginEnv,
                remoteCompanySocket));
  }

  void say(ChatStore store, ChatStore.Chat chat, String session, String text, String clientId) {
    callRemote(
        () -> {
          hybrid.say(context(chat.thread(), chat.opener(), chat.opener()), session, text, clientId);
          return null;
        });
    if (logs != null
        && (clientId == null || store.byClientId(session, ChatLog.MESSAGE, clientId).isEmpty())) {
      var log = logs.of(session);
      var localSeq = log.opens(new ChatWire.Message(text, false, clientId, null));
      log.handed(localSeq);
    }
  }

  void answer(
      Supplier<ChatStore.Chat> latestChat,
      ChatLaunch launch,
      String session,
      String requestId,
      ChatWire.Reply reply,
      Consumer<String> onRemoteFailure) {
    ChatStore.Chat chat;
    HybridChatOfThread.Context context;
    synchronized (answerLocks.computeIfAbsent(session, ignored -> new Object())) {
      chat = latestChat.get();
      if (chat.ended()) {
        throw ChatAnswers.ended(chat, "answer");
      }
      context = context(chat.thread(), chat.opener(), chat.opener());
      hybrid.verifyOnline(context);
      if (logs != null) {
        var log = logs.of(session);
        validateRequest(chat, log.about(requestId), requestId, reply);
        var by = launch.asPerson(chat.opener(), () -> Actor.current().handle());
        log.log(
            new ChatWire.Answered(
                requestId, reply.decision(), reply.message(), reply.answers(), by));
      }
    }
    var target = chat;
    var targetContext = context;
    Thread.ofVirtual()
        .name("sail-remote-answer-" + session)
        .start(
            () -> deliverAnswer(target, targetContext, session, requestId, reply, onRemoteFailure));
  }

  boolean stop(ChatStore.Chat chat, String session) {
    return callRemote(() -> hybrid.stop(context(chat.thread(), chat.opener(), null), session));
  }

  void end(ChatStore.Chat chat, String session) {
    callRemote(
        () -> {
          hybrid.end(context(chat.thread(), chat.opener(), null), session);
          return null;
        });
  }

  private HybridChatOfThread.Context context(String thread, String owner, String actor) {
    var direct = runners.threadDirect(thread).orElse(ThreadAgents.Direct.OWNER);
    return new HybridChatOfThread.Context(thread, owner, actor, direct);
  }

  private static void validateRequest(
      ChatStore.Chat chat, List<ChatStore.Item> about, String requestId, ChatWire.Reply reply) {
    var asks = about.stream().filter(ChatLog::asks).toList();
    var lastAsk = asks.isEmpty() ? null : asks.getLast();
    if (lastAsk == null) {
      throw new ApiException(
          ErrorCode.NOT_FOUND, "There is no request " + requestId + " in this chat.");
    }
    if (about.stream().anyMatch(it -> it.seq() > lastAsk.seq() && ChatLog.answers(it))) {
      throw new ApiException(ErrorCode.REQUEST_ANSWERED, "You answered this already.");
    }
    var withdrawnKind = ChatWire.kind(ChatItem.Withdrawn.class);
    if (about.stream()
        .anyMatch(it -> it.seq() > lastAsk.seq() && withdrawnKind.equals(it.kind()))) {
      throw new ApiException(
          ErrorCode.REQUEST_WITHDRAWN,
          Harnesses.of(chat.harness()).displayName()
              + " no longer waits for this answer, so it was not sent.");
    }
    var isQuestion = ChatWire.kind(ChatItem.Question.class).equals(lastAsk.kind());
    if (isQuestion
        && (reply.decision() == ChatWire.Decision.ALLOW
            || reply.decision() == ChatWire.Decision.ALLOW_ALWAYS)) {
      throw new IllegalArgumentException(
          "A question takes answer or deny, not " + reply.decision().wire() + ".");
    }
    if (!isQuestion && reply.decision() == ChatWire.Decision.ANSWER) {
      throw new IllegalArgumentException("Only a question takes answer.");
    }
  }

  private void deliverAnswer(
      ChatStore.Chat chat,
      HybridChatOfThread.Context context,
      String session,
      String requestId,
      ChatWire.Reply reply,
      Consumer<String> onRemoteFailure) {
    try {
      hybrid.answer(context, session, requestId, reply);
    } catch (Exception failed) {
      ApiLog.unexpected("remote turn.answer " + session + "/" + requestId, failed);
      if (onRemoteFailure != null) {
        var agentName = Harnesses.of(chat.harness()).displayName();
        onRemoteFailure.accept(
            agentName
                + " did not get your answer on the remote runner; send a follow-up message or"
                + " interrupt the turn to continue.");
      }
    }
  }

  private static <T> T callRemote(RemoteCall<T> call) {
    try {
      return call.run();
    } catch (RuntimeException e) {
      throw e;
    } catch (Exception e) {
      throw new ApiException(ErrorCode.INTERNAL, e.getMessage());
    }
  }
}
