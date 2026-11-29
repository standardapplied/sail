/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.store.ChatStore;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;
import java.util.function.Supplier;

/**
 * The chats this box holds: a person talks to an agent in their own workspace, the agent run as one
 * process over pipes ({@link AgentProcess}) that holds the chat's conversation, and every item of
 * the chat is logged ({@link ChatStore}) before anyone reads it. A chat is started as a pty agent
 * is, through the same doors ({@link HostPty#admitAgent}, {@link HostPty#handOver}), and every
 * route to it is its opener's alone, decided as entering its workspace is. At most one process
 * holds a chat's conversation: only a message, or one left waiting, starts one, under the chat's
 * lock, and whatever process the chat's pid file names is halted first and must be proved gone. It
 * ends after the project's {@code max_idle} with no turn open, and the next message resumes the
 * conversation by id, in the mode in force; a message left waiting when a process ends, or when
 * sail restarts, is delivered by the next. A request the agent makes is logged and held until its
 * person answers it ({@link #answers}) or the harness withdraws it, however long that takes: no
 * time, restart or failure ever answers one.
 */
public final class ChatHost implements AutoCloseable {

  /** What a read from no item's seq is told. */
  static final String AFTER = "after is the seq of the last item read, 0 for none.";

  /** The most items one read answers. */
  static final int PAGE = 500;

  /** The most characters of items one read answers, beyond its first item. */
  static final int PAGE_CHARS = 1 << 20;

  /**
   * How many chats a restart's cleanup or delivery takes up at once: each runs commands in its
   * workspace, all through the one Incus daemon.
   */
  static final int AT_ONCE = 8;

  /** How long a chat's log is kept once it ended. */
  static final Duration RETENTION = Duration.ofDays(30);

  /** What a turn that sail stopping cut says. */
  static final String STOPPED =
      "Sail stopped while this turn was open, so it was cut; your next message starts it again.";

  /** What a turn that a restart of sail cut says. */
  static final String RESTARTED =
      "Sail restarted while this turn was open, so it was cut; your next message starts it again.";

  private static final String MESSAGE = ChatWire.kind(ChatWire.Message.class);

  /** A chat opened: its session id. */
  record Opened(String session) implements Mappable {
    @Override
    public Map<String, Object> toMap() {
      return Map.of("session", session);
    }
  }

  /**
   * What a read answers: the items, oldest first, and whether the chat has ended, said only with
   * its last item: a reader that stops there has everything.
   */
  record Read(List<Map<String, Object>> items, boolean ended) implements Mappable {
    @Override
    public Map<String, Object> toMap() {
      var map = new LinkedHashMap<String, Object>();
      map.put("items", items);
      map.put("ended", ended);
      return map;
    }
  }

  /** A message sent: the number it was logged as, and whether it waits for the turn to end. */
  record Sent(long seq, boolean queued) implements Mappable {
    @Override
    public Map<String, Object> toMap() {
      var map = new LinkedHashMap<String, Object>();
      map.put("seq", seq);
      map.put("queued", queued);
      return map;
    }
  }

  private final ChatStore store;
  private final ChatLaunch launch;
  private final ChatTiming timing;
  private final Map<String, ChatProcess> live = new ConcurrentHashMap<>();
  private final Map<String, Object> locks = new ConcurrentHashMap<>();
  private final Map<String, AtomicLong> arrivals = new ConcurrentHashMap<>();
  private final PeriodicPass sweepPass = new PeriodicPass("chats", this::sweep);
  private volatile boolean closing;

  private final ChatAnswers answers;

