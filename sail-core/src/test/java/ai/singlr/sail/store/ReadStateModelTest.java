/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.Set;
import java.util.TreeMap;
import java.util.stream.LongStream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * The read state of the stores, held to a model that cannot be wrong: one bit a person and a
 * message, "read". A bit is set by reading a thread up to a seq, by posting (which reads the thread
 * for its author), by reading a channel up to a position one of the person's devices had seen
 * (every message they see that was told by then, and none told after: a device may send its read
 * late, again, or after another device read further) and by joining a channel (what its
 * channel-visible threads hold then). Who sees a thread is who is a member of its channel and, when
 * it is restricted, takes part in it. Nothing clears a bit.
 *
 * <p>Random sequences of every call that touches the state are run against both, and after every
 * call, for every person and every thread they see, the store's {@code last_read_seq} is the
 * model's (the bits set from 1 up, which is all of them: every way of setting one sets those below
 * it), and each channel's {@code unread} is whether one of its threads holds an unset bit. A
 * failure names its seed and prints the calls made, so the sequence runs again as it was ({@code
 * -Dsail.read-state.seed=<seed>}); nothing here reads a clock.
 */
class ReadStateModelTest {

  private static final int PEOPLE = 3;
  private static final int CALLS = 18;
  private static final int DEVICES = 2;
  private static final List<String> AGENTS = List.of("claude-code", "codex");
  private static final List<Long> PINNED = LongStream.rangeClosed(1, 1_000).boxed().toList();
  private static final List<List<Integer>> ARRIVALS =
      List.of(
          List.of(0, 1, 2),
          List.of(0, 2, 1),
          List.of(1, 0, 2),
          List.of(1, 2, 0),
          List.of(2, 0, 1),
          List.of(2, 1, 0));

  /** What a device holds of a thread's read mark: the mark, and the cursor it was true at. */
  private record Held(long at, long mark) {

    Held taking(Held answer) {
      return answer.at() >= at ? answer : this;
    }
  }

  private Sqlite db;
  private FdeStore fdes;
  private ProjectStore projects;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages threadMessages;
  private ThreadAgents threadAgents;
  private int world;
  private StreamLog log;

  /** What the stores told of messages and reads; an inbox's own events are InboxStoreTest's. */
  private final List<StreamLog.Event> heard = new ArrayList<>();

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    fdes = new FdeStore(db);
    projects = new ProjectStore(db);
    log =
        new StreamLog(
            db,
            (event, audience) -> {
              if (!event.type().wire().startsWith("inbox.")) {
                heard.add(event);
              }
            });
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    threadMessages = new ThreadMessages(db, log);
    threadAgents = new ThreadAgents(db, log);
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void theStoreAgreesWithTheModelAfterEveryCallOfEveryPinnedSequence() {
    PINNED.forEach(this::run);
  }

  @Test
  void theStoreAgreesWithTheModelOnASequenceNoOneHasSeen() {
    var seed = Long.getLong("sail.read-state.seed", new SecureRandom().nextLong());
    System.out.println("  [read-state] the random sequence's seed is " + seed);
    for (var round = 0; round < 100; round++) {
      run(seed + round);
    }
  }

  /**
   * The defect a single mark had: bob has read none of a thread of two messages, posts in another
   * thread, and the first message became read because the mark that bounds the unread check moved
   * past it.
   */
  @Test
  void postingElsewhereReadsNothingOfAThreadNobodyOpened() {
    var at = new World(new ArrayList<>());
    var ada = at.people.get(0);
    var bob = at.people.get(1);
    at.addMember(ada, bob);
    var quiet = at.createThread(ada, ThreadStore.Visibility.CHANNEL);
    at.post(ada, quiet);
    var other = at.createThread(ada, ThreadStore.Visibility.CHANNEL);
    at.post(bob, other);
    at.check("bob posted elsewhere");

    assertEquals(0L, at.seen(bob, quiet).lastReadSeq());
  }

  private void run(long seed) {
    var said = new ArrayList<String>();
    var random = new Random(seed);
    var at = new World(said);
    try {
      for (var call = 0; call < CALLS; call++) {
        at.call(random);
        at.check("call " + call);
      }
    } catch (AssertionError | RuntimeException e) {
      throw new AssertionError(
          "seed " + seed + " after:\n  " + String.join("\n  ", said) + "\n" + e.getMessage(), e);
    }
  }

