/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingRefusedException;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.ThreadAgents;
import ai.singlr.sail.store.ThreadMessages;
import ai.singlr.sail.store.ThreadStore;
import java.security.SecureRandom;
import java.time.Clock;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Random;
import java.util.Set;
import java.util.TreeMap;
import java.util.stream.LongStream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * Seeded, single-threaded model test of the stream ({@link StreamLog}, {@link StreamHub}, {@link
 * StreamConnection}) across multiple people and multiple devices per person. No clock, no threads,
 * no HTTP. Every failure prints its seed and the operations performed ({@code
 * -Dsail.stream-model.seed=<seed>}).
 *
 * <p>Each device holds every visible thread's {@code activity} read from the wire thread object and
 * never orders by {@code last.at}.
 */
class StreamModelTest {

  private static final int PEOPLE = 3;
  private static final int DEVICES_PER_PERSON = 2;
  private static final int OPS = 30;
  private static final String CREDENTIAL = "credential";
  private static final List<String> AGENTS = List.of("claude-code", "codex");
  private static final List<Long> PINNED = LongStream.rangeClosed(1, 1_000).boxed().toList();

  private Sqlite db;
  private FdeStore fdes;
  private StreamHub hub;
  private StreamLog log;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages threadMessages;
  private ThreadAgents threadAgents;
  private Clock savedClock;
  private int world;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(Instant.parse("2026-12-08T12:00:00.000Z"), ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    fdes = new FdeStore(db);
    hub = new StreamHub(StreamHub.Limits.DEFAULT);
    db.streamListener(hub);
    log = new StreamLog(db, hub);
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    threadMessages = new ThreadMessages(db, log);
    threadAgents = new ThreadAgents(db, log);
  }

  @AfterEach
  void tearDown() {
    hub.close();
    db.close();
    DateTimeUtils.clock = savedClock;
  }

  @Test
  void everyDeviceConvergesToStoreTruthAcrossAllPinnedSeeds() {
    PINNED.forEach(this::run);
  }

  @Test
  void everyDeviceConvergesToStoreTruthOnFreshRandomSeeds() {
    var seed = Long.getLong("sail.stream-model.seed", new SecureRandom().nextLong());
    System.out.println("  [stream-model] the random sequence's seed is " + seed);
    for (var round = 0; round < 100; round++) {
      run(seed + round);
    }
  }

  private void run(long seed) {
    var ops = new ArrayList<String>();
    var random = new Random(seed);
    var simulation = new World(ops);
    try {
      for (var step = 0; step < OPS; step++) {
        simulation.step(random);
        simulation.drainSome(random, "step " + step);
      }
      simulation.verifyQuiescence();
    } catch (AssertionError | RuntimeException e) {
      throw new AssertionError(
          "seed " + seed + " after:\n  " + String.join("\n  ", ops) + "\n" + e.getMessage(), e);
    } finally {
      simulation.closeAll();
    }
  }

  private record LocalChannel(String id, String name, boolean agentsPaused) {}

  private record LocalMember(String channelId, String id, String name, boolean left) {}

  private record LocalLast(long seq, String author, String text, String at) {}

  private record LocalAgent(String id, String forPerson, String direct, String directEffective) {}

  private record WordsKey(String threadId, long index) {}

  private record LocalThread(
      String id,
      String channelId,
      String title,
      String visibility,
      String owner,
      List<String> participants,
      LocalAgent agent,
      LocalLast last,
      long lastReadSeq,
      long activity) {

    LocalThread withParticipants(List<String> updated) {
      return new LocalThread(
          id, channelId, title, visibility, owner, updated, agent, last, lastReadSeq, activity);
    }

    LocalThread withLast(LocalLast updated) {
      return new LocalThread(
          id,
          channelId,
          title,
          visibility,
          owner,
          participants,
          agent,
          updated,
          lastReadSeq,
          activity);
    }

    LocalThread withLastReadSeq(long updated) {
      return new LocalThread(
          id, channelId, title, visibility, owner, participants, agent, last, updated, activity);
    }

    LocalThread withActivity(long updated) {
      return new LocalThread(
          id, channelId, title, visibility, owner, participants, agent, last, lastReadSeq, updated);
    }
  }

