/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.store.ChatStore;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicLong;
import java.util.stream.IntStream;

/**
 * One chat's log, as its host writes it: each entry, an agent's {@link ChatItem} or Sail's own
 * ({@link ChatWire.Own}), appended in order and its chat's waiting readers woken; the text of one
 * block gathered for a {@link LiveMembers#DELTA_WINDOW} into one entry; and what a turn left open
 * read back from the log ({@link #open}), so a turn's end and a cut turn close exactly that,
 * whether its process is still here or a restart took it. A turn opens with an item, in the write
 * that marks it open ({@link #opens}), and its end and a cut are each logged whole or not at all,
 * with the turn closed in the same write: whether a turn is open is what the items alone say, and a
 * crash never logs an end twice.
 */
final class ChatLog {

  /** What closes a tool row whose result no line carried: one too long to read, or none. */
  static final String UNREAD = "Sail did not read what this call gave back.";

  private static final String TOOL = ChatWire.kind(ChatItem.Tool.class);
  private static final String DONE = ChatWire.kind(ChatItem.ToolDone.class);
  private static final String WITHDRAWN = ChatWire.kind(ChatItem.Withdrawn.class);
  private static final String TURN_ENDED = ChatWire.kind(ChatItem.TurnEnded.class);
  static final String MESSAGE = ChatWire.kind(ChatWire.Message.class);
  private static final String ANSWERED = ChatWire.kind(ChatWire.Answered.class);
  private static final String PERMISSION = ChatWire.kind(ChatItem.Permission.class);
  private static final String QUESTION = ChatWire.kind(ChatItem.Question.class);
  private static final String PLAN = ChatWire.kind(ChatItem.Plan.class);
  private static final String MODELS = ChatWire.kind(ChatItem.Models.class);
  private static final String MODEL_CHANGED = ChatWire.kind(ChatItem.ModelChanged.class);

  private final ModelsAsked modelsAsked = new ModelsAsked();

  /** The kinds a request is asked as: every {@link ChatItem.Request}. */
  private static final List<String> ASKED = List.of(PERMISSION, QUESTION, PLAN);

  /** The kinds that ask or close a request: these and the person's answer and its withdrawal. */
  private static final List<String> REQUEST =
      List.of(PERMISSION, QUESTION, PLAN, ANSWERED, WITHDRAWN);

  /** The kinds that open or close a row or a request. */
  private static final List<String> OPENING =
      List.of(TOOL, DONE, PERMISSION, QUESTION, PLAN, ANSWERED, WITHDRAWN);

  /**
   * What a chat's open turn left open, as its log says since the turn before it ended: the tool
   * rows with no result ({@code rows}, a row's id to the subagent it is under) and the requests
   * neither the person answered nor the harness withdrew ({@code requests}, each to when it was
   * logged): a request answered is never also withdrawn.
   */
  record Open(Map<String, String> rows, Map<String, Instant> requests) {}

  /**
   * Observes a chat log's turn lifecycle and streamed text fragments. Every method runs under this
   * log's monitor ({@code opened} and {@code closed} inside the log's write transaction) and must
   * never block, take a thread-turn lock or call back into {@link ChatHost}.
   */
  interface Tap {

    Tap NONE =
        new Tap() {
          @Override
          public void said(String session, ChatItem.Text fragment) {}

          @Override
          public void opened(String session, long item) {}

          @Override
          public void ending(String session) {}

          @Override
          public void closed(String session, long item, ChatItem.TurnEnded ended) {}

          @Override
          public boolean hears(String session, Record entry) {
            return false;
          }

          @Override
          public void told(String session, Record entry, long item) {}
        };

    void said(String session, ChatItem.Text fragment);

    void opened(String session, long item);

    /**
     * The open turn is about to end or be cut, said before the write that does it begins: what a
     * tap still holds of the turn's words goes out now, while no transaction is held.
     */
    void ending(String session);

    void closed(String session, long item, ChatItem.TurnEnded ended);