  /** One channel of a few people and its threads, in the store and in the model. */
  private final class World {
    private final List<String> said;
    private final List<String> people = new ArrayList<>();
    private final String channel;
    private final String creator;
    private final Set<String> members = new HashSet<>();
    private final List<String> order = new ArrayList<>();
    private final Map<String, Boolean> restricted = new HashMap<>();
    private final Map<String, String> owners = new HashMap<>();
    private final Map<String, Set<String>> participants = new HashMap<>();
    private final Map<String, String> agents = new HashMap<>();
    private final Map<String, ThreadAgents.Direct> directs = new HashMap<>();
    private final Map<String, Long> lengths = new HashMap<>();
    private final Map<String, Map<String, Long>> read = new HashMap<>();
    private final Map<String, List<Long>> events = new HashMap<>();
    private final Map<String, Map<String, Long>> since = new HashMap<>();
    private final Map<String, Long> marks = new HashMap<>();
    private final Map<String, long[]> sawUpTo = new HashMap<>();
    private int names;

    World(List<String> said) {
      this.said = said;
      var number = world++;
      for (var person = 0; person < PEOPLE; person++) {
        var id = fdes.add("p" + number + "x" + person, null, null, "member").id();
        people.add(id);
        read.put(id, new HashMap<>());
      }
      creator = people.getFirst();
      var channelName = "w" + number;
      Acting.as(
          "ada",
          () ->
              projects.upsert(
                  TestDefinitions.yaml(
                      "name: "
                          + channelName
                          + "\nagent:\n  type: claude-code\n  install: [claude-code, codex]\n")));
      channel = channels.createChannel(creator, "c", channelName).value().id();
      EnvironmentStoreTest.link(db, channel, channelName);
      members.add(creator);
      marks.put(creator, log.position());
    }

    void call(Random random) {
      var actor = pick(random, people.stream().filter(members::contains).toList());
      var visible = order.stream().filter(thread -> sees(actor, thread)).toList();
      switch (random.nextInt(visible.isEmpty() ? 3 : 15)) {
        case 0 ->
            createThread(
                actor,
                random.nextBoolean()
                    ? ThreadStore.Visibility.RESTRICTED
                    : ThreadStore.Visibility.CHANNEL);
        case 1 -> {
          var outside = people.stream().filter(person -> !members.contains(person)).toList();
          if (!outside.isEmpty()) {
            addMember(actor, pick(random, outside));
          }
        }
        case 2 -> {
          var target = actor.equals(creator) ? pick(random, List.copyOf(members)) : actor;
          if (members.size() > 1) {
            removeMember(actor, target);
          }
        }
        case 3, 4 -> post(actor, pick(random, visible), List.of());
        case 5, 6 -> {
          var thread = pick(random, visible);
          readThread(actor, thread, 1 + random.nextLong(lengths.get(thread)));
        }
        case 7 -> {
          var device = sawUpTo.computeIfAbsent(actor, none -> new long[DEVICES]);
          var which = random.nextInt(DEVICES);
          var how = random.nextInt(3);
          if (how < 2) {
            device[which] = log.position();
          }
          if (how == 1) {
            readChannelNow(actor);
          } else if (how == 2 && device[which] > 0) {
            readChannel(actor, device[which]);
          }
        }
        case 8 -> {
          var thread = pick(random, visible);
          var absent = members.stream().filter(m -> !participants.get(thread).contains(m)).toList();
          if (!absent.isEmpty()) {
            addParticipant(actor, thread, pick(random, absent));
          }
        }
        case 9 -> {
          var thread = pick(random, visible);
          var others =
              participants.get(thread).stream()
                  .filter(person -> !person.equals(owners.get(thread)))
                  .toList();
          if (!others.isEmpty()) {
            removeParticipant(actor, thread, pick(random, others));
          }
        }
        case 10 -> post(actor, pick(random, visible), List.of(pick(random, List.copyOf(members))));
        case 11 -> {
          var thread = pick(random, visible);
          var agent = agents.get(thread) != null ? agents.get(thread) : pick(random, AGENTS);
          post(actor, thread, List.of(agent));
          if (mayAdd(actor, thread, agent)) {
            agents.putIfAbsent(thread, agent);
          }
        }
        case 12 -> {
          var thread = pick(random, visible);
          if (agents.get(thread) == null) {
            addAgent(actor, thread, pick(random, AGENTS));
          }
        }
        case 13 -> {
          var owned = visible.stream().filter(t -> actor.equals(owners.get(t))).toList();
          if (!owned.isEmpty()) {
            var thread = pick(random, owned);
            if (agents.get(thread) != null) {
              removeAgent(actor, thread, agents.get(thread));
            }
          }
        }
        default -> {
          var owned = visible.stream().filter(t -> actor.equals(owners.get(t))).toList();
          if (!owned.isEmpty()) {
            setDirect(
                actor,
                pick(random, owned),
                random.nextBoolean()
                    ? ThreadAgents.Direct.OWNER
                    : ThreadAgents.Direct.PARTICIPANTS);
          }
        }
      }
    }