  private final class Device {
    private final String label;
    private final String personId;
    private StreamConnection connection;
    private long cursor;
    private long liveAt;
    private boolean live;
    private boolean initialized;
    private boolean offTheRoster;
    private long inboxOpen;
    private final Map<String, LocalChannel> localChannels = new HashMap<>();
    private final Map<String, Long> channelHydratedAt = new HashMap<>();
    private final Map<String, Boolean> toldUnread = new HashMap<>();
    private final Map<String, Map<String, LocalMember>> localMembers = new HashMap<>();
    private final Map<String, LocalThread> localThreads = new HashMap<>();
    private final Map<String, List<Long>> localMessages = new HashMap<>();
    private final List<WordsKey> expectedWords = new ArrayList<>();

    Device(String label, String personId) {
      this.label = label;
      this.personId = personId;
    }

    boolean connected() {
      return connection != null;
    }

    void connect() {
      if (connection != null || offTheRoster) {
        return;
      }
      if (!initialized) {
        var me = channels.me(personId);
        cursor = me.seq();
        inboxOpen = me.value().inboxOpen();
        for (var ch : me.value().channels()) {
          hydrateChannel(ch.id(), ch.name(), ch.agentsPaused());
        }
        initialized = true;
      }
      var opened = hub.open(log, personId, CREDENTIAL, Optional.of(Long.toString(cursor)));
      assertEquals(cursor, opened.cursor(), label + " starts after the cursor it asked for");
      liveAt = log.position();
      live = false;
      connection = opened.connection();
    }

    void disconnect() {
      if (connection != null) {
        hub.unregister(connection);
        connection = null;
      }
      expectedWords.clear();
    }

    void drain(String when) {
      if (connection == null) {
        return;
      }
      if (offTheRoster) {
        expectedWords.clear();
        assertFalse(connection.pending(), when + " " + label + ": off the roster, still delivered");
        assertEquals(
            Optional.empty(),
            StreamHubTest.next(connection),
            when + " " + label + ": off the roster, its stream is ended");
        return;
      }
      var receivedWords = new ArrayList<WordsKey>();
      while (connection.pending()) {
        var batch = connection.next().orElseThrow();
        for (var delivery : batch) {
          var event = delivery.event();
          var replayEnd = StreamHubTest.liveCursor(delivery);
          if (replayEnd.isPresent()) {
            assertFalse(live, when + " " + label + ": told twice that its replay ended");
            assertEquals(liveAt, replayEnd.get(), when + " " + label + ": where its replay ended");
            live = true;
            continue;
          }
          if (event == null) {
            var parsed = TurnWordsTest.parseWords(delivery);
            receivedWords.add(
                new WordsKey(
                    parsed.get("thread_id").toString(),
                    ((Number) parsed.get("index")).longValue()));
            continue;
          }
          assertTrue(
              event.seq() > cursor,
              when + " " + label + ": seq " + event.seq() + " must exceed cursor " + cursor);
          assertEquals(
              live,
              event.seq() > liveAt,
              when + " " + label + ": seq " + event.seq() + " and a replay ending at " + liveAt);
          checkAccessInvariant(when, event);
          cursor = event.seq();
          apply(event);
          assertGaplessMessages(when);
        }
      }
      assertTrue(live, when + " " + label + ": drained, and never told its replay ended");
      assertEquals(expectedWords, receivedWords, when + " " + label + ": words delivered");
      expectedWords.clear();
    }

    private void checkAccessInvariant(String when, StreamLog.Event event) {
      if (event.type() == StreamLog.EventType.CHANNEL_REMOVED
          || event.type() == StreamLog.EventType.THREAD_REMOVED
          || event.type() == StreamLog.EventType.INBOX_REMOVED) {
        assertEquals(personId, event.personId(), when + " " + label + ": removal must be targeted");
        return;
      }
      if (event.type().wire().startsWith("inbox.")) {
        assertEquals(personId, event.personId(), when + " " + label + ": an inbox is its own");
      }
      if (event.personId() != null) {
        assertEquals(personId, event.personId(), when + " " + label + ": targeted event mismatch");
      }
      if (event.channelId().isEmpty()) {
        return;
      }
      var myChannels =
          channels.me(personId).value().channels().stream().map(ChannelStore.Channel::id).toList();
      assertTrue(
          myChannels.contains(event.channelId()),
          when + " " + label + ": received " + event.type() + " for channel not a member of");
      if (event.threadId() != null) {
        var visibleThreads = allThreads(personId, event.channelId());
        assertTrue(
            visibleThreads.stream().anyMatch(t -> t.id().equals(event.threadId())),
            when + " " + label + ": received " + event.type() + " for invisible thread");
      }
    }

