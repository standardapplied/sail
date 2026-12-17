/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.store.AskStore;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.ThreadMessages;
import java.time.Instant;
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
                    tell(ask, new Answering(personId, threadId, askSeq, clientId, reply, held())));
    return stores.channels().flagged(personId, () -> made, answer -> answer.value().threadId());
  }

  /**
   * The chat logged the answer to request {@code requestId} that this thread of execution is
   * giving: the thread's {@code answer} message is written and its ask marked answered, in the chat
   * log's own write. An answer no route of a thread is giving is none of a thread's.
   */
  void record(Instant at) {
    if (ANSWERING.isBound()) {
      var answering = ANSWERING.get();
      answering
          .made()
          .set(
              asks.answered(
                  answering.personId(),
                  answering.threadId(),
                  answering.askSeq(),
                  answering.clientId(),
                  answering.reply(),
                  at));
      policy.onAskAnswered(answering.threadId());
    }
  }

  private static AtomicReference<Created<ThreadMessages.Message>> held() {
    return new AtomicReference<>();
  }

  /**
   * Tells the harness {@code answering}'s reply to {@code ask}. An ask the harness no longer waits
   * on is refused in the chat's own words; so is an answer the chat logged and its process then did
   * not take, which the thread, as the chat's log, keeps as given, the turn's cut saying why.
   */
  private Created<ThreadMessages.Message> tell(AskStore.Ask ask, Answering answering) {
    if (ask.answered()) {
      throw new MessagingConflictException(ask.ownerName() + " answered this already.");
    }
    if (ask.withdrawn() != null) {
      throw new MessagingConflictException(ask.withdrawn());
    }
    if (AskStore.isCompanyAsk(ask.requestId())) {
      var answered =
          asks.answered(
              answering.personId(),
              answering.threadId(),
              answering.askSeq(),
              answering.clientId(),
              answering.reply(),
              stores.clock().instant());
      var approvedKey =
          answering.reply().decision() == ChatWire.Decision.ALLOW
              ? AskStore.approvalKeyOf(ask.requestId())
              : null;
      policy.onAskAnswered(answering.threadId(), approvedKey);
      return answered;
    }
    try {
      ScopedValue.where(ANSWERING, answering)
          .run(() -> seam.answer(ask.session(), ask.requestId(), answering.reply()));
    } catch (ApiException refused) {
      throw new MessagingConflictException(refused.reason());
    }
    return Objects.requireNonNull(answering.made().get(), "the chat logged no answer");
  }
}