    String createThread(String actor, ThreadStore.Visibility visibility) {
      var mentions = names % 4 == 0 ? List.of(AGENTS.get(names % 8 / 4)) : List.<String>of();
      said.add(name(actor) + " starts a " + visibility.wire() + " thread mentioning " + mentions);
      var clientId = "t" + names++;
      var started =
          channels.flagged(
              actor,
              () ->
                  threads.createThread(actor, channel, clientId, "", "first", visibility, mentions),
              made -> made.value().id());
      assertEquals(channel, started.channelId());
      assertAnswered(actor, started.unread());
      var thread = started.answer().value().id();
      mentions.forEach(agent -> agents.put(thread, agent));
      order.add(thread);
      restricted.put(thread, visibility == ThreadStore.Visibility.RESTRICTED);
      owners.put(thread, actor);
      participants.put(thread, new HashSet<>(Set.of(actor)));
      directs.put(thread, ThreadAgents.Direct.OWNER);
      lengths.put(thread, 1L);
      read.get(actor).put(thread, 1L);
      events.put(thread, new ArrayList<>(List.of(started.answer().value().activity())));
      since.put(thread, new HashMap<>(Map.of(actor, started.answer().value().activity() - 1L)));
      return thread;
    }

    void post(String actor, String thread) {
      post(actor, thread, List.of());
    }

    void post(String actor, String thread, List<String> mentions) {
      said.add(name(actor) + " posts in thread " + order.indexOf(thread) + " mentions " + mentions);
      var hadMoreToRead = read.get(actor).getOrDefault(thread, 0L) < lengths.get(thread);
      var heardBefore = heard.size();
      var clientId = "m" + names++;
      var posted =
          channels.flagged(
              actor,
              () ->
                  threadMessages.postMessage(
                      actor, thread, clientId, "more", ThreadMessages.ReplyWhen.NOW, mentions),
              made -> made.value().threadId());
      assertEquals(channel, posted.channelId());
      assertAnswered(actor, posted.unread());
      lengths.merge(thread, 1L, Long::sum);
      read.get(actor).put(thread, lengths.get(thread));
      events.get(thread).add(posted.answer().value().event());
      var sent = heard.subList(heardBefore, heard.size());
      assertEquals(
          sent.getFirst().seq(),
          posted.answer().value().event(),
          "the message answers the cursor of its own message.added");
      assertEquals(
          hadMoreToRead ? 1L : 0L,
          sent.stream().filter(e -> e.type() == StreamLog.EventType.THREAD_READ).count(),
          name(actor) + "'s other devices are told the post read the thread only when it did");
    }

    void addAgent(String actor, String thread, String agent) {
      said.add(name(actor) + " adds agent " + agent + " to thread " + order.indexOf(thread));
      if (mayAdd(actor, thread, agent)) {
        threadAgents.addAgent(actor, thread, agent);
        agents.put(thread, agent);
      } else {
        assertThrows(
            MessagingRefusedException.class, () -> threadAgents.addAgent(actor, thread, agent));
      }
    }

    /** Only someone who would direct the agent puts it in the thread. */
    private boolean mayAdd(String actor, String thread, String agent) {
      var owner = owners.get(thread);
      return sees(owner, thread)
          && (actor.equals(owner)
              || (!"codex".equals(agent)
                  && directs.get(thread) == ThreadAgents.Direct.PARTICIPANTS));
    }

    void removeAgent(String actor, String thread, String agent) {
      said.add(name(actor) + " removes agent " + agent + " from thread " + order.indexOf(thread));
      threadAgents.removeAgent(actor, thread, agent);
      agents.remove(thread);
    }

    void setDirect(String actor, String thread, ThreadAgents.Direct direct) {
      said.add(
          name(actor) + " sets direct " + direct.wire() + " on thread " + order.indexOf(thread));
      threadAgents.setDirect(actor, thread, direct);
      directs.put(thread, direct);
    }

    void readThread(String actor, String thread, long seq) {
      said.add(name(actor) + " reads thread " + order.indexOf(thread) + " to " + seq);
      assertAnswered(actor, channels.readThread(actor, thread, seq).value().channelUnread());
      read.get(actor).merge(thread, seq, Math::max);
    }