    @SuppressWarnings("unchecked")
    private void apply(StreamLog.Event event) {
      var envelope = YamlUtil.parseMap(event.payload());
      var obj = (Map<String, Object>) envelope.get("object");
      var chId = event.channelId();
      if (event.type().wire().startsWith("inbox.")) {
        inboxOpen = ((Number) obj.get("inbox_open")).longValue();
        return;
      }
      if (event.type() == StreamLog.EventType.COUNTS_CHANGED) {
        assertTrue(((Number) obj.get("running")).longValue() >= 0L);
        assertTrue(((Number) obj.get("tasks_open")).longValue() >= 0L);
        return;
      }
      if (event.type() != StreamLog.EventType.CHANNEL_ADDED
          && event.type() != StreamLog.EventType.CHANNEL_REMOVED) {
        var hydrated = channelHydratedAt.get(chId);
        if (hydrated == null || event.seq() <= hydrated) {
          return;
        }
      }
      applyChannelFlag(event, obj);
      switch (event.type()) {
        case CHANNEL_ADDED ->
            hydrateChannel(
                obj.get("id").toString(),
                obj.get("name").toString(),
                Boolean.TRUE.equals(obj.get("agents_paused")));
        case CHANNEL_REMOVED -> dropChannel(chId);
        case CHANNEL_CHANGED -> {
          if (obj.containsKey("read_up_to")) {
            applyChannelRead(chId, ((Number) obj.get("read_up_to")).longValue());
          }
        }
        case MEMBER_ADDED, MEMBER_CHANGED -> applyMember(chId, obj);
        case THREAD_ADDED, THREAD_CHANGED -> applyThread(obj, false);
        case THREAD_READ -> applyThread(obj, true);
        case THREAD_REMOVED -> {
          localThreads.remove(event.threadId());
          localMessages.remove(event.threadId());
        }
        case MESSAGE_ADDED -> applyMessage(event, obj);
        case MESSAGE_CHANGED, TASK_CHANGED, TASK_REMOVED -> {}
        case INBOX_ADDED, INBOX_CHANGED, INBOX_REMOVED -> throw new AssertionError("unreachable");
      }
    }

    private void hydrateChannel(String chId, String name, boolean agentsPaused) {
      dropChannel(chId);
      var membersPos = channels.members(personId, chId);
      var loadedThreads = new ArrayList<ThreadStore.Thread>();
      String token = null;
      var minSeq = membersPos.seq();
      while (true) {
        var page = threads.threads(personId, chId, token, 50);
        minSeq = Math.min(minSeq, page.seq());
        loadedThreads.addAll(page.value().threads());
        if (page.value().nextToken().isEmpty()) {
          break;
        }
        token = page.value().nextToken().get();
      }
      localChannels.put(chId, new LocalChannel(chId, name, agentsPaused));
      channelHydratedAt.put(chId, minSeq);
      var map = new HashMap<String, LocalMember>();
      for (var m : membersPos.value()) {
        map.put(m.id(), new LocalMember(m.channelId(), m.id(), m.name(), m.left()));
      }
      localMembers.put(chId, map);
      for (var t : loadedThreads) {
        localThreads.put(t.id(), localThreadOf(t));
      }
      toldUnread.put(chId, loadedThreads.stream().anyMatch(t -> t.last().seq() > t.lastReadSeq()));
    }

    /**
     * The person read the channel up to {@code upTo} on some device: a thread last active by then
     * is read to its end, and one active since is read only as far as it had come by then, which
     * the device learns by reading the thread.
     */
    private void applyChannelRead(String chId, long upTo) {
      for (var entry : localThreads.entrySet()) {
        var t = entry.getValue();
        if (!t.channelId().equals(chId)) {
          continue;
        }
        if (t.activity() <= upTo) {
          entry.setValue(t.withLastReadSeq(t.last().seq()));
        } else if (allThreads(personId, chId).stream().anyMatch(now -> now.id().equals(t.id()))) {
          entry.setValue(localThreadOf(threads.thread(personId, t.id()).value()));
        }
      }
    }

