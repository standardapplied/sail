/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;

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
 * for its author), by reading a channel (every thread the person sees in it) and by joining a
 * channel (what its channel-visible threads hold then). Who sees a thread is who is a member of its
 * channel and, when it is restricted, takes part in it. Nothing clears a bit.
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
  private static final List<Long> PINNED = LongStream.rangeClosed(1, 1_000).boxed().toList();

  private Sqlite db;
  private FdeStore fdes;
  private ChannelStore channels;
  private ThreadStore threads;
  private int world;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    fdes = new FdeStore(db);
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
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
    private final Map<String, Long> lengths = new HashMap<>();
    private final Map<String, Map<String, Long>> read = new HashMap<>();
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
      channel = channels.createChannel(creator, "c", "w" + number).value().id();
      members.add(creator);
    }

    void call(Random random) {
      var actor = pick(random, people.stream().filter(members::contains).toList());
      var visible = order.stream().filter(thread -> sees(actor, thread)).toList();
      switch (random.nextInt(visible.isEmpty() ? 3 : 10)) {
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
        case 3, 4 -> post(actor, pick(random, visible));
        case 5, 6 -> {
          var thread = pick(random, visible);
          readThread(actor, thread, 1 + random.nextLong(lengths.get(thread)));
        }
        case 7 -> readChannel(actor);
        case 8 -> {
          var thread = pick(random, visible);
          var absent = members.stream().filter(m -> !participants.get(thread).contains(m)).toList();
          if (!absent.isEmpty()) {
            addParticipant(actor, thread, pick(random, absent));
          }
        }
        default -> {
          var thread = pick(random, visible);
          var others =
              participants.get(thread).stream()
                  .filter(person -> !person.equals(owners.get(thread)))
                  .toList();
          if (!others.isEmpty()) {
            removeParticipant(actor, thread, pick(random, others));
          }
        }
      }
    }

    String createThread(String actor, ThreadStore.Visibility visibility) {
      said.add(name(actor) + " starts a " + visibility.wire() + " thread");
      var thread =
          threads.createThread(actor, channel, "t" + names++, "", "first", visibility).value().id();
      order.add(thread);
      restricted.put(thread, visibility == ThreadStore.Visibility.RESTRICTED);
      owners.put(thread, actor);
      participants.put(thread, new HashSet<>(Set.of(actor)));
      lengths.put(thread, 1L);
      read.get(actor).put(thread, 1L);
      return thread;
    }

    void post(String actor, String thread) {
      said.add(name(actor) + " posts in thread " + order.indexOf(thread));
      threads.postMessage(actor, thread, "m" + names++, "more", ThreadStore.ReplyWhen.NOW);
      lengths.merge(thread, 1L, Long::sum);
      read.get(actor).put(thread, lengths.get(thread));
    }

    void readThread(String actor, String thread, long seq) {
      said.add(name(actor) + " reads thread " + order.indexOf(thread) + " to " + seq);
      threads.readThread(actor, thread, seq);
      read.get(actor).merge(thread, seq, Math::max);
    }

    void readChannel(String actor) {
      said.add(name(actor) + " reads the channel");
      channels.readChannel(actor, channel);
      order.stream()
          .filter(thread -> sees(actor, thread))
          .forEach(thread -> read.get(actor).put(thread, lengths.get(thread)));
    }

    void addMember(String actor, String target) {
      said.add(name(actor) + " adds " + name(target) + " to the channel");
      channels.addMember(actor, channel, target);
      members.add(target);
      order.stream()
          .filter(thread -> !restricted.get(thread))
          .forEach(thread -> read.get(target).put(thread, lengths.get(thread)));
    }

    void removeMember(String actor, String target) {
      said.add(name(actor) + " removes " + name(target) + " from the channel");
      channels.removeMember(actor, channel, target);
      members.remove(target);
      participants.values().forEach(taking -> taking.remove(target));
    }

    void addParticipant(String actor, String thread, String target) {
      said.add(name(actor) + " adds " + name(target) + " to thread " + order.indexOf(thread));
      threads.addParticipant(actor, thread, target);
      participants.get(thread).add(target);
    }

    void removeParticipant(String actor, String thread, String target) {
      said.add(name(actor) + " takes " + name(target) + " out of thread " + order.indexOf(thread));
      threads.removeParticipant(actor, thread, target);
      participants.get(thread).remove(target);
    }

    /** What every member is told of the channel and its threads, against the model. */
    void check(String when) {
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
        var unread =
            expected.entrySet().stream()
                .anyMatch(thread -> thread.getValue() < lengths.get(thread.getKey()));
        assertEquals(
            unread,
            channels.me(person).value().channels().getFirst().unread(),
            when + ": whether the channel is unread for " + name(person));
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
