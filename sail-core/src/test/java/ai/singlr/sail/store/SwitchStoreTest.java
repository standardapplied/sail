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
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.identity.Actor;
import java.time.Clock;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * What the switch to channels writes and records (V8, rules 6 to 12): a project's channel made,
 * linked or kept once, its people joined; a workspace's private thread made once, its note first,
 * its computer shared; each told to its own audience; nothing twice, nothing deleted.
 */
class SwitchStoreTest {

  private static final Instant AT = Instant.parse("2026-12-14T10:00:00Z");

  /** When {@link HeldProjects} catalogues a project. */
  private static final Instant HELD_AT = Instant.parse("2026-01-01T00:00:00Z");

  private static final String NOTE =
      "Your workspace try from before channels. Its Terminal and Files are here.";

  private Sqlite db;
  private Clock savedClock;
  private final List<StreamLog.Event> told = new ArrayList<>();
  private final List<StreamLog.Audience> audiences = new ArrayList<>();
  private ChannelStore channels;
  private ThreadStore threads;
  private SwitchStore store;
  private String ada;
  private String bob;
  private String cyd;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var fdes = new FdeStore(db);
    var log =
        new StreamLog(
            db,
            (event, audience) -> {
              told.add(event);
              audiences.add(audience);
            });
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    store = new SwitchStore(db, log, InstantSource.fixed(AT));
    ada = fdes.add("ada", "Ada", "ada@example.com", "admin").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    cyd = fdes.add("cyd", "Cyd", "cyd@example.com", "viewer").id();
    HeldProjects.hold(db, "app", "web");
  }

  @AfterEach
  void tearDown() {
    db.close();
    DateTimeUtils.clock = savedClock;
  }

  /**
   * A project with no channel is made one by its creator, named like it, and the people given join
   * it, each told: the creator {@code channel.added}, each other {@code channel.added} and the
   * channel {@code member.added}. Made again, nothing is written.
   */
  @Test
  void aProjectIsMadeAChannelOnceWithItsPeople() {
    var made = store.channel("app", List.of("app", "app-2"), ada, List.of(ada, bob, cyd));

    assertEquals(SwitchStore.Way.MADE, made.way());
    assertEquals("app", made.name());
    assertEquals(2, made.joined());
    assertEquals(0, made.unjoined());
    assertTrue(made.channel());
    assertEquals(
        List.of(
            "channel.added>" + ada,
            "channel.added>" + bob,
            "member.added>",
            "channel.added>" + cyd,
            "member.added>"),
        events());
    assertEquals(Optional.of(made.channelId()), linkOf("app"));
    assertEquals(
        Set.of(ada, bob, cyd),
        Set.copyOf(
            db.query(
                "SELECT member_id FROM channel_members WHERE channel_id = ?1",
                row -> row.text(0),
                made.channelId())));
    told.clear();

    var again = store.channel("app", List.of("app"), bob, List.of(ada, bob, cyd));

    assertEquals(
        new SwitchStore.Channeled("app", SwitchStore.Way.SWITCHED, made.channelId(), "app", 0, 0),
        again);
    assertEquals(List.of(), told, "made again, nothing is written");
    assertEquals(
        Map.of("app", new SwitchStore.Recorded(made.channelId(), "app")), store.switchedProjects());
  }

  /**
   * A channel named like the project that 1019 left unlinked is linked (rule 6); one linked to
   * another project, or a cut name held by any channel, is passed over for the next name.
   */
  @Test
  void anUnlinkedNamesakeIsLinkedAndAHeldNameIsPassedOver() {
    var namesake = channels.createChannel(bob, "ch-app", "app").value();
    var linked = store.channel("app", List.of("app", "app-2"), ada, List.of(ada));
    assertEquals(SwitchStore.Way.LINKED, linked.way());
    assertEquals(namesake.id(), linked.channelId());
    assertEquals(1, linked.joined(), "ada joins the channel bob made");

    channels.createChannel(bob, "ch-web-2", "web-2");
    var renamed = channels.createChannel(bob, "ch-web", "web").value();
    new EnvironmentStore(db, new StreamLog(db, StreamLog.Listener.NONE), InstantSource.fixed(AT))
        .link(renamed.id(), "app-old");
    var numbered = store.channel("web", List.of("web", "web-2", "web-3"), bob, List.of(bob));
    assertEquals(SwitchStore.Way.MADE, numbered.way());
    assertEquals("web-3", numbered.name());
    assertEquals(0, numbered.joined(), "the creator, bob, is a member already");
  }

  /**
   * A project that is a channel's Environment already keeps that channel, and its people join it;
   * one whose every name is held, or whose creator is not active, is no channel yet, nothing
   * written.
   */
  @Test
  void aHeldChannelIsKeptAndAProjectWithNoNameOrCreatorWaits() {
    var held = channels.createChannel(bob, "ch-x", "elsewhere").value();
    new EnvironmentStore(db, new StreamLog(db, StreamLog.Listener.NONE), InstantSource.fixed(AT))
        .link(held.id(), "app");
    var kept = store.channel("app", List.of("app"), ada, List.of(ada, bob));
    assertEquals(
        new SwitchStore.Channeled("app", SwitchStore.Way.HELD, held.id(), "elsewhere", 1, 0), kept);

    var taken = channels.createChannel(bob, "ch-web", "web").value();
    new EnvironmentStore(db, new StreamLog(db, StreamLog.Listener.NONE), InstantSource.fixed(AT))
        .link(taken.id(), "other");
    var unnamed = store.channel("web", List.of("web"), ada, List.of(ada));
    assertEquals(
        new SwitchStore.Channeled("web", SwitchStore.Way.NO_NAME, null, null, 0, 0), unnamed);
    assertFalse(unnamed.channel());
    var gone = store.channel("web", List.of("web-z"), "fde_nobody", List.of(ada));
    assertEquals(SwitchStore.Way.NO_CREATOR, gone.way());
    assertEquals(Set.of("app"), store.switchedProjects().keySet(), "only the kept one is recorded");
    assertThrows(
        IllegalArgumentException.class, () -> store.channel("web", List.of(), ada, List.of()));
  }

  /** A channel the switch made that was deleted since is recorded with no name. */
  @Test
  void aRecordedChannelDeletedSinceHasNoName() {
    var made = store.channel("app", List.of("app"), ada, List.of());
    db.execute("DELETE FROM channels WHERE id = ?1", made.channelId());

    assertEquals(
        Map.of("app", new SwitchStore.Recorded(made.channelId(), null)), store.switchedProjects());
  }

  /** A full channel takes no more people: those left out are counted, and the rest is written. */
  @Test
  void aFullChannelCountsWhoCouldNotJoin() {
    var fdes = new FdeStore(db);
    var many = new ArrayList<String>();
    for (var i = 0; i < MessagingLimits.MEMBERS_MAX + 1; i++) {
      many.add(fdes.add("p" + i, "P" + i, "p" + i + "@example.com", "member").id());
    }

    var made = store.channel("app", List.of("app"), ada, many);

    assertEquals(MessagingLimits.MEMBERS_MAX - 1, made.joined());
    assertEquals(2, made.unjoined());
    assertEquals(Set.of("app"), store.switchedProjects().keySet());
  }

  /**
   * A workspace becomes its owner's private thread once: restricted to them, Sail's note its first
   * and only message, unread for them, its computer the workspace, shared, in the state Incus said;
   * told to the owner alone, the thread then its note. Converted again, nothing is written.
   */
  @Test
  void aWorkspaceBecomesItsOwnersPrivateThreadOnce() {
    var channel = store.channel("app", List.of("app"), ada, List.of(ada, bob)).channelId();
    told.clear();
    audiences.clear();
    var conversion =
        new SwitchStore.Conversion("app", "try", bob, "try", NOTE, ComputerStore.State.STOPPED);

    assertEquals(Optional.empty(), store.refusal(conversion));
    var converted = store.convert(conversion);

    assertEquals(SwitchStore.Outcome.MADE, converted.outcome());
    var thread = threads.thread(bob, converted.threadId()).value();
    assertEquals(channel, thread.channelId());
    assertEquals("try", thread.title());
    assertEquals(ThreadStore.Visibility.RESTRICTED, thread.visibility());
    assertEquals(bob, thread.ownerId());
    assertEquals(List.of(bob), thread.participants());
    assertNull(thread.agent());
    assertEquals(new ThreadStore.LastMessage(1L, "sail", NOTE, AT), thread.last());
    assertEquals(0L, thread.lastReadSeq(), "the note is news to its owner");
    assertEquals(
        new ThreadStore.Computer(
            "app",
            "try",
            ComputerStore.State.STOPPED,
            null,
            AT,
            true,
            null,
            null,
            null,
            null,
            0,
            false),
        thread.computer());
    var note = new ThreadMessages(db, new StreamLog(db, StreamLog.Listener.NONE));
    var page = note.messages(bob, converted.threadId(), null, 50).value().messages();
    assertEquals(1, page.size());
    assertEquals(ThreadMessages.MessageKind.NOTE, page.getFirst().kind());
    assertEquals(NOTE, page.getFirst().text());
    assertEquals("sail", page.getFirst().authorId());
    assertEquals(List.of("thread.added>", "message.added>", "counts.changed>" + bob), events());
    assertEquals(
        List.of(List.of(bob), List.of(bob)),
        audiences.subList(0, 2).stream().map(StreamLog.Audience::participants).toList(),
        "told to the owner alone");
    assertEquals(StreamLog.Audience.personOnly(bob), audiences.get(2));
    assertThrows(MessagingNotFoundException.class, () -> threads.thread(ada, converted.threadId()));
    assertTrue(
        new ChannelStore(db, new StreamLog(db, StreamLog.Listener.NONE))
            .me(bob)
            .value()
            .channels()
            .getFirst()
            .unread());
    told.clear();

    assertEquals(
        new SwitchStore.Converted(SwitchStore.Outcome.SWITCHED, converted.threadId()),
        store.convert(conversion));
    assertEquals(Optional.of(SwitchStore.Outcome.SWITCHED), store.refusal(conversion));
    assertEquals(List.of(), told);
    assertEquals(Set.of(new SwitchStore.Switched("app", "try")), store.switchedWorkspaces());
  }

  /**
   * A workspace already shared by one of its owner's threads still gets its own private thread
   * (rule 11): two shared computers of one workspace are allowed.
   */
  @Test
  void aWorkspaceSharedByAThreadGetsItsOwnThreadToo() {
    var channel = store.channel("app", List.of("app"), ada, List.of(ada, bob)).channelId();
    var older =
        threads
            .createThread(bob, channel, "t1", "Older", "Hi.", ThreadStore.Visibility.CHANNEL, null)
            .value()
            .id();
    db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
            + " VALUES (?1, 'app', 'try', 'running', 1, ?2)",
        older,
        AT);

    var converted =
        store.convert(
            new SwitchStore.Conversion(
                "app", "try", bob, "try", NOTE, ComputerStore.State.RUNNING));

    assertEquals(SwitchStore.Outcome.MADE, converted.outcome());
    assertEquals(
        2L,
        db.queryOne(
                "SELECT COUNT(*) FROM thread_computers WHERE project = 'app' AND workspace = 'try'"
                    + " AND shared = 1",
                row -> row.integer(0))
            .orElseThrow());
  }

  /**
   * A workspace whose project is no channel the switch made, or whose owner is not an active member
   * of it, is refused, nothing written.
   */
  @Test
  void aWorkspaceOfNoChannelOrOfNoMemberIsRefused() {
    var conversion =
        new SwitchStore.Conversion("app", "try", cyd, "try", NOTE, ComputerStore.State.RUNNING);
    assertEquals(Optional.of(SwitchStore.Outcome.NO_CHANNEL), store.refusal(conversion));
    assertEquals(
        new SwitchStore.Converted(SwitchStore.Outcome.NO_CHANNEL, null), store.convert(conversion));

    store.channel("app", List.of("app"), ada, List.of(ada));
    assertEquals(Optional.of(SwitchStore.Outcome.NOT_A_MEMBER), store.refusal(conversion));
    assertEquals(
        new SwitchStore.Converted(SwitchStore.Outcome.NOT_A_MEMBER, null),
        store.convert(conversion));
    assertEquals(Set.of(), store.switchedWorkspaces());
    assertThrows(
        IllegalArgumentException.class,
        () -> new SwitchStore.Conversion("app", "try", " ", "try", NOTE, null));
  }

  /**
   * A database made fresh at this release crossed holding no project, so the switch is settled from
   * the start; one that crossed holding projects is not, until it is settled, once.
   */
  @Test
  void settledIsRecordedOnce() {
    assertTrue(store.settled(), "a fresh database has nothing to convert");
    assertEquals(Map.of(), store.crossing().orElseThrow().projects());
    Crossings.crossed(db, AT);
    assertFalse(store.settled());
    assertEquals(
        new SwitchStore.Crossing(AT, Map.of("app", HELD_AT, "web", HELD_AT)),
        store.crossing().orElseThrow());
    assertTrue(store.crossing().orElseThrow().holds("app", HELD_AT));
    assertFalse(store.crossing().orElseThrow().holds("app", AT), "made again since");
    assertFalse(store.crossing().orElseThrow().holds("app", null));

    store.settle();
    store.settle();

    assertTrue(store.settled());
    assertEquals(
        1L,
        db.queryOne("SELECT COUNT(*) FROM switch_settled", row -> row.integer(0)).orElseThrow());
  }

  /**
   * A rename of a project that crossed moves what the switch recorded of it, in the rename's
   * transaction: it still crossed under its new name, made when the catalog made its new row, and
   * its channel and threads stay made; one destroyed and made again under its name did not cross.
   */
  @Test
  void aRenameMovesTheSwitchsRecordsAndARemadeProjectDidNotCross() {
    Crossings.crossed(db, AT);
    var made = store.channel("app", List.of("app"), ada, List.of(ada, bob)).channelId();
    store.convert(
        new SwitchStore.Conversion("app", "try", bob, "try", NOTE, ComputerStore.State.RUNNING));
    var projects = new ProjectStore(db);

    Actor.run(Actor.system(), () -> projects.rename("app", "app2", TestDefinitions.named("app2")));

    var renamed = projects.findByName("app2").orElseThrow();
    assertTrue(store.crossing().orElseThrow().holds("app2", renamed.createdAt()));
    assertFalse(store.crossing().orElseThrow().projects().containsKey("app"));
    assertEquals(Map.of("app2", new SwitchStore.Recorded(made, "app")), store.switchedProjects());
    assertEquals(Set.of(new SwitchStore.Switched("app2", "try")), store.switchedWorkspaces());

    Actor.run(Actor.system(), () -> projects.delete("web"));
    DateTimeUtils.clock = Clock.fixed(AT.plusSeconds(60), ZoneOffset.UTC);
    Actor.run(Actor.system(), () -> projects.create(TestDefinitions.named("web")));
    assertFalse(
        store
            .crossing()
            .orElseThrow()
            .holds("web", projects.findByName("web").orElseThrow().createdAt()),
        "a project made again under the name that crossed is not the one that crossed");
  }

  private List<String> events() {
    return told.stream()
        .map(
            event -> event.type().wire() + ">" + (event.personId() == null ? "" : event.personId()))
        .toList();
  }

  private Optional<String> linkOf(String project) {
    return db.queryOne(
        "SELECT channel_id FROM channel_environments WHERE project = ?1",
        row -> row.text(0),
        project);
  }
}