    /**
     * What the device is told of its channel's flag without holding every thread of it: a read of
     * the channel says what it left; a {@code thread.read} and a personal {@code thread.removed}
     * carry it; a message someone else wrote, and a thread the person is added to with messages
     * unread, raise it. The person's own message changes nothing: when it read more than itself,
     * the {@code thread.read} that follows says what the channel is.
     */
    @SuppressWarnings("unchecked")
    private void applyChannelFlag(StreamLog.Event event, Map<String, Object> obj) {
      var raised =
          switch (event.type()) {
            case MESSAGE_ADDED -> !personId.equals(obj.get("author"));
            case THREAD_ADDED ->
                obj.containsKey("last_read_seq")
                    && ((Number) ((Map<String, Object>) obj.get("last")).get("seq")).longValue()
                        > ((Number) obj.get("last_read_seq")).longValue();
            default -> false;
          };
      if (raised) {
        toldUnread.put(event.channelId(), true);
      }
      if (event.type() == StreamLog.EventType.CHANNEL_CHANGED && obj.containsKey("read_up_to")) {
        toldUnread.put(event.channelId(), (Boolean) obj.get("unread"));
      }
      if (event.type() == StreamLog.EventType.THREAD_READ
          || event.type() == StreamLog.EventType.THREAD_REMOVED) {
        var channel = (Map<String, Object>) obj.get("channel");
        assertEquals(event.channelId(), channel.get("id"), label + ": the channel of its flag");
        toldUnread.put(event.channelId(), (Boolean) channel.get("unread"));
      }
    }

    private static LocalThread localThreadOf(ThreadStore.Thread t) {
      var agent =
          t.agent() == null
              ? null
              : new LocalAgent(
                  t.agent(),
                  t.ownerId(),
                  t.direct().wire(),
                  "codex".equals(t.agent()) ? "owner" : t.direct().wire());
      return new LocalThread(
          t.id(),
          t.channelId(),
          t.title(),
          t.visibility().wire(),
          t.ownerId(),
          List.copyOf(t.participants()),
          agent,
          new LocalLast(
              t.last().seq(),
              t.last().authorId(),
              t.last().text(),
              DateTimeUtils.format(t.last().at())),
          t.lastReadSeq(),
          t.activity());
    }

    private void dropChannel(String chId) {
      localChannels.remove(chId);
      channelHydratedAt.remove(chId);
      toldUnread.remove(chId);
      localMembers.remove(chId);
      var threadIds =
          localThreads.values().stream()
              .filter(t -> t.channelId().equals(chId))
              .map(LocalThread::id)
              .toList();
      for (var tid : threadIds) {
        localThreads.remove(tid);
        localMessages.remove(tid);
      }
    }

    private void applyMember(String chId, Map<String, Object> obj) {
      var id = obj.get("id").toString();
      var left = Boolean.TRUE.equals(obj.get("left"));
      var member = new LocalMember(chId, id, obj.get("name").toString(), left);
      localMembers.computeIfAbsent(chId, ignored -> new HashMap<>()).put(id, member);
      if (left) {
        for (var entry : localThreads.entrySet()) {
          var t = entry.getValue();
          if (t.channelId().equals(chId) && t.participants().contains(id)) {
            entry.setValue(
                t.withParticipants(t.participants().stream().filter(p -> !p.equals(id)).toList()));
          }
        }
      }
    }

    @SuppressWarnings("unchecked")
    private void applyThread(Map<String, Object> obj, boolean requireReadSeq) {
      var id = obj.get("id").toString();
      var existing = localThreads.get(id);
      var lastMap = (Map<String, Object>) obj.get("last");
      var last =
          new LocalLast(
              ((Number) lastMap.get("seq")).longValue(),
              lastMap.get("author").toString(),
              lastMap.get("text").toString(),
              lastMap.get("at").toString());
      var visibility = obj.get("visibility").toString();
      var participants =
          ((List<Object>) obj.get("participants")).stream().map(Object::toString).sorted().toList();
      var readSeq =
          obj.containsKey("last_read_seq")
              ? ((Number) obj.get("last_read_seq")).longValue()
              : (existing == null ? 0L : existing.lastReadSeq());
      if (requireReadSeq) {
        assertTrue(obj.containsKey("last_read_seq"), "thread.read must carry last_read_seq");
      }
      var agentMap = (Map<String, Object>) obj.get("agent");
      var agent =
          agentMap == null
              ? null
              : new LocalAgent(
                  agentMap.get("id").toString(),
                  agentMap.get("for_person").toString(),
                  agentMap.get("direct").toString(),
                  agentMap.get("direct_effective").toString());
      var activity = ((Number) obj.get("activity")).longValue();
      assertTrue(activity > 0L, "thread object must carry positive activity");
      localThreads.put(
          id,
          new LocalThread(
              id,
              obj.get("channel_id").toString(),
              obj.get("title").toString(),
              visibility,
              obj.get("owner").toString(),
              participants,
              agent,
              last,
              readSeq,
              activity));
    }