    /**
     * Whether {@code entry}, about to be appended to {@code session}'s log, is one this tap makes
     * something of in the write that logs it: then the two are one write.
     */
    boolean hears(String session, Record entry);

    /** {@code entry} was appended to {@code session}'s log at {@code item}. */
    void told(String session, Record entry, long item);
  }

  private final ChatStore store;
  private final String session;
  private final ChatTiming timing;
  private final Runnable arrived;
  private final Tap tap;
  private final Gathering<ChatItem.Text> gathered;

  /** Chat {@code session}'s log in {@code store}; {@code arrived} wakes a reader waiting. */
  ChatLog(ChatStore store, String session, ChatTiming timing, Runnable arrived) {
    this(store, session, timing, arrived, Tap.NONE);
  }

  /**
   * Chat {@code session}'s log in {@code store}; {@code arrived} wakes a reader waiting and {@code
   * tap} observes text fragments and turn open/close writes.
   */
  ChatLog(ChatStore store, String session, ChatTiming timing, Runnable arrived, Tap tap) {
    this.store = Objects.requireNonNull(store, "store");
    this.session = Objects.requireNonNull(session, "session");
    this.timing = Objects.requireNonNull(timing, "timing");
    this.arrived = Objects.requireNonNull(arrived, "arrived");
    this.tap = Objects.requireNonNull(tap, "tap");
    this.gathered =
        new Gathering<>(
            this,
            "sail-chat-text-" + session,
            timing.clock(),
            timing.delay(),
            ChatLog::joinText,
            this::append);
  }

  /** {@code item} as a reader is given it: its seq, when, its type and its fields. */
  static Map<String, Object> wire(ChatStore.Item item) {
    var wire = new LinkedHashMap<String, Object>();
    wire.put("seq", item.seq());
    wire.put("at", DateTimeUtils.format(item.at()));
    wire.put(ChatWire.TYPE, item.kind());
    wire.putAll(fields(item));
    return wire;
  }

  /** The first of {@code items}, and as many after it as fit {@link ChatHost#PAGE_CHARS}. */
  static List<ChatStore.Item> page(List<ChatStore.Item> items) {
    var page = new ArrayList<ChatStore.Item>();
    var left = ChatHost.PAGE_CHARS;
    for (var item : items) {
      if (!page.isEmpty() && item.payload().length() > left) {
        break;
      }
      page.add(item);
      left -= item.payload().length();
    }
    return page;
  }

  /** What {@code item} says, read within the bound every item is logged within. */
  static Map<String, Object> fields(ChatStore.Item item) {
    return YamlUtil.parseJsonLine(item.payload(), ChatStore.MAX_PAYLOAD_CHARS);
  }

  /**
   * Logs {@code entry}, the text of one block gathered for a {@link LiveMembers#DELTA_WINDOW}
   * first; returns the number it was logged as, 0 for text still being gathered and for the models
   * its harness lists again unchanged, which it says at every start of its process and the log says
   * once.
   */
  synchronized long log(Record entry) {
    if (entry instanceof ChatItem.Models models && lists(models)) {
      return 0;
    }
    modelsAsked.heard(entry);
    if (entry instanceof ChatItem.Text text) {
      tap.said(session, text);
      gathered.take(text);
      return 0;
    }
    flush();
    return append(entry);
  }

  /** Logs the text being gathered, if any, now. */
  synchronized void flush() {
    gathered.flush();
  }

  private static Optional<ChatItem.Text> joinText(ChatItem.Text pending, ChatItem.Text next) {
    if (next.newParagraph() || !Objects.equals(next.under(), pending.under())) {
      return Optional.empty();
    }
    return Optional.of(
        new ChatItem.Text(
            pending.under(),
            pending.text() + next.text(),
            pending.newParagraph(),
            pending.clipped() || next.clipped()));
  }