    /**
     * Reads the channel up to where the stream stands, between two reads of a page of each thread
     * the actor sees, and holds a device that keeps, for a thread, the answer of the newest {@code
     * Seq} to showing the thread read whatever order the three answers reach it in: a page read at
     * or after the channel's read carries a mark that counts it, and one read before it is the
     * older answer.
     */
    void readChannelNow(String actor) {
      var sees = order.stream().filter(thread -> sees(actor, thread)).toList();
      var before = pages(actor, sees);
      var readAt = readChannel(actor, log.position());
      var after = pages(actor, sees);
      for (var thread : sees) {
        var answers =
            List.of(before.get(thread), new Held(readAt, lengths.get(thread)), after.get(thread));
        for (var arrival : ARRIVALS) {
          var held = new Held(0L, 0L);
          for (var index : arrival) {
            held = held.taking(answers.get(index));
          }
          assertEquals(
              lengths.get(thread),
              held.mark(),
              name(actor)
                  + " holds thread "
                  + order.indexOf(thread)
                  + " read after a page, the channel's read and a page arrive as "
                  + arrival);
        }
      }
    }

    /**
     * Reads the channel up to {@code upTo}, a position one of the actor's devices had seen, however
     * long ago and whatever another device has read since: every message they see that was told at
     * or before it is read, a restricted thread's only when they took part in it by then, and
     * nothing told after it. Answers the {@code Seq} of the read.
     */
    long readChannel(String actor, long upTo) {
      said.add(name(actor) + " reads the channel up to " + upTo + " of " + log.position());
      var markBefore = marks.get(actor);
      var written = upTo > markBefore && unreadInModel(actor);
      var heardBefore = heard.size();
      var answer = channels.readChannel(actor, channel, upTo);
      if (written) {
        marks.put(actor, upTo);
      }
      for (var thread : order) {
        if (sees(actor, thread)
            && (!restricted.get(thread) || since.get(thread).get(actor) <= upTo)) {
          var told = events.get(thread).stream().filter(event -> event <= upTo).count();
          read.get(actor).merge(thread, told, Math::max);
        }
      }
      assertAnswered(actor, answer.value().channel().unread());
      assertEquals(
          Math.max(markBefore, upTo),
          answer.value().upTo(),
          "how far the channel is read, answered to " + name(actor));
      assertEquals(
          written ? 1 : 0,
          heard.subList(heardBefore, heard.size()).stream()
              .filter(e -> e.type() == StreamLog.EventType.CHANNEL_CHANGED)
              .count(),
          "a read that reads nothing tells no one, and one that does tells the other devices once");
      return answer.seq();
    }

    private Map<String, Held> pages(String person, List<String> seen) {
      var pages = new HashMap<String, Held>();
      for (var thread : seen) {
        var page = threadMessages.messages(person, thread, null, 1);
        pages.put(thread, new Held(page.seq(), page.value().lastReadSeq()));
      }
      return pages;
    }

    void addMember(String actor, String target) {
      said.add(name(actor) + " adds " + name(target) + " to the channel");
      channels.addMember(actor, channel, target);
      members.add(target);
      marks.put(target, log.position());
      order.stream()
          .filter(thread -> !restricted.get(thread))
          .forEach(thread -> read.get(target).put(thread, lengths.get(thread)));
    }

    void removeMember(String actor, String target) {
      said.add(name(actor) + " removes " + name(target) + " from the channel");
      channels.removeMember(actor, channel, target);
      members.remove(target);
      participants.values().forEach(taking -> taking.remove(target));
      since.values().forEach(began -> began.remove(target));
    }

    void addParticipant(String actor, String thread, String target) {
      said.add(name(actor) + " adds " + name(target) + " to thread " + order.indexOf(thread));
      var added = threads.addParticipant(actor, thread, target);
      participants.get(thread).add(target);
      since.get(thread).put(target, added.value().activity());
    }

    void removeParticipant(String actor, String thread, String target) {
      said.add(name(actor) + " takes " + name(target) + " out of thread " + order.indexOf(thread));
      threads.removeParticipant(actor, thread, target);
      participants.get(thread).remove(target);
      since.get(thread).remove(target);
    }