    private void applyMessage(StreamLog.Event event, Map<String, Object> obj) {
      var threadId = obj.get("thread_id").toString();
      var thread = localThreads.get(threadId);
      if (thread == null) {
        return;
      }
      var seq = ((Number) obj.get("seq")).longValue();
      var author = obj.get("author").toString();
      var text = obj.get("text").toString();
      var at = obj.get("at").toString();
      localMessages.computeIfAbsent(threadId, ignored -> new ArrayList<>()).add(seq);
      var updated = thread;
      if (seq > updated.last().seq()) {
        updated = updated.withLast(new LocalLast(seq, author, MessagingLimits.preview(text), at));
      }
      if (event.seq() > updated.activity()) {
        updated = updated.withActivity(event.seq());
      }
      if (personId.equals(author) && seq > updated.lastReadSeq()) {
        updated = updated.withLastReadSeq(seq);
      }
      localThreads.put(threadId, updated);
    }

    private void assertGaplessMessages(String when) {
      for (var entry : localMessages.entrySet()) {
        var seqs = entry.getValue();
        for (var i = 1; i < seqs.size(); i++) {
          assertEquals(
              seqs.get(i - 1) + 1L,
              seqs.get(i),
              when
                  + " "
                  + label
                  + ": messages of thread "
                  + entry.getKey()
                  + " are not gapless: "
                  + seqs);
        }
      }
    }

    void assertMatchesStores() {
      if (offTheRoster) {
        return;
      }
      var me = channels.me(personId).value();
      var expectedChannels = new TreeMap<String, ChannelStore.Channel>();
      me.channels().forEach(c -> expectedChannels.put(c.id(), c));

      var actualChannels = new TreeMap<String, ChannelStore.Channel>();
      for (var c : localChannels.values()) {
        var unread =
            localThreads.values().stream()
                .filter(t -> t.channelId().equals(c.id()))
                .anyMatch(t -> t.last().seq() > t.lastReadSeq());
        actualChannels.put(
            c.id(), new ChannelStore.Channel(c.id(), c.name(), c.agentsPaused(), unread, null));
      }
      assertEquals(expectedChannels, actualChannels, label + " channels & derived unread");
      assertEquals(me.inboxOpen(), inboxOpen, label + " inbox_open as the stream told it");
      var freshUnread = new TreeMap<String, Boolean>();
      me.channels().forEach(c -> freshUnread.put(c.id(), c.unread()));
      assertEquals(
          freshUnread,
          new TreeMap<>(toldUnread),
          label + " channels' unread as the stream told it");

      for (var chId : expectedChannels.keySet()) {
        var expectedMembers =
            channels.members(personId, chId).value().stream()
                .map(m -> new LocalMember(m.channelId(), m.id(), m.name(), m.left()))
                .sorted(Comparator.comparing(LocalMember::id))
                .toList();
        var actualMembers =
            localMembers.getOrDefault(chId, Map.of()).values().stream()
                .sorted(Comparator.comparing(LocalMember::id))
                .toList();
        assertEquals(expectedMembers, actualMembers, label + " members of " + chId);

        var expectedThreads = new TreeMap<String, LocalThread>();
        for (var t : allThreads(personId, chId)) {
          expectedThreads.put(t.id(), localThreadOf(t));
        }
        var actualThreads = new TreeMap<String, LocalThread>();
        localThreads.values().stream()
            .filter(t -> t.channelId().equals(chId))
            .forEach(t -> actualThreads.put(t.id(), t));
        assertEquals(expectedThreads, actualThreads, label + " threads of " + chId);
      }
    }
  }

  private List<ThreadStore.Thread> allThreads(String personId, String channelId) {
    var result = new ArrayList<ThreadStore.Thread>();
    String token = null;
    while (true) {
      var page = threads.threads(personId, channelId, token, 50);
      result.addAll(page.value().threads());
      if (page.value().nextToken().isEmpty()) {
        return result;
      }
      token = page.value().nextToken().get();
    }
  }

  private final class World {
    private final List<String> ops;
    private final List<String> people = new ArrayList<>();
    private final List<String> everyone = new ArrayList<>();
    private final List<Device> devices = new ArrayList<>();
    private final List<String> channelIds = new ArrayList<>();
    private final Map<String, String> creators = new HashMap<>();
    private final Map<String, Set<String>> members = new HashMap<>();
    private final List<String> threadIds = new ArrayList<>();
    private final Map<String, String> threadChannel = new HashMap<>();
    private final Map<String, Boolean> restricted = new HashMap<>();
    private final Map<String, String> owners = new HashMap<>();
    private final Map<String, Set<String>> participants = new HashMap<>();
    private final Map<String, String> agents = new HashMap<>();
    private final Map<String, Long> lengths = new HashMap<>();
    private final Map<String, Long> wordsIndices = new HashMap<>();
    private int seq;