  /**
   * Appends {@code entry} and tells the tap of it. An entry the tap hears ({@link Tap#hears}: a
   * request of a thread's conversation, its withdrawal, its answer) is logged and told in one
   * write, so what the chat's log says of a request and what its thread shows of the ask are kept,
   * or undone, together; any other is appended as with no tap at all.
   */
  private long append(Record entry) {
    var seq = new AtomicLong();
    Runnable write =
        () -> {
          seq.set(
              store.append(
                  session,
                  ChatWire.kind(entry.getClass()),
                  YamlUtil.dumpJson(ChatWire.fields(entry)),
                  timing.clock().get()));
          arrived.run();
          tap.told(session, entry, seq.get());
        };
    if (tap.hears(session, entry)) {
      store.together(write);
    } else {
      write.run();
    }
    return seq.get();
  }

  /**
   * The harness named its conversation, or its mode, or both; either null when it did not. A
   * conversation is kept only when a resume may name it.
   */
  void said(String conversation, String mode) {
    store.said(
        session,
        conversation != null && Harness.isSafeSessionId(conversation) ? conversation : null,
        mode);
  }

  /**
   * The names of the models the chat's harness last listed for it, none when it listed none: the
   * only ones a person's choice is taken from.
   */
  List<String> models() {
    return store
        .last(session, MODELS)
        .map(listed -> fields(listed).get("models"))
        .map(List.class::cast)
        .orElse(List.of())
        .stream()
        .map(model -> (String) ((Map<?, ?>) model).get("name"))
        .toList();
  }

  /**
   * The process this log is of ended: the model asked of it last that it neither took nor refused
   * is the chat's, said so, as one asked of no process is.
   */
  synchronized void processEnded() {
    modelsAsked.unanswered().ifPresent(model -> log(new ChatItem.ModelChanged(model)));
  }

  /** Whether {@code models} is what the chat's harness last listed for it. */
  private boolean lists(ChatItem.Models models) {
    return store
        .last(session, MODELS)
        .filter(listed -> listed.payload().equals(YamlUtil.dumpJson(ChatWire.fields(models))))
        .isPresent();
  }

  /**
   * The model the chat is on by its person's choice, which its next process starts on: the one it
   * was opened on or its harness last took, or null while no one chose.
   */
  String model() {
    return store
        .last(session, MODEL_CHANGED)
        .map(changed -> (String) fields(changed).get("model"))
        .orElse(null);
  }

  /**
   * Logs {@code start}, the item a turn opens with (a message handed at once, a message handed
   * after it waited, or the agent beginning one itself), with the turn marked open in the same
   * write, the text being gathered first; returns the number it was logged as.
   */
  synchronized long opens(Record start) {
    flush();
    var seq = new AtomicLong();
    store.together(
        () -> {
          seq.set(append(start));
          store.turn(session, true);
          tap.opened(session, seq.get());
        });
    return seq.get();
  }

  /**
   * The person's message logged at {@code seq} went to the harness: one not recorded so is handed
   * again.
   */
  void handed(long seq) {
    store.handed(session, seq);
  }

  /**
   * What the send of {@code text} carrying {@code attachments} under {@code clientId} was answered,
   * when the log holds a message the client sent under that id: its seq and whether it was queued;
   * none when it holds none.
   *
   * @throws ApiException {@code otherWords} when that message said other words or carried other
   *     attachments
   */
  Optional<ChatHost.Sent> sent(
      String clientId, String text, List<String> attachments, ApiException otherWords) {
    return store
        .byClientId(session, MESSAGE, clientId)
        .map(
            first -> {
              var said = fields(first);
              if (!text.equals(said.get("text"))
                  || !attachments.equals(ChatWire.Message.attachments(said))) {
                throw otherWords;
              }
              return new ChatHost.Sent(first.seq(), Boolean.TRUE.equals(said.get("queued")));
            });
  }

  /**
   * What a send under {@code clientId} (null for none) meets first: the answer the chat gave that
   * id already, none for a new message. {@link ChatHost#send} asks it with no lock held before the
   * workspace is asked what is attached, which may take as long as the workspace has to answer, and
   * again under the chat's lock once it said.
   *
   * @throws ApiException {@code ended} for a new message to a chat that ended; as {@link #sent} for
   *     other words or attachments under the id
   */
  Optional<ChatHost.Sent> taken(
      String clientId, String text, List<String> attachments, ApiException ended) {
    var first =
        clientId == null
            ? Optional.<ChatHost.Sent>empty()
            : sent(clientId, text, attachments, ChatAnswers.taken(clientId));
    if (first.isEmpty() && store.find(session).map(ChatStore.Chat::ended).orElse(true)) {
      throw ended;
    }
    return first;
  }