    /**
     * The {@code channel.unread} each {@code thread.read} and {@code thread.removed} the call just
     * made sent carried, against a fresh read of that person's channels; what its answer carried
     * was held to the same as it was answered.
     */
    @SuppressWarnings("unchecked")
    private void checkCarried(String when) {
      for (var event : heard) {
        if (event.type() == StreamLog.EventType.CHANNEL_CHANGED) {
          var told = (Map<String, Object>) YamlUtil.parseMap(event.payload()).get("object");
          assertEquals(
              Map.of(
                  "unread", unreadNow(event.personId()), "read_up_to", marks.get(event.personId())),
              Map.of(
                  "unread", told.get("unread"),
                  "read_up_to", ((Number) told.get("read_up_to")).longValue()),
              when + ": the channel.changed sent to " + name(event.personId()));
        }
        if (event.type() != StreamLog.EventType.THREAD_READ
            && event.type() != StreamLog.EventType.THREAD_REMOVED) {
          continue;
        }
        var thread = (Map<String, Object>) YamlUtil.parseMap(event.payload()).get("object");
        if (event.type() == StreamLog.EventType.THREAD_READ) {
          assertEquals(
              read.get(event.personId()).get(event.threadId()),
              ((Number) thread.get("last_read_seq")).longValue(),
              when + ": the mark in the thread.read sent to " + name(event.personId()));
        }
        assertEquals(
            Map.of("id", channel, "unread", unreadNow(event.personId())),
            thread.get("channel"),
            when + ": the " + event.type().wire() + " sent to " + name(event.personId()));
      }
      heard.clear();
    }

    private boolean unreadInModel(String person) {
      return order.stream()
          .anyMatch(
              thread ->
                  sees(person, thread)
                      && read.get(person).getOrDefault(thread, 0L) < lengths.get(thread));
    }

    private void assertAnswered(String person, boolean unread) {
      assertEquals(unreadNow(person), unread, "the channel's flag answered to " + name(person));
    }

    private boolean unreadNow(String person) {
      return channels.me(person).value().channels().getFirst().unread();
    }

    /** What every member is told of the channel and its threads, against the model. */
    void check(String when) {
      checkCarried(when);
      for (var person : people) {
        if (!members.contains(person)) {
          continue;
        }
        var expected = new TreeMap<String, Long>();
        order.stream()
            .filter(thread -> sees(person, thread))
            .forEach(thread -> expected.put(thread, read.get(person).getOrDefault(thread, 0L)));
        var told = new TreeMap<String, Long>();
        threads
            .threads(person, channel, null, 100)
            .value()
            .threads()
            .forEach(thread -> told.put(thread.id(), thread.lastReadSeq()));
        assertEquals(expected, told, when + ": what " + name(person) + " has read of each thread");
        var toldByPage = new TreeMap<String, Long>();
        expected
            .keySet()
            .forEach(
                thread ->
                    toldByPage.put(
                        thread,
                        threadMessages.messages(person, thread, null, 1).value().lastReadSeq()));
        assertEquals(
            expected,
            toldByPage,
            when + ": what a page of each thread says " + name(person) + " read");
        var unreadCount =
            expected.entrySet().stream()
                .filter(thread -> thread.getValue() < lengths.get(thread.getKey()))
                .count();
        var me = channels.me(person).value();
        assertEquals(
            unreadCount > 0,
            me.channels().getFirst().unread(),
            when + ": whether the channel is unread for " + name(person));
        assertEquals(
            unreadCount, me.unreadThreads(), when + ": unread_threads count for " + name(person));
      }
      for (var person : people) {
        for (var thread : order) {
          var agent = agents.get(thread);
          var owner = owners.get(thread);
          var expectedDirect =
              sees(person, thread)
                  && agent != null
                  && sees(owner, thread)
                  && (person.equals(owner)
                      || (!"codex".equals(agent)
                          && directs.get(thread) == ThreadAgents.Direct.PARTICIPANTS));
          assertEquals(
              expectedDirect,
              threadAgents.directableOpenTurnAgent(person, thread).isPresent(),
              when + ": mayDirect for " + name(person) + " on thread " + order.indexOf(thread));
        }
      }
    }

    ThreadStore.Thread seen(String person, String thread) {
      return threads.threads(person, channel, null, 100).value().threads().stream()
          .filter(candidate -> candidate.id().equals(thread))
          .findFirst()
          .orElseThrow();
    }

    private boolean sees(String person, String thread) {
      return members.contains(person)
          && (!restricted.get(thread) || participants.get(thread).contains(person));
    }

    private String name(String person) {
      return "person " + people.indexOf(person);
    }

    private static <T> T pick(Random random, List<T> from) {
      return from.get(random.nextInt(from.size()));
    }
  }
}