    World(List<String> ops) {
      this.ops = ops;
      var w = world++;
      for (var p = 0; p < PEOPLE; p++) {
        var id = fdes.add("s" + w + "p" + p, "Person " + p, null, "member").id();
        people.add(id);
        everyone.add(id);
        for (var d = 0; d < DEVICES_PER_PERSON; d++) {
          var device = new Device("p" + p + "-d" + d, id);
          devices.add(device);
          if (d == 0) {
            device.connect();
          }
        }
      }
      createChannel(people.getFirst());
    }

    void step(Random random) {
      if (random.nextInt(30) == 0) {
        removeFromRoster(random);
        return;
      }
      switch (random.nextInt(17)) {
        case 0 -> {
          if (channelIds.size() < 3) {
            createChannel(pick(random, people));
          } else {
            toggleDevice(random);
          }
        }
        case 1 -> addMember(random);
        case 2 -> removeMember(random);
        case 3 -> createThread(random);
        case 4 -> postMessage(random, false);
        case 5 -> postMessage(random, true);
        case 6 -> addParticipant(random);
        case 7 -> removeParticipant(random);
        case 8 -> readThread(random);
        case 9 -> readChannel(random);
        case 10 -> toggleDevice(random);
        case 11 -> reconnectDevice(random);
        case 12 -> addAgent(random);
        case 13 -> removeAgent(random);
        case 14 -> setDirect(random);
        default -> sayWords(random);
      }
    }

    void drainSome(Random random, String when) {
      for (var device : devices) {
        if (device.connected() && random.nextInt(3) == 0) {
          device.drain(when);
        }
      }
    }

    void verifyQuiescence() {
      for (var device : devices) {
        if (!device.connected()) {
          ops.add("quiescence connect " + device.label);
          device.connect();
        }
        device.drain("quiescence");
        device.assertMatchesStores();
      }
    }

    void closeAll() {
      for (var device : devices) {
        device.disconnect();
      }
    }

    private void createChannel(String actor) {
      var name = "w" + world + "c" + seq++;
      ops.add(label(actor) + " createChannel " + name);
      Acting.as(
          "ada",
          () ->
              new ProjectStore(db)
                  .upsert(
                      TestDefinitions.yaml(
                          "name: "
                              + name
                              + "\nagent:\n  type: claude-code\n  install: [claude-code, codex]\n")));
      var ch = channels.createChannel(actor, name, name).value();
      new EnvironmentStore(db, log, InstantSource.system()).link(ch.id(), name);
      channelIds.add(ch.id());
      creators.put(ch.id(), actor);
      members.put(ch.id(), new HashSet<>(Set.of(actor)));
    }

    private void addMember(Random random) {
      var ch = pick(random, channelIds);
      var active = List.copyOf(members.get(ch));
      var outside = people.stream().filter(p -> !members.get(ch).contains(p)).toList();
      if (outside.isEmpty()) {
        return;
      }
      var actor = pick(random, active);
      var target = pick(random, outside);
      ops.add(label(actor) + " addMember " + label(target) + " to ch " + channelIds.indexOf(ch));
      channels.addMember(actor, ch, target);
      members.get(ch).add(target);
    }

    private void removeMember(Random random) {
      var ch = pick(random, channelIds);
      var active = List.copyOf(members.get(ch));
      if (active.size() <= 1) {
        return;
      }
      var actor = pick(random, active);
      var target = actor.equals(creators.get(ch)) ? pick(random, active) : actor;
      ops.add(
          label(actor) + " removeMember " + label(target) + " from ch " + channelIds.indexOf(ch));
      channels.removeMember(actor, ch, target);
      members.get(ch).remove(target);
      for (var tid : threadIds) {
        if (threadChannel.get(tid).equals(ch)) {
          participants.get(tid).remove(target);
        }
      }
      for (var device : devices) {
        if (device.personId.equals(target) && device.connected()) {
          device.expectedWords.removeIf(w -> ch.equals(threadChannel.get(w.threadId())));
        }
      }
    }