  /**
   * The person's messages not yet handed to the harness, oldest first, past {@code handing}, the
   * one being handed now (0 for none), which its taking marks handed.
   */
  List<ChatStore.Item> unhanded(long handing) {
    return store.unhanded(session, MESSAGE).stream()
        .filter(message -> message.seq() > handing)
        .toList();
  }

  /**
   * What chat {@code session}'s open turn left open, read from its log in {@code store} since the
   * last turn ended: the one read a turn's end, a cut and the sessions listing all make.
   */
  static Open open(ChatStore store, String session) {
    var rows = new LinkedHashMap<String, String>();
    var requests = new LinkedHashMap<String, Instant>();
    for (var item : store.since(session, TURN_ENDED, OPENING)) {
      var fields = fields(item);
      var id = (String) fields.get("id");
      if (item.kind().equals(TOOL)) {
        rows.put(id, (String) fields.get("under"));
      } else if (item.kind().equals(DONE)) {
        rows.remove(id);
      } else if (item.kind().equals(WITHDRAWN)) {
        requests.remove(id);
      } else if (item.kind().equals(ANSWERED)) {
        requests.remove((String) fields.get("request"));
      } else {
        requests.put(id, item.at());
      }
    }
    return new Open(rows, requests);
  }

  /**
   * What the log says of the request {@code id} last asked: its asking, the person's answer and its
   * withdrawal, as logged, oldest first; none when the agent never asked it here. A harness's
   * request ids may restart with its process, so an earlier request asked by the same id says
   * nothing of this one.
   */
  List<ChatStore.Item> about(String id) {
    var named = store.naming(session, id, REQUEST);
    var asked = IntStream.range(0, named.size()).filter(i -> asks(named.get(i))).max().orElse(0);
    return named.subList(asked, named.size());
  }

  /** Whether {@code item}, of {@link #about}, is the asking of its request. */
  static boolean asks(ChatStore.Item item) {
    return ASKED.contains(item.kind());
  }

  /** Whether {@code item}, of {@link #about}, is the person's answer to its request. */
  static boolean answers(ChatStore.Item item) {
    return item.kind().equals(ANSWERED);
  }

  /**
   * Logs the end of the open turn, {@code ended}, after closing what it left open: each tool row
   * with no result as unread, and each request the harness neither had answered nor withdrew,
   * withdrawn, since nothing can answer it once its turn is over.
   */
  synchronized void turnEnded(ChatItem.TurnEnded ended) {
    flush();
    tap.ending(session);
    store.together(
        () -> {
          closeOpen();
          var seq = append(ended);
          store.turn(session, false);
          tap.closed(session, seq, ended);
        });
  }

  /**
   * Cuts the open turn, whose process is gone, once: Sail says {@code why} (none when null), each
   * row with no result is closed as unread, each request withdrawn, since it died with the process,
   * and the turn ends interrupted. A turn already closed is left as it is.
   */
  synchronized void cut(String why) {
    flush();
    tap.ending(session);
    store.together(
        () -> {
          if (!store.find(session).map(ChatStore.Chat::turnOpen).orElse(false)) {
            return;
          }
          if (why != null) {
            append(new ChatWire.Told(why));
          }
          closeOpen();
          var seq = append(new ChatItem.Interrupted());
          store.turn(session, false);
          tap.closed(session, seq, null);
        });
  }

  private void closeOpen() {
    var open = open(store, session);
    open.rows()
        .forEach((id, under) -> append(new ChatItem.ToolDone(under, id, UNREAD, false, false)));
    open.requests().keySet().forEach(id -> append(new ChatItem.Withdrawn(id)));
  }
}