  /**
   * The chats {@code store} holds, admitted and started through {@code launch}, on {@code timing}.
   */
  ChatHost(ChatStore store, ChatLaunch launch, ChatTiming timing) {
    this.store = Objects.requireNonNull(store, "store");
    this.launch = Objects.requireNonNull(launch, "launch");
    this.timing = Objects.requireNonNull(timing, "timing");
    this.answers =
        new ChatAnswers(
            (session, work) -> {
              yours(session);
              Supplier<Mappable> done;
              synchronized (lock(session)) {
                done =
                    work.apply(store.find(session).orElseThrow(), log(session), live.get(session));
              }
              return done.get();
            });
  }

  /**
   * What a chat's person answers its agent with, and their stop and mode: reached through this
   * host's held processes alone, under the chat's lock, so none of them ever starts a process; what
   * each wrote is waited for once the lock is let go.
   */
  ChatAnswers answers() {
    return answers;
  }

  /**
   * Takes up the processes a sail before this one left ({@link #reclaim}), then holds every chat to
   * its bounds at {@code interval}. Returns how many turns the restart cut. The messages they left
   * waiting are delivered once sail serves ({@link #deliverWaiting}).
   */
  public int start(Duration interval) {
    var cut = reclaim();
    sweepPass.start(interval);
    return cut;
  }