    private void removeFromRoster(Random random) {
      if (people.size() <= 1) {
        return;
      }
      var target = pick(random, people);
      ops.add("roster removes " + label(target));
      fdes.remove(target);
      people.remove(target);
      members.values().forEach(active -> active.remove(target));
      participants.values().forEach(taking -> taking.remove(target));
      channelIds.removeIf(ch -> members.get(ch).isEmpty());
      for (var device : devices) {
        if (device.personId.equals(target)) {
          device.offTheRoster = true;
          device.drain("roster removal");
        }
      }
      if (channelIds.isEmpty()) {
        createChannel(people.getFirst());
      }
    }

    private void createThread(Random random) {
      var ch = pick(random, channelIds);
      var actor = pick(random, List.copyOf(members.get(ch)));
      var vis =
          random.nextBoolean() ? ThreadStore.Visibility.RESTRICTED : ThreadStore.Visibility.CHANNEL;
      var cid = "t" + seq++;
      var mentions = random.nextInt(4) == 0 ? List.of(pick(random, AGENTS)) : List.<String>of();
      ops.add(
          label(actor)
              + " createThread "
              + vis.wire()
              + " in ch "
              + channelIds.indexOf(ch)
              + " mentions "
              + mentions);
      var t =
          threads
              .createThread(actor, ch, cid, "Title " + cid, "Body " + cid, vis, mentions)
              .value();
      mentions.forEach(agent -> agents.put(t.id(), agent));
      threadIds.add(t.id());
      threadChannel.put(t.id(), ch);
      restricted.put(t.id(), vis == ThreadStore.Visibility.RESTRICTED);
      owners.put(t.id(), actor);
      participants.put(t.id(), new HashSet<>(Set.of(actor)));
      lengths.put(t.id(), 1L);
    }

    private void postMessage(Random random, boolean withMention) {
      var pairs = visiblePairs();
      if (pairs.isEmpty()) {
        return;
      }
      var pair = pick(random, pairs);
      var cid = "m" + seq++;
      var mentions = List.<String>of();
      if (withMention) {
        if (random.nextBoolean()) {
          var current = agents.get(pair.thread());
          var agent = current != null ? current : pick(random, AGENTS);
          mentions = List.of(agent);
        } else {
          var ch = threadChannel.get(pair.thread());
          mentions = List.of(pick(random, List.copyOf(members.get(ch))));
        }
      }
      ops.add(
          label(pair.person())
              + " post in th "
              + threadIds.indexOf(pair.thread())
              + " mentions "
              + mentions);
      threadMessages.postMessage(
          pair.person(), pair.thread(), cid, "Msg " + cid, ThreadMessages.ReplyWhen.NOW, mentions);
      var joined = threads.thread(pair.person(), pair.thread()).value().agent();
      if (joined != null) {
        agents.put(pair.thread(), joined);
      }
      lengths.merge(pair.thread(), 1L, Long::sum);
    }

    private void addAgent(Random random) {
      var pairs = visiblePairs();
      if (pairs.isEmpty()) {
        return;
      }
      var pair = pick(random, pairs);
      if (agents.get(pair.thread()) != null) {
        return;
      }
      var agent = pick(random, AGENTS);
      ops.add(
          label(pair.person())
              + " addAgent "
              + agent
              + " to th "
              + threadIds.indexOf(pair.thread()));
      try {
        threadAgents.addAgent(pair.person(), pair.thread(), agent);
        agents.put(pair.thread(), agent);
      } catch (MessagingRefusedException onlyWhoWouldDirectItAddsIt) {
        ops.add("refused");
      }
    }

    private void removeAgent(Random random) {
      var ownedWithAgent =
          visiblePairs().stream()
              .filter(
                  pair ->
                      pair.person().equals(owners.get(pair.thread()))
                          && agents.get(pair.thread()) != null)
              .toList();
      if (ownedWithAgent.isEmpty()) {
        return;
      }
      var pair = pick(random, ownedWithAgent);
      var agent = agents.get(pair.thread());
      ops.add(
          label(pair.person())
              + " removeAgent "
              + agent
              + " from th "
              + threadIds.indexOf(pair.thread()));
      threadAgents.removeAgent(pair.person(), pair.thread(), agent);
      agents.remove(pair.thread());
    }

    private void setDirect(Random random) {
      var owned =
          visiblePairs().stream()
              .filter(pair -> pair.person().equals(owners.get(pair.thread())))
              .toList();
      if (owned.isEmpty()) {
        return;
      }
      var pair = pick(random, owned);
      var direct =
          random.nextBoolean() ? ThreadAgents.Direct.OWNER : ThreadAgents.Direct.PARTICIPANTS;
      ops.add(
          label(pair.person())
              + " setDirect "
              + direct.wire()
              + " on th "
              + threadIds.indexOf(pair.thread()));
      threadAgents.setDirect(pair.person(), pair.thread(), direct);
    }

