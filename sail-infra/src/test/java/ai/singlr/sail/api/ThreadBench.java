/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import ai.singlr.sail.store.TurnStore;
import java.nio.file.Path;
import java.time.Clock;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;

/**
 * Shared test rig for agent turns in threads, composing {@link ChatBench} with {@link
 * MessagingRouter.Stores} on the same database, a {@link TurnTestExecutor}, channels {@code acme}
 * (claude-code) and {@code beta} (codex), and an optional live {@link ThreadHttp} server.
 */
final class ThreadBench implements AutoCloseable {

  /** A restarted host + turns pair over the same database, simulating a server restart. */
  static final class Restarted implements AutoCloseable {
    private final ChatHost host;
    private final ThreadTurns turns;

    Restarted(ChatHost host, ThreadTurns turns) {
      this.host = host;
      this.turns = turns;
    }

    ChatHost host() {
      return host;
    }

    ThreadTurns turns() {
      return turns;
    }

    @Override
    public void close() {
      turns.close();
      host.close();
    }
  }

  final ChatBench chat;
  final StreamHub hub;
  final MessagingRouter.Stores stores;
  final TurnStore turnStore;
  final TurnTestExecutor executor;
  final ThreadTurns turns;
  final String samId;
  final String tomId;
  final String adaId;
  final ChannelStore.Channel acmeChannel;
  final ChannelStore.Channel betaChannel;

  private final Clock savedClock;
  private volatile Runnable registeredPass;
  private volatile boolean passStopped;

  /**
   * A bench whose words window never ends by itself: the words gathered leave with the next piece
   * that does not join them, or when their turn ends, so what a test reads is not a race with a
   * window's own thread.
   */
  ThreadBench(Path dir) {
    this(
        dir,
        window -> {
          throw new InterruptedException("the window is the next piece's to close");
        });
  }

  ThreadBench(Path dir, RoomWakeReactor.Delay wordsDelay) {
    this.chat = new ChatBench(dir);
    this.savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = chat.clock.withZone(ZoneOffset.UTC);
    this.samId = chat.samId;
    this.tomId = chat.fdes.byHandle("tom").orElseThrow().id();
    this.adaId = chat.fdes.byHandle("ada").orElseThrow().id();
    chat.processes.container().holdsInstance("acme-tom");
    chat.processes.container().holdsInstance("beta-dock");
    chat.incus.onOk(
        "incus list --format json",
        "["
            + ChatBench.workspace("try", "sam", samId)
            + ", "
            + ChatBench.workspace("tom", "tom", tomId)
            + ", "
            + ChatBench.workspace("beta", "dock", "sam", samId)
            + "]");
    this.hub = new StreamHub(StreamHub.Limits.DEFAULT);
    this.stores = MessagingRouter.Stores.open(chat.db, hub, chat.clock);
    this.turnStore = new TurnStore(chat.db, stores.streamLog());
    this.executor = new TurnTestExecutor();
    this.turns =
        new ThreadTurns(
            stores,
            turnStore,
            chat.host.forThreads(),
            executor,
            ThreadWorkspaces.finder(new BoxInstances(chat.incus)),
            wordsDelay,
            (pass, interval) -> {
              registeredPass = pass;
              passStopped = false;
              return () -> passStopped = true;
            });
    chat.host.logs().setTap(turns.tap());
    hub.onPersonEnded(turns::settle);

    this.acmeChannel = stores.channels().createChannel(samId, "ch-acme", "acme").value();
    stores.channels().addMember(samId, acmeChannel.id(), tomId);
    this.betaChannel = stores.channels().createChannel(samId, "ch-beta", "beta").value();
    stores.channels().addMember(samId, betaChannel.id(), tomId);
  }

  /** Builds a restarted {@link ChatHost} and {@link ThreadTurns} over the same database. */
  Restarted restarted() {
    var newHost = chat.restarted();
    var newTurns =
        new ThreadTurns(
            stores,
            turnStore,
            newHost.forThreads(),
            executor,
            ThreadWorkspaces.finder(new BoxInstances(chat.incus)),
            duration -> {},
            (pass, interval) -> () -> {});
    newHost.logs().setTap(newTurns.tap());
    hub.onPersonEnded(newTurns::settle);
    return new Restarted(newHost, newTurns);
  }

  ThreadStore.Thread createThread(
      String ownerId,
      String channelId,
      String clientId,
      String title,
      String text,
      List<String> mentions) {
    var created =
        stores
            .threads()
            .createThread(
                ownerId,
                channelId,
                clientId,
                title,
                text,
                ThreadStore.Visibility.CHANNEL,
                mentions);
    if (created.value().agent() != null) {
      turns.posted(created.value().id(), ownerId, false);
    }
    return created.value();
  }

  ThreadMessages.Message post(
      String authorId,
      String threadId,
      String clientId,
      String text,
      ThreadMessages.ReplyWhen when,
      List<String> mentions) {
    var posted = stores.messages().postMessage(authorId, threadId, clientId, text, when, mentions);
    turns.posted(threadId, authorId, posted.created() && when == ThreadMessages.ReplyWhen.NOW);
    return posted.value();
  }

  StreamConnection openStream(String personId) {
    return hub.open(stores.streamLog(), personId, "cred-" + personId, Optional.empty())
        .connection();
  }

  List<StreamConnection.Delivery> drain(StreamConnection conn) {
    var out = new ArrayList<StreamConnection.Delivery>();
    while (conn.pending()) {
      out.addAll(StreamHubTest.next(conn).orElseThrow());
    }
    return out;
  }

  List<Map<String, Object>> drainWords(StreamConnection conn) {
    return drain(conn).stream()
        .filter(delivery -> delivery.event() == null)
        .filter(delivery -> StreamHubTest.liveCursor(delivery).isEmpty())
        .map(TurnWordsTest::parseWords)
        .toList();
  }

  List<ThreadMessages.Message> messages(String personId, String threadId) {
    return stores.messages().messages(personId, threadId, null, 100).value().messages();
  }

  Runnable registeredPass() {
    return registeredPass;
  }

  boolean passStopped() {
    return passStopped;
  }

  @Override
  public void close() {
    turns.close();
    executor.close();
    hub.close();
    DateTimeUtils.clock = savedClock;
    chat.close();
  }
}
