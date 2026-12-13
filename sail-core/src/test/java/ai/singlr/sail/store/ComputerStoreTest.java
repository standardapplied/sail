/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import java.time.Clock;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/** A thread's own computer as stored: its states, who begins one, and what each change tells. */
class ComputerStoreTest {

  private static final Instant AT = Instant.parse("2026-12-12T10:00:00Z");

  private Sqlite db;
  private Clock savedClock;
  private StreamLog log;
  private ChannelStore channels;
  private ThreadStore threads;
  private ComputerStore computers;
  private List<StreamLog.Audience> told;
  private String ada;
  private String bob;
  private String channelId;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var fdes = new FdeStore(db);
    told = new ArrayList<>();
    log = new StreamLog(db, (event, audience) -> told.add(audience));
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    computers = new ComputerStore(db, log, InstantSource.fixed(AT));
    ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    channelId = channels.createChannel(ada, "ch-1", "app").value().id();
    new EnvironmentStore(db, log, InstantSource.fixed(AT)).link(channelId, "app");
    channels.addMember(ada, channelId, bob);
  }

  @AfterEach
  void tearDown() {
    db.close();
    DateTimeUtils.clock = savedClock;
  }

  /**
   * The owner begins their thread's computer: a row of its own, starting, attempt one, told to the
   * thread's audience as one shared {@code computer.changed} that moves no activity; begun again
   * while it is up, nothing is written.
   */
  @Test
  void theOwnerBeginsTheThreadsOwnComputerOnceWhileItIsUp() {
    var thread = thread(ada, "t1", ThreadStore.Visibility.CHANNEL);
    var activity = threads.thread(ada, thread).value().activity();
    var events = ChannelStoreTest.eventCount(db);
    told.clear();

    var begun = computers.begin(ada, thread, List.of("t-00000001"), 4, true);

    assertTrue(begun.value().begun());
    assertEquals(1L, begun.value().attempt());
    var computer = begun.value().computer();
    assertEquals(
        new ThreadStore.Computer(
            "app", "t-00000001", ComputerStore.State.STARTING, null, AT, false),
        computer);
    assertEquals(events + 1, ChannelStoreTest.eventCount(db));
    assertEquals(log.position(), begun.seq());
    var event = ChannelStoreTest.readEvents(db).getLast();
    assertEquals("computer.changed", event.get("type"));
    assertEquals(thread, event.get("thread_id"));
    assertNull(event.get("person_id"), "shared, to the thread's audience");
    assertEquals(
        Map.of("kind", "workspace", "state", "starting", "since", DateTimeUtils.format(AT)),
        YamlUtil.parseMap((String) event.get("payload")).get("object"));
    assertEquals(List.of(StreamLog.Audience.thread(channelId, thread, null)), told);
    var read = threads.thread(bob, thread).value();
    assertEquals(computer, read.computer(), "everyone who reads the thread reads its computer");
    assertEquals(activity, read.activity(), "a computer moves no activity");

    var again = computers.begin(ada, thread, List.of("t-00000001"), 4, true);
    assertFalse(again.value().begun());
    assertEquals(computer, again.value().computer());
    assertEquals(events + 1, ChannelStoreTest.eventCount(db), "nothing is written");
    assertTrue(computers.ran(thread, 1L, "v3"));
    assertFalse(computers.begin(ada, thread, List.of("t-00000001"), 4, true).value().begun());
  }

  /** Only the owner begins it; a thread a person does not see is not found to them. */
  @Test
  void anyoneElseIsRefusedAndAnUnseenThreadIsNotFound() {
    var thread = thread(ada, "t1", ThreadStore.Visibility.CHANNEL);
    var restricted = thread(ada, "t2", ThreadStore.Visibility.RESTRICTED);

    assertEquals(
        "Only this thread's owner starts its computer.",
        assertThrows(
                MessagingRefusedException.class,
                () -> computers.begin(bob, thread, List.of("t-x"), 4, true))
            .getMessage());
    assertThrows(
        MessagingNotFoundException.class,
        () -> computers.begin(bob, restricted, List.of("t-x"), 4, true));
    assertEquals(
        "Not yours.",
        assertThrows(
                MessagingRefusedException.class, () -> computers.owned(bob, thread, "Not yours."))
            .getMessage());
    assertThrows(MessagingNotFoundException.class, () -> computers.owned(bob, restricted, "No."));
    assertNull(threads.thread(ada, thread).value().computer());
  }

  /**
   * A make that fails says one note, Sail's, to everyone, then the computer failed: why only its
   * owner reads; begun again it is the same computer, a new attempt, the reason gone.
   */
  @Test
  void aFailureNotesTheThreadOnceAndTellsTheReasonToTheOwnerAlone() {
    var thread = thread(ada, "t1", ThreadStore.Visibility.CHANNEL);
    computers.begin(ada, thread, List.of("t-00000001"), 4, true);
    var lastBefore = threads.thread(ada, thread).value().last().seq();
    var events = ChannelStoreTest.eventCount(db);

    assertFalse(computers.failed(thread, 2L, "no pool", "It failed."), "not that attempt's");
    assertTrue(computers.failed(thread, 1L, "no pool", "It failed."));
    assertFalse(computers.failed(thread, 1L, "no pool", "It failed."), "only once");

    var written = ChannelStoreTest.readEvents(db);
    assertEquals(events + 2, written.size());
    assertEquals("message.added", written.get(written.size() - 2).get("type"));
    assertEquals("computer.changed", written.getLast().get("type"));
    var note = threads.thread(bob, thread).value().last();
    assertEquals(lastBefore + 1, note.seq());
    assertEquals(MessageStore.SAIL_AUTHOR, note.authorId());
    assertEquals("It failed.", note.text());
    assertFalse(written.getLast().get("payload").toString().contains("no pool"));
    var owned = computers.owned(ada, thread, "No.").value();
    assertEquals("no pool", owned.reason());
    assertEquals(ComputerStore.State.FAILED, owned.computer().state());
    assertEquals("app", owned.project());
    assertEquals(ada, owned.ownerId());

    var again = computers.begin(ada, thread, List.of("t-00000001"), 4, true).value();
    assertTrue(again.begun());
    assertEquals(2L, again.attempt());
    assertNull(computers.owned(ada, thread, "No.").value().reason());
    assertFalse(computers.ran(thread, 1L, "v1"), "the first attempt ends nothing now");
    assertTrue(computers.ran(thread, 2L, "v1"));
  }

  /**
   * A stopped computer is started again as itself, keeping its version; a gone one is replaced by
   * the thread's own new computer, of the name asked.
   */
  @Test
  void aStoppedOneStartsAgainAndAGoneOneIsMadeAnew() {
    var thread = thread(ada, "t1", ThreadStore.Visibility.CHANNEL);
    computers.begin(ada, thread, List.of("t-00000001"), 4, true);
    computers.ran(thread, 1L, "v3");
    assertFalse(
        computers.moved(thread, ComputerStore.State.STOPPED, ComputerStore.State.RUNNING),
        "not stopped");
    assertTrue(computers.moved(thread, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED));

    var restarted = computers.begin(ada, thread, List.of("ignored"), 4, true).value().computer();
    assertEquals("t-00000001", restarted.workspace());
    assertEquals("v3", restarted.templateVersion());
    assertTrue(computers.ran(thread, 2L, null));
    assertEquals("v3", threads.thread(ada, thread).value().computer().templateVersion());

    assertTrue(computers.moved(thread, ComputerStore.State.RUNNING, ComputerStore.State.GONE));
    assertEquals(
        Map.of("kind", "none", "state", "none"),
        YamlUtil.parseMap((String) ChannelStoreTest.readEvents(db).getLast().get("payload"))
            .get("object"));
    var anew = computers.begin(ada, thread, List.of("t-00000002"), 4, true).value().computer();
    assertEquals("t-00000002", anew.workspace());
    assertNull(anew.templateVersion());
  }

  /**
   * At most {@code cap} of a person's own computers are up: a stopped one, a gone one and one that
   * shares their workspace do not count; refused, nothing is written.
   */
  @Test
  void theCapCountsTheOwnersOwnComputersThatAreUp() {
    var first = thread(ada, "t1", ThreadStore.Visibility.CHANNEL);
    var second = thread(ada, "t2", ThreadStore.Visibility.CHANNEL);
    var third = thread(ada, "t3", ThreadStore.Visibility.CHANNEL);
    var bobs = thread(bob, "t4", ThreadStore.Visibility.CHANNEL);
    computers.begin(ada, first, List.of("t-1"), 2, true);
    computers.begin(bob, bobs, List.of("t-4"), 2, true);
    computers.begin(ada, second, List.of("t-2"), 2, true);
    computers.ran(second, 1L, "v1");
    var events = ChannelStoreTest.eventCount(db);

    var refused =
        assertThrows(
            ComputerStore.OverCap.class,
            () -> computers.begin(ada, third, List.of("t-3"), 2, true));
    assertEquals(
        "You have 2 computers running: \u201cT t1\u201d and \u201cT t2\u201d. Stop one in Workspaces"
            + " first.",
        refused.getMessage(),
        "their own threads named to them");
    assertEquals(2L, refused.running());
    assertEquals(events, ChannelStoreTest.eventCount(db));

    computers.moved(second, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    assertTrue(computers.begin(ada, third, List.of("t-3"), 2, true).value().begun());
    computers.moved(first, ComputerStore.State.STARTING, ComputerStore.State.GONE);
    db.execute(
        "UPDATE thread_computers SET shared = 1, state = 'running' WHERE thread_id = ?1", first);
    assertTrue(
        computers.begin(ada, second, List.of("ignored"), 2, true).value().begun(),
        "the shared one and the stopped one count for nothing");
  }

  /** Two threads' own computers never share a name in a project; a gone one frees it. */
  @Test
  void anotherThreadsComputerHoldsItsName() {
    var first = thread(ada, "t1", ThreadStore.Visibility.CHANNEL);
    var second = thread(ada, "t2", ThreadStore.Visibility.CHANNEL);
    computers.begin(ada, first, List.of("t-same"), 4, true);

    var taken =
        assertThrows(
            ComputerStore.NameTaken.class,
            () -> computers.begin(ada, second, List.of("t-same"), 4, true));
    assertEquals("Another thread's computer is named t-same.", taken.getMessage());
    assertEquals("t-same", taken.name());

    computers.moved(first, ComputerStore.State.STARTING, ComputerStore.State.GONE);
    assertTrue(computers.begin(ada, second, List.of("t-same"), 4, true).value().begun());
  }

  /**
   * A computer that shares its owner's workspace (the upgrade's) starts again as that workspace and
   * is never held to the cap or the name.
   */
  @Test
  void aSharedComputerStartsAgainAsTheSharedWorkspace() {
    var first = thread(ada, "t1", ThreadStore.Visibility.CHANNEL);
    var second = thread(ada, "t2", ThreadStore.Visibility.CHANNEL);
    for (var thread : List.of(first, second)) {
      db.execute(
          "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
              + " VALUES (?1, 'app', 'ada', 'stopped', 1, 1)",
          thread);
    }

    var begun = computers.begin(ada, first, List.of("ignored"), 0, true).value().computer();
    assertEquals(
        new ThreadStore.Computer("app", "ada", ComputerStore.State.STARTING, null, AT, true),
        begun);
    assertTrue(computers.begin(ada, second, List.of("ignored"), 0, true).value().begun());
    var job = computers.job(first).orElseThrow();
    assertEquals(ada, job.ownerId());
    assertEquals(1L, job.attempt());
    assertTrue(job.computer().shared());
  }

  /**
   * A make under way is a job while it is starting, and what a restart finds; a restricted thread's
   * computer is told to its participants alone.
   */
  @Test
  void jobsAreWhatIsStartingAndARestrictedThreadTellsItsParticipants() {
    var open = thread(ada, "t1", ThreadStore.Visibility.CHANNEL);
    var restricted = thread(ada, "t2", ThreadStore.Visibility.RESTRICTED);
    assertEquals(Optional.empty(), computers.job(open));
    told.clear();

    computers.begin(ada, restricted, List.of("t-2"), 4, true);
    computers.begin(ada, open, List.of("t-1"), 4, true);

    assertEquals(
        List.of(StreamLog.Audience.thread(channelId, restricted, List.of(ada))),
        told.subList(0, 1));
    assertEquals(List.of(open, restricted).stream().sorted().toList(), computers.starting());
    computers.ran(open, 1L, "v1");
    assertEquals(List.of(restricted), computers.starting());
    assertEquals(Optional.empty(), computers.job(open));
  }

  /**
   * What the lifecycle decides by: each running or stopped computer, whether a turn is open and
   * when the last ended, its task's stage and since when, and whether its owner still acts.
   */
  @Test
  void tendedSaysWhatTheLifecycleDecidesBy() {
    var kept = thread(ada, "t1", ThreadStore.Visibility.CHANNEL);
    var left = thread(bob, "t2", ThreadStore.Visibility.CHANNEL);
    var starting = thread(ada, "t3", ThreadStore.Visibility.CHANNEL);
    computers.begin(ada, kept, List.of("t-1"), 4, true);
    computers.ran(kept, 1L, "v1");
    computers.begin(bob, left, List.of("t-2"), 4, true);
    computers.ran(left, 1L, "v1");
    computers.moved(left, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    computers.begin(ada, starting, List.of("t-3"), 4, true);
    new TaskStore(db, log, () -> AT)
        .put(ada, kept, new TaskStore.Change(Task.Stage.READY, null, null, null, null, null));
    db.execute(
        "INSERT INTO thread_turns (thread_id, turn, agent, session, handed_from, handed_to,"
            + " since, ended_at) VALUES (?1, 1, 'claude-code', 's1', 0, 1, 5, 7),"
            + " (?1, 2, 'claude-code', 's1', 1, 1, 8, NULL)",
        kept);
    channels.removeMember(bob, channelId, bob);

    var tended = computers.tended();

    assertEquals(
        List.of(kept, left).stream().sorted().toList(),
        tended.stream().map(ComputerStore.Tended::threadId).toList());
    var first = tended.stream().filter(t -> t.threadId().equals(kept)).findFirst().orElseThrow();
    assertTrue(first.turnOpen());
    assertEquals(Instant.ofEpochMilli(7), first.lastTurn());
    assertEquals(Task.Stage.READY, first.stage());
    assertEquals(AT, first.stageAt());
    assertTrue(first.ownerActs());
    assertEquals(ada, first.ownerId());
    var second = tended.stream().filter(t -> t.threadId().equals(left)).findFirst().orElseThrow();
    assertFalse(second.turnOpen());
    assertNull(second.lastTurn());
    assertNull(second.stage());
    assertNull(second.stageAt());
    assertFalse(second.ownerActs(), "Bob left the channel");
    assertEquals(ComputerStore.State.STOPPED, second.computer().state());
  }

  /**
   * A clash takes the next of the names given; a computer that went is made anew only when the
   * caller decided on a new one; a failure again may say nothing; the owner's waiting threads are
   * those with an agent and no turn open.
   */
  @Test
  void namesFallBackAChangeIsRefusedAndAFailureMaySayNothing() {
    var first = thread(ada, "t1", ThreadStore.Visibility.CHANNEL);
    var second = thread(ada, "t2", ThreadStore.Visibility.CHANNEL);
    computers.begin(ada, first, List.of("t-a"), 4, true);
    assertEquals(
        "t-b",
        computers
            .begin(ada, second, List.of("t-a", "t-b"), 4, true)
            .value()
            .computer()
            .workspace());
    computers.moved(second, ComputerStore.State.STARTING, ComputerStore.State.GONE);
    assertThrows(
        ComputerStore.Changed.class, () -> computers.begin(ada, second, List.of("t-b"), 4, false));
    assertThrows(
        IllegalArgumentException.class, () -> computers.begin(ada, second, List.of(), 4, true));

    var lastBefore = threads.thread(ada, first).value().last().seq();
    assertTrue(computers.failed(first, 1L, "no pool", null));
    assertEquals(lastBefore, threads.thread(ada, first).value().last().seq(), "no note");

    assertEquals(List.of(), computers.waitingOf(ada), "no thread with an agent");
    db.execute("UPDATE threads SET agent = 'claude-code' WHERE id = ?1", first);
    assertEquals(List.of(first), computers.waitingOf(ada));
  }

  /** The cap's refusal names at most three of the owner's threads, the rest counted. */
  @Test
  void theCapNamesThreeThreadsAndCountsTheRest() {
    var titles = new ArrayList<String>();
    for (var i = 0; i < 4; i++) {
      var thread = thread(ada, "c" + i, ThreadStore.Visibility.CHANNEL);
      titles.add("T c" + i);
      computers.begin(ada, thread, List.of("t-c" + i), 9, true);
    }
    db.execute("UPDATE threads SET title = '' WHERE client_id = 'c3'");
    var one = thread(ada, "c4", ThreadStore.Visibility.CHANNEL);

    var refused =
        assertThrows(
            ComputerStore.OverCap.class, () -> computers.begin(ada, one, List.of("t-c4"), 4, true));

    assertEquals(
        "You have 4 computers running: \u201cT c0\u201d, \u201cT c1\u201d, \u201cT c2\u201d and 1"
            + " more. Stop one in Workspaces first.",
        refused.getMessage());
    db.execute("UPDATE threads SET title = '' WHERE client_id = 'c0'");
    assertEquals(
        "You have 4 computers running: an untitled thread, \u201cT c1\u201d, \u201cT c2\u201d and 1"
            + " more. Stop one in Workspaces first.",
        assertThrows(
                ComputerStore.OverCap.class,
                () -> computers.begin(ada, one, List.of("t-c4"), 4, true))
            .getMessage());
  }

  /**
   * A keep is told once for the stage its task reached, recorded with the note in one transaction:
   * again for that stage says nothing; a stop leaves it said; a start, by the route's begin or seen
   * outside, or the task done again at another time, lets the next keep be told.
   */
  @Test
  void aKeepIsToldOnceUntilAStartOrAnotherStage() {
    var thread = thread(ada, "k1", ThreadStore.Visibility.CHANNEL);
    var done = Instant.parse("2026-12-01T10:00:00Z");
    assertFalse(computers.keptTold(thread, done, "Kept."), "no computer, nothing said");
    computers.begin(ada, thread, List.of("t-k1"), 4, true);
    computers.moved(thread, ComputerStore.State.STARTING, ComputerStore.State.STOPPED);
    var lastBefore = threads.thread(ada, thread).value().last().seq();

    assertTrue(computers.keptTold(thread, done, "Kept."));
    assertEquals(lastBefore + 1, threads.thread(ada, thread).value().last().seq());
    assertFalse(computers.keptTold(thread, done, "Kept."), "said once");
    assertTrue(computers.keptTold(thread, done.plusSeconds(60), "Kept."), "done again");

    computers.moved(thread, ComputerStore.State.STOPPED, ComputerStore.State.RUNNING);
    assertTrue(computers.keptTold(thread, done.plusSeconds(60), "Kept."), "started outside");
    computers.moved(thread, ComputerStore.State.RUNNING, ComputerStore.State.STOPPED);
    assertFalse(computers.keptTold(thread, done.plusSeconds(60), "Kept."), "a stop starts nothing");
    computers.begin(ada, thread, List.of("t-k1"), 4, true);
    assertTrue(computers.keptTold(thread, done.plusSeconds(60), "Kept."), "started by its owner");
  }

  /**
   * Beginning a computer is one transaction of a fixed number of statements: the thread, its
   * channel, the owner's count, the name, the row, the audience and its event, the position.
   */
  @Test
  void beginTakesAFixedNumberOfStatements() {
    var thread = thread(ada, "t1", ThreadStore.Visibility.CHANNEL);
    var before = db.statements();
    computers.begin(ada, thread, List.of("t-1"), 4, true);
    assertEquals(BEGIN_STATEMENTS, db.statements() - before);
    var up = db.statements();
    computers.begin(ada, thread, List.of("t-1"), 4, true);
    assertEquals(BEGIN_UP_STATEMENTS, db.statements() - up);
  }

  static final long BEGIN_STATEMENTS = 10;
  static final long BEGIN_UP_STATEMENTS = 5;

  private String thread(String owner, String clientId, ThreadStore.Visibility visibility) {
    return threads
        .createThread(owner, channelId, clientId, "T " + clientId, "hi", visibility, List.of())
        .value()
        .id();
  }
}