  /**
   * Opens a chat with {@code harness} in the caller's workspace {@code workspace} of {@code
   * project}, in {@code mode}, signed in with their stored login or, {@code inside}, with the
   * harness's own sign-in there: refused as a pty agent start of it is, word for word, and a
   * harness with no chat sent to a terminal only on a runner with a terminal door ({@code
   * terminal}). No process starts until a message is sent.
   */
  public Opened open(
      String project,
      String workspace,
      String harness,
      String mode,
      boolean inside,
      boolean terminal) {
    var opener = launch.admit(project, workspace, harness, mode, inside, terminal);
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
            null));
    return new Opened(session);
  }

  /**
   * The items of the caller's chat {@code session} after {@code after}: at once when there are any,
   * else once one is logged or {@link ChatTiming#poll} passes, whichever is first; at most {@link
   * #PAGE} of them and, past the first, {@link #PAGE_CHARS}. It says the chat ended only once its
   * process is known gone, with the last of its items. Never starts a process.
   */
  public Read read(String session, long after) {
    if (after < 0) {
      throw new IllegalArgumentException(AFTER);
    }
    yours(session);
    var deadline = timing.clock().get().plus(timing.poll());
    var arrived = arrivals(session);
    while (true) {
      var seen = arrived.get();
      var ended = store.find(session).map(chat -> chat.ended() && !chat.launched()).orElse(true);
      var items = store.after(session, after, PAGE);
      var page = page(items);
      var now = timing.clock().get();
      if (!page.isEmpty() || ended || !now.isBefore(deadline)) {
        return new Read(
            page.stream().map(ChatLog::wire).toList(),
            ended && page.size() == items.size() && items.size() < PAGE);
      }
      try {
        awaitArrival(arrived, seen, Duration.between(now, deadline));
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
        return new Read(List.of(), false);
      }
    }
  }

  /**
   * Waits up to {@code within} for an entry of the chat {@code arrived} counts, unless one arrived
   * since it counted {@code seen}. The log is read outside this wait, so a write that wakes it
   * never waits on a reader.
   */
  private void awaitArrival(AtomicLong arrived, long seen, Duration within)
      throws InterruptedException {
    synchronized (arrived) {
      if (arrived.get() == seen) {
        timing.patience().await(arrived, within);
      }
    }
  }

  /** The first of {@code items}, and as many after it as fit {@link #PAGE_CHARS}. */
  private static List<ChatStore.Item> page(List<ChatStore.Item> items) {
    var page = new ArrayList<ChatStore.Item>();
    var left = PAGE_CHARS;
    for (var item : items) {
      if (!page.isEmpty() && item.payload().length() > left) {
        break;
      }
      page.add(item);
      left -= item.payload().length();
    }
    return page;
  }

  /**
   * Sends {@code text} to the caller's chat {@code session}, under the id the caller's client made
   * for it ({@code clientId}, null for none): logged, then handed to the process that holds its
   * conversation, started when none does; held, and said to be, while a turn is open or the process
   * is ending. A send under an id the chat's log already holds, ended or not, is answered as that
   * one was, and nothing is logged, handed or started: the id is looked for under the chat's lock,
   * so of two sends of it at once one is logged. Its line is waited for once the lock is let go.
   *
   * @throws IllegalArgumentException for an id that is not a UUID in lower case
   * @throws ApiException {@code conflict} for other words under an id the chat took
   */
  public Sent send(String session, String text, String clientId) {
    Strings.requireNonBlank(text, "text");
    if (clientId != null) {
      requireClientId(clientId);
    }
    var chat = yours(session);
    ChatProcess process;
    Sent sent;
    synchronized (lock(session)) {
      var first =
          clientId == null
              ? Optional.<ChatStore.Item>empty()
              : store.byClientId(session, MESSAGE, clientId);
      if (first.isPresent()) {
        return again(first.get(), text, clientId);
      }
      if (ended(session)) {
        throw ChatAnswers.ended(chat, "message");
      }
      process = holder(store.find(session).orElseThrow());
      sent = process.send(text, clientId, ChatAnswers.ended(chat, "message"));
    }
    process.written();
    return sent;
  }

  /**
   * What a send of {@code text} under {@code clientId} is answered with, the chat having logged
   * {@code first} under it: what that send was.
   *
   * @throws ApiException {@code conflict} when {@code first} said other words
   */
  private static Sent again(ChatStore.Item first, String text, String clientId) {
    var said = ChatLog.fields(first);
    if (!text.equals(said.get("text"))) {
      throw new ApiException(
          ErrorCode.CONFLICT,
          "This chat already took a message with client_id " + clientId + ", in other words.",
          "Make a new client_id for each new message.");
    }
    return new Sent(first.seq(), Boolean.TRUE.equals(said.get("queued")));
  }

  /**
   * @throws IllegalArgumentException unless {@code clientId} is a UUID in lower case
   */
  private static void requireClientId(String clientId) {
    try {
      Ids.requireUuid(clientId);
    } catch (IllegalArgumentException malformed) {
      throw new IllegalArgumentException(
          "client_id is the id the client made for this message: a UUID in lower case.", malformed);
    }
  }

  private boolean ended(String session) {
    return store.find(session).map(ChatStore.Chat::ended).orElse(true);
  }

  /**
   * Ends the caller's chat {@code session}: it is marked ended, and its process, if one holds it,
   * ended; its log stays readable for {@link #RETENTION}, and its folder in the workspace goes once
   * its process is known gone, or now when none holds it nor may. It is marked under the chat's
   * lock, so a process starting for it is found and ended; the end is waited for outside it.
   */
  public void end(String session) {
    yours(session);
    ChatProcess process;
    synchronized (lock(session)) {
      store.ended(session, timing.clock().get());
      process = live.get(session);
      if (process == null) {
        store.find(session).filter(chat -> !chat.launched()).ifPresent(launch::forget);
      }
    }
    arrived(session);
    if (process != null) {
      process.end().endChat(timing.grace().afterInt());
    }
  }

  /**
   * Takes up what a sail before this one left: each process started for a chat that no process of
   * this host holds and that is not known gone is halted and proved gone, {@link #AT_ONCE} chats at
   * a time, and a turn it held cut, said so; one its workspace does not answer for is asked again
   * by the sweep, and before the chat's next start. It is safe at any time: a chat's process is
   * looked for under its lock. Returns how many turns it cut.
   */
  int reclaim() {
    var cut = new AtomicInteger();
    try (var each = Executors.newFixedThreadPool(AT_ONCE, Thread.ofVirtual().factory())) {
      for (var session : store.launched()) {
        each.execute(
            () -> {
              if (settled(session)) {
                cut.incrementAndGet();
              }
            });
      }
    }
    return cut.get();
  }

  /**
   * Delivers, on a thread of its own, which it returns, each chat's messages that a sail before
   * this one left waiting, by a process started as its opener, {@link #AT_ONCE} chats at a time, so
   * one that waits on its workspace holds up neither its caller nor most others.
   */
  public Thread deliverWaiting() {
    return Thread.ofVirtual()
        .name("sail-chat-deliver")
        .start(
            () -> {
              try (var each = Executors.newFixedThreadPool(AT_ONCE, Thread.ofVirtual().factory())) {
                for (var session : store.queued(MESSAGE)) {
                  each.execute(
                      () -> {
                        Optional<ChatProcess> resumed;
                        synchronized (lock(session)) {
                          resumed = resumeQueued(session);
                        }
                        resumed.ifPresent(ChatProcess::written);
                      });
                }
              }
            });
  }

  /** Erases the chats of workspace {@code workspace} of {@code project}, which was deleted. */
  public void forgetWorkspace(String project, String workspace) {
    store.eraseWorkspace(project, workspace);
  }

  /** Erases every chat of {@code project}, whose workspaces were destroyed. */
  public void forgetProject(String project) {
    store.eraseProject(project);
  }

  /**
   * One pass: erases the chats that ended more than {@link #RETENTION} ago, settles each process
   * left over, and holds each live one to its bounds, each on a thread of its own: one whose chat
   * was erased is ended, one that has not taken a line, or not stopped a turn Sail asked it to
   * stop, {@link ChatTiming#stopBound} after is ended, and one idle past its project's {@code
   * max_idle} is ended.
   */
  void sweep() {
    var now = timing.clock().get();
    store.expire(now.minus(RETENTION));
    reclaim();
    try (var each = Executors.newVirtualThreadPerTaskExecutor()) {
      for (var process : List.copyOf(live.values())) {
        each.execute(() -> holdToBounds(process, now));
      }
    }
  }

  private void holdToBounds(ChatProcess process, Instant now) {
    var over = process.overBound(now, timing.stopBound());
    if (store.find(process.session()).isEmpty()) {
      process.end().end(timing.grace().afterInt(), null);
    } else if (over != null) {
      process.end().end(timing.grace().afterInt(), over);
    } else if (process.endIfIdle(now)) {
      Thread.ofVirtual().name("sail-chat-idle-" + process.session()).start(process::awaitIdleEnd);
    }
  }

  /**
   * Ends every process: sail is stopping. The chats stay open, and resume on their next message.
   */
  @Override
  public void close() {
    closing = true;
    sweepPass.close();
    try (var ending = Executors.newVirtualThreadPerTaskExecutor()) {
      live.values()
          .forEach(
              process -> ending.execute(() -> process.end().end(timing.grace().result(), STOPPED)));
    }
  }

  /**
   * Under the chat's lock, halts the process started for chat {@code session} that no process of
   * this host holds, and once it is proved gone, cuts the turn it held; returns whether it cut one.
   */
  private boolean settled(String session) {
    synchronized (lock(session)) {
      var chat = store.find(session).orElse(null);
      if (chat == null || !chat.launched() || live.containsKey(session) || !launch.halted(chat)) {
        return false;
      }
      log(session).cut(RESTARTED);
      released(session);
      return chat.turnOpen();
    }
  }

  /**
   * The process that holds {@code chat}'s conversation, the one way a process is started for a
   * chat: this host's, else one started and read, a turn a process before it left open, proved gone
   * in the start, cut first, before the process starts, so nothing between its start and its
   * holding can fail. Called under the chat's lock.
   */
  private ChatProcess holder(ChatStore.Chat chat) {
    var session = chat.id();
    var held = live.get(session);
    if (held != null) {
      return held;
    }
    var log = log(session);
    var started =
        launch.start(
            chat,
            launched -> {
              if (launched) {
                log.cut(RESTARTED);
              }
              store.launched(session, launched);
            });
    var process =
        new ChatProcess(
            session,
            started.agent(),
            log,
            started.form(),
            started.wire(),
            started.handle(),
            timing,
            started.maxIdle(),
            ended -> gone(ended, started.withdraw()));
    live.put(session, process);
    process.read();
    return process;
  }

  /**
   * {@code ended}'s process is over: its login file withdrawn, the chat released when its exit is
   * known, and, unless sail is stopping, messages left waiting delivered by the next process, if it
   * took any, its line waited for once the chat's lock is let go; one that took none is not started
   * again for them, which is said.
   */
  private void gone(ChatProcess ended, Runnable withdraw) {
    Thread.ofVirtual().name("sail-chat-withdraw").start(withdraw);
    var session = ended.session();
    var resumed = Optional.<ChatProcess>empty();
    synchronized (lock(session)) {
      live.remove(session, ended);
      if (ended.end().known()) {
        released(session);
      }
      if (closing) {
        return;
      }
      if (ended.took()) {
        resumed = resumeQueued(session);
      } else if (!ended(session) && !store.unhanded(session, MESSAGE).isEmpty()) {
        log(session)
            .log(
                new ChatWire.Told(
                    ended.agent()
                        + "'s process ended before it took your message; it waits for your next"
                        + " one."));
      }
    }
    resumed.ifPresent(ChatProcess::written);
  }

  /**
   * Delivers chat {@code session}'s messages left waiting, when it is open and has any, by the
   * process that holds it ({@link #holder}), started for it as its opener when none does, admitted
   * as any start is: it is handed the oldest when no turn is open, the rest as each turn ends. One
   * that is refused now is said in the refusal's words, and its messages keep waiting. Returns the
   * process it handed them to, if any. Called under the chat's lock.
   */
  private Optional<ChatProcess> resumeQueued(String session) {
    var chat = store.find(session).filter(found -> !found.ended()).orElse(null);
    if (chat == null || store.unhanded(session, MESSAGE).isEmpty()) {
      return Optional.empty();
    }
    try {
      var process = launch.asOpener(chat, () -> holder(chat));
      process.resume();
      return Optional.of(process);
    } catch (ApiException | IllegalArgumentException refused) {
      log(session)
          .log(
              new ChatWire.Told(
                  refused.getMessage()
                      + " Your waiting message was not sent; it goes with your next one."));
      return Optional.empty();
    }
  }

  /** Chat {@code session}'s process is known gone: an ended chat's folder goes with it. */
  private void released(String session) {
    store.launched(session, false);
    store.find(session).filter(ChatStore.Chat::ended).ifPresent(launch::forget);
    arrived(session);
  }

  /**
   * The caller's chat {@code session}, which they may still enter the workspace of; refused as no
   * chat at all when there is none or it is another person's, so an id says nothing of a chat that
   * is not the caller's.
   */
  private ChatStore.Chat yours(String session) {
    try {
      Ids.requireUuid(session);
    } catch (IllegalArgumentException malformed) {
      throw new IllegalArgumentException(
          "'" + session + "' is not a chat's id: use the session its open answered.", malformed);
    }
    return store
        .find(session)
        .filter(launch::opens)
        .orElseThrow(
            () ->
                new ApiException(
                    ErrorCode.NOT_FOUND, "There is no chat " + session + " of yours here."));
  }

  private ChatLog log(String session) {
    return new ChatLog(store, session, timing, () -> arrived(session));
  }

  private Object lock(String session) {
    return locks.computeIfAbsent(session, id -> new Object());
  }

  private AtomicLong arrivals(String session) {
    return arrivals.computeIfAbsent(session, id -> new AtomicLong());
  }

  private void arrived(String session) {
    var arrived = arrivals(session);
    synchronized (arrived) {
      arrived.incrementAndGet();
      arrived.notifyAll();
    }
  }
}
