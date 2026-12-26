/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.mainloop.SailCompanyActions;
import ai.singlr.sail.routine.RoutineGrantStore;
import ai.singlr.sail.store.ApprovalDetail;
import ai.singlr.sail.store.AskStore;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.ThreadMessages;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.atomic.AtomicReference;

/**
 * An owner's answer to their agent's ask ({@code POST
 * /v1/threads/{thread}/messages/{message}:answer}), on the request's own thread and under no
 * thread's lock. The harness is told through the chat's own answer path; the chat logs the answer
 * before it tells the harness, and in that same write the thread's {@code answer} message is
 * written and its ask marked answered ({@link #record}, called by the chat log's tap). So what the
 * chat's log says of a request and what the thread shows of its ask are kept, or undone, together:
 * no turn's end, and no stop of sail, finds an answer the harness was given on an ask still open.
 */
final class ThreadAsks {

  /** The answer being given on this thread of execution, and the message it made once recorded. */
  private record Answering(
      String personId,
      String threadId,
      long askSeq,
      String clientId,
      ChatWire.Reply reply,
      AtomicReference<Created<ThreadMessages.Message>> made) {}

  private static final ScopedValue<Answering> ANSWERING = ScopedValue.newInstance();

  private final MessagingRouter.Stores stores;
  private final AskStore asks;
  private final ChatOfThread seam;
  private volatile TurnPolicy policy = TurnPolicy.DEFAULT;