    private void sayWords(Random random) {
      if (threadIds.isEmpty()) {
        return;
      }
      var tid = pick(random, threadIds);
      var idx = wordsIndices.getOrDefault(tid, 0L);
      wordsIndices.put(tid, idx + 1L);
      var agent = agents.getOrDefault(tid, "claude-code");
      ops.add("words th " + threadIds.indexOf(tid) + " idx " + idx);
      log.whoReads(
          tid,
          audience ->
              hub.words(
                  audience,
                  StreamConnection.Delivery.words(tid, agent, "turn-" + tid, idx, "w" + idx)));
      var ch = threadChannel.get(tid);
      for (var device : devices) {
        if (device.connected()
            && !device.offTheRoster
            && members.get(ch).contains(device.personId)
            && (!restricted.get(tid) || participants.get(tid).contains(device.personId))) {
          device.expectedWords.add(new WordsKey(tid, idx));
        }
      }
    }

    private void addParticipant(Random random) {
      var pairs = visiblePairs();
      if (pairs.isEmpty()) {
        return;
      }
      var pair = pick(random, pairs);
      var ch = threadChannel.get(pair.thread());
      var absent =
          members.get(ch).stream()
              .filter(m -> !participants.get(pair.thread()).contains(m))
              .toList();
      if (absent.isEmpty()) {
        return;
      }
      var target = pick(random, absent);
      ops.add(
          label(pair.person())
              + " addParticipant "
              + label(target)
              + " to th "
              + threadIds.indexOf(pair.thread()));
      threads.addParticipant(pair.person(), pair.thread(), target);
      participants.get(pair.thread()).add(target);
    }

    private void removeParticipant(Random random) {
      var pairs = visiblePairs();
      if (pairs.isEmpty()) {
        return;
      }
      var pair = pick(random, pairs);
      var removable =
          participants.get(pair.thread()).stream()
              .filter(p -> !p.equals(owners.get(pair.thread())))
              .toList();
      if (removable.isEmpty()) {
        return;
      }
      var target = pick(random, removable);
      ops.add(
          label(pair.person())
              + " removeParticipant "
              + label(target)
              + " from th "
              + threadIds.indexOf(pair.thread()));
      threads.removeParticipant(pair.person(), pair.thread(), target);
      participants.get(pair.thread()).remove(target);
      if (restricted.get(pair.thread())) {
        for (var device : devices) {
          if (device.personId.equals(target) && device.connected()) {
            device.expectedWords.removeIf(w -> pair.thread().equals(w.threadId()));
          }
        }
      }
    }

    private void readThread(Random random) {
      var pairs = visiblePairs();
      if (pairs.isEmpty()) {
        return;
      }
      var pair = pick(random, pairs);
      var targetSeq = 1L + random.nextLong(lengths.get(pair.thread()));
      ops.add(
          label(pair.person())
              + " readThread th "
              + threadIds.indexOf(pair.thread())
              + " to "
              + targetSeq);
      channels.readThread(pair.person(), pair.thread(), targetSeq);
    }

    private void readChannel(Random random) {
      var ch = pick(random, channelIds);
      var actor = pick(random, List.copyOf(members.get(ch)));
      ops.add(label(actor) + " readChannel ch " + channelIds.indexOf(ch));
      channels.readChannel(actor, ch, 1L + random.nextLong(log.position()));
    }

    private void toggleDevice(Random random) {
      var device = pick(random, devices);
      if (device.connected()) {
        ops.add("disconnect " + device.label);
        device.disconnect();
      } else {
        ops.add("connect " + device.label);
        device.connect();
      }
    }

    private void reconnectDevice(Random random) {
      var device = pick(random, devices);
      ops.add("reconnect " + device.label);
      device.disconnect();
      device.connect();
    }

    private record ActorThread(String person, String thread) {}

    private List<ActorThread> visiblePairs() {
      var list = new ArrayList<ActorThread>();
      for (var tid : threadIds) {
        var ch = threadChannel.get(tid);
        for (var p : members.get(ch)) {
          if (!restricted.get(tid) || participants.get(tid).contains(p)) {
            list.add(new ActorThread(p, tid));
          }
        }
      }
      return list;
    }

    private String label(String person) {
      return "p" + everyone.indexOf(person);
    }

    private static <T> T pick(Random random, List<T> from) {
      return from.get(random.nextInt(from.size()));
    }
  }
}