  ThreadAsks(MessagingRouter.Stores stores, AskStore asks, ChatOfThread seam) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.asks = Objects.requireNonNull(asks, "asks");
    this.seam = Objects.requireNonNull(seam, "seam");
  }

  /** Installs the turn permission and lifecycle policy used by thread turns. */
  void usePolicy(TurnPolicy policy) {
    this.policy = Objects.requireNonNull(policy, "policy");
  }

  /** Returns the active turn permission and lifecycle policy. */
  TurnPolicy policy() {
    return policy;
  }

  /**
   * Answers {@code requestId} on {@code session} automatically from policy evaluation, ignoring
   * races where the harness stopped waiting before the executor ran.
   */
  boolean autoAnswer(String session, String requestId, ChatWire.Reply reply) {
    try {
      seam.answer(session, requestId, reply);
      return true;
    } catch (ApiException refused) {
      return false;
    }
  }

  /**
   * The person {@code personId}'s answer to the ask {@code messageId} of thread {@code threadId},
   * under {@code clientId}: refused unless they are the one asked; the same answer sent again is
   * answered as the first was and tells the harness nothing; else the harness is told, which
   * records it. Answers the {@code answer} message with its author's channel flag, as a post's is.
   */
  ChannelStore.Flagged<Created<ThreadMessages.Message>> answer(
      String personId, String threadId, String messageId, String clientId, ChatWire.Reply reply) {
    var startedAt = System.nanoTime();
    var outcome = "error";
    try {
      var seq = ThreadWorkspaces.messageSeqOf(threadId, messageId);
      if (seq.isEmpty()) {
        stores.threads().thread(personId, threadId);
        throw MessagingNotFoundException.ask();
      }
      var askSeq = seq.getAsLong();
      var ask = asks.ask(personId, threadId, askSeq);
      if (!ask.to().equals(personId)) {
        throw new MessagingRefusedException("Only " + ask.ownerName() + " answers this.");
      }
      var made =
          asks.priorAnswer(personId, threadId, askSeq, clientId, reply)
              .orElseGet(
                  () ->
                      tell(
                          ask, new Answering(personId, threadId, askSeq, clientId, reply, held())));
      outcome = made.created() ? "created" : "replayed";
      return stores.channels().flagged(personId, () -> made, answer -> answer.value().threadId());
    } finally {
      ApiLog.askAnswer(
          threadId, messageId, clientId, outcome, (System.nanoTime() - startedAt) / 1_000_000L);
    }
  }

  /**
   * The chat logged the answer to request {@code requestId} that this thread of execution is
   * giving: the thread's {@code answer} message is written and its ask marked answered, in the chat
   * log's own write. An answer no route of a thread is giving is none of a thread's.
   */
  void record(Instant at) {
    if (ANSWERING.isBound()) {
      var answering = ANSWERING.get();
      var recorded =
          asks.answered(
              answering.personId(),
              answering.threadId(),
              answering.askSeq(),
              answering.clientId(),
              answering.reply(),
              at);
      answering.made().set(recorded);
      if (recorded.created()) {
        policy.onAskAnswered(answering.threadId());
      }
    }
  }

  private static AtomicReference<Created<ThreadMessages.Message>> held() {
    return new AtomicReference<>();
  }

  /**
   * Tells the harness {@code answering}'s reply to {@code ask}. An ask the harness no longer waits
   * on is refused in the chat's own words; once the answer is durably logged and handed to the
   * writer or remote runner, this method returns promptly and any asynchronous delivery failure is
   * reported on the thread stream (turn cut for local processes, thread note for remote runners).
   */
  Created<ThreadMessages.Message> tell(
      AskStore.Ask ask, String personId, String clientId, ChatWire.Reply reply) {
    return tell(ask, new Answering(personId, ask.threadId(), ask.seq(), clientId, reply, held()));
  }

  private Created<ThreadMessages.Message> tell(AskStore.Ask ask, Answering answering) {
    if (ask.answered()) {
      return retryOrThrow(
          answering, new MessagingConflictException(ask.ownerName() + " answered this already."));
    }
    if (ask.withdrawn() != null) {
      throw new MessagingConflictException(ask.withdrawn());
    }
    if (AskStore.isCompanyAsk(ask.requestId())) {
      return answerCompanyAsk(ask, answering);
    }
    if (answering.reply().editedText() != null) {
      throw new IllegalArgumentException(
          "edited_text is only supported for outbound post_message approvals.");
    }
    var agent = asks.sessionAgent(ask.session()).orElse(null);
    try {
      ScopedValue.where(ANSWERING, answering)
          .run(
              () ->
                  seam.answer(
                      ask.session(),
                      ask.requestId(),
                      answering.reply(),
                      failure -> postDeliveryFailureNote(answering.threadId(), agent, failure)));
    } catch (ApiException | MessagingConflictException refused) {
      var conflict =
          refused instanceof MessagingConflictException existing
              ? existing
              : new MessagingConflictException(((ApiException) refused).reason());
      return retryOrThrow(answering, conflict);
    }
    return Objects.requireNonNull(answering.made().get(), "the chat logged no answer");
  }

  private void postDeliveryFailureNote(String threadId, String agent, String failure) {
    if (agent != null) {
      stores.messages().note(threadId, agent, failure);
    }
  }

  private Created<ThreadMessages.Message> retryOrThrow(
      Answering answering, MessagingConflictException conflict) {
    return asks.priorAnswer(
            answering.personId(),
            answering.threadId(),
            answering.askSeq(),
            answering.clientId(),
            answering.reply())
        .orElseThrow(() -> conflict);
  }

  private Created<ThreadMessages.Message> answerCompanyAsk(AskStore.Ask ask, Answering answering) {
    var reply = answering.reply();
    var approval =
        ApprovalDetail.approvalOfAsk(stores.db(), answering.threadId(), answering.askSeq())
            .orElse(Map.of());
    var editedText = reply.editedText();
    var editedKey = editedText == null ? null : computeEditedPostKey(approval, editedText);
    var grantTarget =
        reply.decision() == ChatWire.Decision.ALLOW_ALWAYS
            ? requireAlwaysAllowTarget(approval)
            : null;
    var now = stores.clock().instant();
    Runnable onCreatedInTx = null;
    if (grantTarget != null) {
      var isAdmin =
          Access.decide(Actor.current(), Action.MANAGE_PEOPLE, Resources.people())
              instanceof Decision.Allowed;
      onCreatedInTx =
          () ->
              RoutineGrantStore.grantAuthorizedInTx(
                  stores.db(),
                  grantTarget.routineId(),
                  grantTarget.channelId(),
                  RoutineGrantStore.ACTION_POST_MESSAGE,
                  answering.personId(),
                  isAdmin,
                  now);
    }
    var answered =
        asks.answered(
            answering.personId(),
            answering.threadId(),
            answering.askSeq(),
            answering.clientId(),
            reply,
            now,
            onCreatedInTx);
    if (answered.created()) {
      var allowed =
          reply.decision() == ChatWire.Decision.ALLOW
              || reply.decision() == ChatWire.Decision.ALLOW_ALWAYS;
      var approvedKey = allowed ? AskStore.approvalKeyOf(ask.requestId()) : null;
      policy.onAskAnswered(answering.threadId(), approvedKey, editedKey, editedText);
    }
    return answered;
  }

  private record GrantTarget(String routineId, String channelId) {}

  private static String computeEditedPostKey(Map<String, Object> approval, String editedText) {
    if (!"post_message".equals(approval.get("action"))
        || !(approval.get("target_thread_id") instanceof String targetThreadId)
        || Strings.isBlank(targetThreadId)) {
      throw new IllegalArgumentException(
          "edited_text is only supported for outbound post_message approvals.");
    }
    var mentions =
        approval.get("mentions") instanceof List<?> list
            ? list.stream().filter(String.class::isInstance).map(String.class::cast).toList()
            : List.<String>of();
    return SailCompanyActions.postApprovalKey(targetThreadId, editedText, mentions);
  }

  private static GrantTarget requireAlwaysAllowTarget(Map<String, Object> approval) {
    if (approval.get("routine_id") instanceof String routineId
        && !Strings.isBlank(routineId)
        && approval.get("always_allow_scope") instanceof Map<?, ?> scope
        && "channel_outbound_post".equals(scope.get("kind"))
        && scope.get("channel_id") instanceof String channelId
        && !Strings.isBlank(channelId)) {
      return new GrantTarget(routineId, channelId);
    }
    throw new IllegalArgumentException(
        "allow_always is only supported when always_allow_scope is present.");
  }
}
