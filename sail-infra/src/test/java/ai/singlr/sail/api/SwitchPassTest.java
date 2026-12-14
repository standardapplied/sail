/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerManager;
import ai.singlr.sail.engine.ContainerState;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.Crossings;
import ai.singlr.sail.store.EnvironmentStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.SwitchStore;
import ai.singlr.sail.store.ThreadStore;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.time.Clock;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * The switch to channels as a pass decides it (V8, rules 6 to 14), over a real database and a
 * scripted box: which projects become channels with whom, which workspaces become whose private
 * threads, what waits for the next pass, and when the switch is settled; run twice, restarted
 * midway, with Incus down or listing a workspace with none of its keys.
 */
class SwitchPassTest {

  private static final Instant AT = Instant.parse("2026-12-14T10:00:00Z");
  private static final String LONG = "a".repeat(65);

  /** When Incus made a workspace the box held as it crossed into this release. */
  private static final String BEFORE = "2026-12-01T08:00:00.123456789Z";

  private Sqlite db;
  private Clock savedClock;
  private FdeStore fdes;
  private ThreadStore threads;
  private RoleRule roles;
  private FakeBox box;
  private final List<String> logged = new ArrayList<>();
  private String ada;
  private String bob;
  private String cyd;
  private String dee;
  private String eve;
  private String fay;

  /**
   * A box with projects {@code app} (made by bob) and {@code web} (made by someone gone), and its
   * people: ada an admin, bob a member of every project, cyd a viewer, dee a member granted {@code
   * app} alone, eve a member granted nothing, fay disabled.
   */
  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    fdes = new FdeStore(db);
    threads = new ThreadStore(db, new StreamLog(db, StreamLog.Listener.NONE));
    roles = new RoleRule(SyncConfig::unset, fdes);
    box = new FakeBox();
    ada = fdes.add("ada", "Ada", "ada@example.com", "admin").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    cyd = fdes.add("cyd", "Cyd", "cyd@example.com", "viewer").id();
    dee = fdes.add("dee", "Dee", "dee@example.com", "member").id();
    eve = fdes.add("eve", "Eve", "eve@example.com", "member").id();
    fay = fdes.add("fay", "Fay", "fay@example.com", "member").id();
    fdes.restrict("dee");
    fdes.grant("dee", "app");
    fdes.restrict("eve");
    db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?1", fay);
    HeldProjects.hold(db, "app", "web");
    db.execute("UPDATE projects SET created_by = 'bob' WHERE name = 'app'");
    Crossings.crossed(db, AT);
  }

  @AfterEach
  void tearDown() {
    db.close();
    DateTimeUtils.clock = savedClock;
  }

  /**
   * Every project becomes a channel joined by every active person who could see it (rule 7):
   * admins, members of every project, members granted it, viewers; not a member granted another
   * project, nor anyone disabled. Its creator makes it while active, else the first admin (rule 8).
   */
  @Test
  void everyProjectBecomesAChannelOfEveryoneWhoCouldSeeIt() {
    pass().pass();

    var app = channel("app");
    var web = channel("web");
    assertEquals(Set.of(ada, bob, cyd, dee), members(app));
    assertEquals(Set.of(ada, bob, cyd), members(web));
    assertEquals(bob, creator(app), "its creator made it");
    assertEquals(ada, creator(web), "its creator is gone, so the first admin made it");
    assertEquals(
        List.of(
            "Project app is now channel app: 3 people joined it.",
            "Project web is now channel web: 2 people joined it."),
        logged);
  }

  /**
   * A channel someone made by hand and named like a project, left unlinked by 1019, becomes the
   * project's channel (rule 6), said on the log. Only its active members, and those rule 7 makes
   * members, reach the project: one who left it and could not see the project is not brought back;
   * one who left it and could see the project joins again, as rule 7 makes everyone who could.
   */
  @Test
  void aHandMadeNamesakeIsLinkedAndOnlyThoseWhoCouldSeeTheProjectAreBroughtBack() {
    var channels = new ChannelStore(db, log());
    var handMade = channels.createChannel(bob, "ch-app", "app").value().id();
    channels.addMember(bob, handMade, eve);
    channels.removeMember(eve, handMade, eve);
    channels.addMember(bob, handMade, cyd);
    channels.removeMember(cyd, handMade, cyd);

    pass().pass();

    assertEquals(handMade, channel("app"));
    assertEquals(Set.of(ada, bob, cyd, dee), members(handMade));
    assertTrue(
        logged.contains(
            "Channel app was named like project app and not linked to it: it is that project's"
                + " channel now: 3 people joined it."),
        logged::toString);
  }

  /**
   * A project's creator who could no longer see it (granted nothing now) does not create its
   * channel, since its creator joins it and membership is the grant: the first admin does.
   */
  @Test
  void aCreatorWhoCannotSeeTheProjectDoesNotCreateItsChannel() {
    db.execute("UPDATE projects SET created_by = 'eve' WHERE name = 'app'");

    pass().pass();

    assertEquals(ada, creator(channel("app")));
    assertFalse(members(channel("app")).contains(eve));
  }

  /**
   * The switch converts only what the box held as its database crossed into this release: a project
   * catalogued since never becomes a channel by it, and a workspace Incus made since never becomes
   * a thread by it; one whose making Incus does not say waits.
   */
  @Test
  void onlyWhatTheBoxHeldAsItCrossedIsConverted() {
    HeldProjects.hold(db, "later");
    var madeSince =
        new BoxInstances.Instance(
            info("app-new", true),
            "container",
            "tank",
            workspace("app", "new", bob, Map.of(), true).config(),
            "2026-12-14T10:00:00.001Z",
            null);
    var undated =
        new BoxInstances.Instance(
            info("app-odd", true),
            "container",
            "tank",
            workspace("app", "odd", bob, Map.of(), true).config(),
            "not a time",
            null);
    box.list(madeSince, workspace("later", "w", bob, Map.of(), true));
    var pass = pass();

    pass.pass();
    pass.pass();
    pass.pass();

    assertTrue(pass.settled());
    assertEquals(
        List.of(),
        db.query(
            "SELECT channel_id FROM channel_environments WHERE project = 'later'",
            row -> row.text(0)));
    assertEquals(List.of(), threadsOf(bob));

    box.list(undated);
    var waiting = pass();
    db.execute("DELETE FROM switch_settled");
    waiting.pass();
    waiting.pass();
    assertFalse(waiting.settled());
    assertTrue(
        logged.contains(
            "Incus does not say when workspace odd of app was created: it is read again at the"
                + " next pass."),
        logged::toString);
  }

  /**
   * A database that records no crossing cannot say what the box held: nothing is converted, the
   * switch is never settled on that absence, and the log says so once.
   */
  @Test
  void aDatabaseThatRecordsNoCrossingIsNeverSettled() {
    box.list(workspace("app", "try", bob, Map.of(), true));
    db.execute("DELETE FROM switch_crossing");
    var uncrossed = pass();

    uncrossed.pass();
    uncrossed.pass();
    uncrossed.pass();

    assertFalse(uncrossed.settled());
    assertEquals(0L, count("switch_settled"));
    assertEquals(0L, count("channels"));
    assertEquals(List.of(SwitchPass.UNCROSSED), logged);
  }

  /**
   * A project renamed before the switch reaches it is still the one that crossed: it becomes a
   * channel under its new name, its workspaces their owners' threads; one destroyed and made again
   * under its name is not, and its workspaces stay as they are, said of no catalog.
   */
  @Test
  void aRenamedProjectIsStillConvertedAndARemadeOneIsNot() {
    box.down = new IOException("not yet");
    pass().pass();
    var projects = new ProjectStore(db);
    Actor.run(Actor.system(), () -> projects.rename("app", "app2", TestDefinitions.named("app2")));
    Actor.run(Actor.system(), () -> projects.delete("web"));
    DateTimeUtils.clock = Clock.fixed(AT.plusSeconds(60), ZoneOffset.UTC);
    Actor.run(Actor.system(), () -> projects.create(TestDefinitions.named("web")));
    box.down = null;
    box.list(
        workspace("app2", "try", bob, Map.of(), true), workspace("web", "w", bob, Map.of(), true));
    logged.clear();

    var pass = pass();
    pass.pass();
    pass.pass();
    pass.pass();

    assertEquals("app2", name(channel("app2")));
    assertEquals(
        List.of(),
        db.query(
            "SELECT channel_id FROM channel_environments WHERE project = 'web'",
            row -> row.text(0)));
    assertEquals(1, threadsOf(bob).size(), "app2's workspace alone");
    assertTrue(pass.settled());
    assertFalse(
        logged.stream().anyMatch(line -> line.contains("not in this box's catalog")),
        logged::toString);
  }

  /**
   * When a workspace was made is Sail's own stamp when it carries one, else what Incus says; one
   * deleted and made again under its name between the list and its lock is read again, not
   * converted on the old one's date.
   */
  @Test
  void aWorkspaceIsDatedBySailsStampAndReadAgainWhenRemade() {
    var stamped =
        new BoxInstances.Instance(
            info("app-try", true),
            "container",
            "tank",
            workspace("app", "try", bob, Map.of(Workspaces.CREATED_KEY, "1764576000000"), true)
                .config(),
            "2999-01-01T00:00:00Z",
            null);
    assertEquals(
        Optional.of(Instant.ofEpochMilli(1764576000000L)), SwitchWorkspaces.madeAt(stamped));
    var stampedSince =
        new BoxInstances.Instance(
            info("app-new", true),
            "container",
            "tank",
            workspace("app", "new", bob, Map.of(Workspaces.CREATED_KEY, "1800000000000"), true)
                .config(),
            BEFORE,
            null);
    box.list(stamped, stampedSince);
    var remade =
        new BoxInstances.Instance(
            info("app-try", true),
            "container",
            "tank",
            workspace("app", "try", bob, Map.of(Workspaces.CREATED_KEY, "1764576000001"), true)
                .config(),
            BEFORE,
            null);
    box.again.put("app-try", Optional.of(remade));
    var pass = pass();

    pass.pass();
    assertEquals(List.of(), threadsOf(bob), "made again since the list: read again");

    box.again.remove("app-try");
    pass.pass();
    assertEquals(1, threadsOf(bob).size(), "Sail's stamp says before, whatever Incus says");
    assertEquals(1L, count("switched_workspaces"), "the one stamped since is not converted");
  }

  /**
   * A box whose database was made fresh at this release crossed holding nothing: the switch is
   * settled at once and reads nothing, whatever is catalogued or made later.
   */
  @Test
  void aFreshBoxIsSettledAtOnceAndConvertsNothing() throws Exception {
    try (var fresh = Sqlite.openMemory()) {
      new SchemaManager(fresh).migrate();
      HeldProjects.hold(fresh, "app");
      box.list(workspace("app", "try", bob, Map.of(), true));
      var store = new SwitchStore(fresh, log(), InstantSource.fixed(AT));
      assertTrue(store.settled());

      try (var started =
          new SwitchPass(store, new ProjectStore(fresh), fdes, this::person, box, logged::add)
              .start()) {
        assertEquals(0, box.reads, "a settled switch reads nothing");
      }
      assertEquals(
          0L, fresh.queryOne("SELECT COUNT(*) FROM channels", row -> row.integer(0)).orElseThrow());
    }
  }

  /**
   * A whole workspace of an active owner becomes their private thread in its project's channel,
   * with Sail's one note (rule 12) and the workspace its shared computer in the state Incus says
   * (rule 10); run again, and restarted, nothing is made twice; settled after two passes that found
   * nothing to do, and a start once settled runs nothing.
   */
  @Test
  void aWorkspaceBecomesItsOwnersThreadOnceAndTheSwitchSettles() throws Exception {
    box.list(workspace("app", "try", bob, Map.of(), true));

    var pass = pass();
    pass.pass();

    var thread = only(bob);
    assertEquals("try", thread.title());
    assertEquals(ThreadStore.Visibility.RESTRICTED, thread.visibility());
    assertEquals(List.of(bob), thread.participants());
    assertEquals(
        "Your workspace try from before channels. Its Terminal and Files are here.",
        thread.last().text());
    assertTrue(thread.computer().shared());
    assertEquals(ComputerStore.State.RUNNING, thread.computer().state());
    assertTrue(
        logged.contains("Workspace try of app is now a private thread of bob in channel app."),
        logged::toString);

    pass.pass();
    assertFalse(pass.settled(), "one pass that found nothing is not enough");
    var restarted = pass();
    restarted.pass();
    restarted.pass();

    assertEquals(1, threadsOf(bob).size(), "nothing is made twice");
    assertTrue(restarted.settled());
    assertTrue(new SwitchStore(db, log(), InstantSource.fixed(AT)).settled());
    assertTrue(logged.contains(SwitchPass.SETTLED));
    restarted.pass();
    var reads = box.reads;
    try (var stopped = pass().start()) {
      assertEquals(reads, box.reads, "a settled switch reads nothing");
    }
  }

  /**
   * A spec workspace becomes its owner's thread with its spec label taken off first (rule 9); one
   * whose label stays on is converted once it comes off.
   */
  @Test
  void aSpecWorkspaceLosesItsSpecLabelThenBecomesAThread() {
    box.list(workspace("app", "fix", bob, Map.of(BoxInstances.SPEC_KEY, "fix-login"), false));
    box.unspecFails = true;

    var pass = pass();
    pass.pass();

    assertEquals(List.of(), threadsOf(bob), "no thread while its label is on");
    assertTrue(
        logged.contains(
            "Workspace app-fix is left for the next pass: the label could not be written"),
        logged::toString);

    box.unspecFails = false;
    pass.pass();

    assertEquals(List.of("app-fix"), box.unspecced);
    assertEquals(ComputerStore.State.STOPPED, only(bob).computer().state());
  }

  /**
   * A workspace with no owner, one whose owner is disabled, one a thread owns as its own computer,
   * a template and a copy change nothing; neither does one whose owner is not a member of the
   * channel (granted another project), which is said.
   */
  @Test
  void workspacesThatAreNoOnesOrNoMembersStayAsTheyAre() {
    var nobodys = workspace("app", "old", null, Map.of(), true);
    var handOnly =
        new BoxInstances.Instance(
            info("app-hand", true),
            "container",
            "tank",
            Map.of(
                BoxInstances.PROJECT_KEY,
                "app",
                BoxInstances.WORKSPACE_KEY,
                "hand",
                BoxInstances.READY_KEY,
                "1",
                BoxInstances.OWNER_KEY,
                "bob"),
            null,
            null);
    var disabled = workspace("app", "gone", fay, Map.of(), true);
    var threadsOwn =
        workspace("app", "t-1234abcd", bob, Map.of(BoxInstances.THREAD_KEY, "th"), true);
    var template =
        new BoxInstances.Instance(
            info("app--tmpl", false),
            "container",
            "tank",
            Map.of(BoxInstances.TEMPLATE_OF_KEY, "app"),
            null,
            null);
    var notMember = workspace("web", "side", dee, Map.of(), true);
    box.list(nobodys, handOnly, disabled, threadsOwn, template, notMember);

    var pass = pass();
    pass.pass();
    pass.pass();
    pass.pass();

    assertEquals(0L, count("threads"));
    assertTrue(pass.settled(), "nothing waits for anything");
    assertTrue(
        logged.containsAll(
            List.of(
                "Workspace gone of app stays as it is: its owner is not an active person here.",
                "Workspace side of web stays as it is: its owner dee is not a member of channel"
                    + " web.")),
        logged::toString);
    assertEquals(List.of(), box.unspecced);
  }

  /**
   * A workspace already shared by one of its owner's threads gets its own private thread too (rule
   * 11).
   */
  @Test
  void aWorkspaceBackingAThreadGetsItsOwnThreadToo() {
    pass().pass();
    var older =
        threads
            .createThread(
                bob, channel("app"), "t1", "Older", "Hi.", ThreadStore.Visibility.CHANNEL, null)
            .value()
            .id();
    db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
            + " VALUES (?1, 'app', 'try', 'running', 1, ?2)",
        older,
        AT);
    box.list(workspace("app", "try", bob, Map.of(), true));

    pass().pass();

    assertEquals(1, threadsOf(bob).size(), "its own private thread, beside the older one");
    assertEquals(
        2L,
        db.queryOne(
                "SELECT COUNT(*) FROM thread_computers WHERE workspace = 'try' AND shared = 1",
                row -> row.integer(0))
            .orElseThrow());
  }

  /**
   * Incus that does not answer changes nothing, not even a channel, and the pass is tried again;
   * once it answers, the switch goes on.
   */
  @Test
  void incusDownChangesNothingAndTheNextPassGoesOn() {
    box.down = new IOException("incus list failed: connection refused");
    box.list(workspace("app", "try", bob, Map.of(), true));
    var pass = pass();

    pass.pass();
    pass.pass();
    pass.pass();

    assertEquals(0L, count("channels"));
    assertFalse(pass.settled());
    assertEquals(
        List.of(
            "Projects become channels once Incus answers: incus list failed: connection refused"),
        logged);

    box.down = null;
    pass.pass();

    assertEquals(1, threadsOf(bob).size());
  }

  /**
   * An instance Incus lists with none of its keys, as it does while another change holds it, is no
   * one's thread and holds the switch from settling; one that the read under its lock finds
   * changed, or keyless, or whose lock is another's, waits too. Read whole, it is converted.
   */
  @Test
  void aKeylessOrChangedReadConvertsNothingAndWaits() {
    var keyless =
        new BoxInstances.Instance(info("app-try", false), null, null, Map.of(), null, null);
    box.list(keyless);
    var pass = pass();

    pass.pass();
    pass.pass();
    pass.pass();

    assertFalse(pass.settled(), "a keyless instance may be a workspace mid-change");
    assertTrue(
        logged.contains(
            "Incus lists instance app-try with none of its keys, as it does while another change"
                + " holds it: it is read again at the next pass."),
        logged::toString);

    var whole = workspace("app", "try", bob, Map.of(), true);
    box.list(whole);
    box.again.put("app-try", Optional.of(keyless));
    pass.pass();
    box.again.put("app-try", Optional.of(workspace("app", "try", eve, Map.of(), true)));
    pass.pass();
    box.again.put("app-try", Optional.empty());
    pass.pass();
    box.again.remove("app-try");
    box.busy = true;
    pass.pass();
    assertEquals(List.of(), threadsOf(bob), "nothing is acted on that is not read whole twice");
    assertFalse(pass.settled());

    box.busy = false;
    pass.pass();

    assertEquals(1, threadsOf(bob).size());
  }

  /** A workspace not whole yet waits for the next pass, and holds the switch from settling. */
  @Test
  void aWorkspaceNotWholeYetWaits() {
    box.list(
        new BoxInstances.Instance(
            info("app-new", false),
            "container",
            "tank",
            Map.of(
                BoxInstances.PROJECT_KEY, "app",
                BoxInstances.WORKSPACE_KEY, "new",
                BoxInstances.OWNER_KEY, "bob",
                BoxInstances.OWNER_ID_KEY, bob),
            BEFORE,
            null));
    var pass = pass();

    pass.pass();
    pass.pass();

    assertFalse(pass.settled());
    assertEquals(List.of(), threadsOf(bob));
    assertTrue(
        logged.contains(
            "Workspace new of app is not whole yet: it becomes its owner's thread once it is."),
        logged::toString);
  }

  /**
   * A project named like a channel another project's Environment is gets the next numbered name;
   * one longer than a channel's 64 characters is cut; one that cannot name a channel gets none;
   * each is said. A workspace of a project the catalog does not hold stays as it is.
   */
  @Test
  void namesThatClashAreNumberedTooLongAreCutAndUnnameableAreLeft() {
    var other = new ChannelStore(db, log()).createChannel(ada, "ch-x", "web").value();
    new EnvironmentStore(db, log(), InstantSource.fixed(AT)).link(other.id(), "elsewhere");
    HeldProjects.hold(db, LONG, "Upper");
    Crossings.crossed(db, AT);
    box.list(workspace("gone", "w", bob, Map.of(), true));

    var pass = pass();
    pass.pass();
    pass.pass();
    pass.pass();

    assertEquals("a".repeat(64), name(channel(LONG)));
    assertEquals("web-2", name(channel("web")));
    assertTrue(pass.settled());
    assertTrue(
        logged.containsAll(
            List.of(
                "Project "
                    + LONG
                    + "'s name is longer than a channel's 64 characters, so it is now channel "
                    + "a".repeat(64)
                    + ": 2 people joined it.",
                "Project web's name is another channel's, so it is now channel web-2: 2 people"
                    + " joined it.",
                "Project Upper gets no channel: its name cannot name one (a channel's name is"
                    + " lowercase letters, digits and hyphens).",
                "Workspace w of gone stays as it is: its project is not in this box's catalog.")),
        logged::toString);
  }

  /**
   * A project whose every offered name is held is never a channel; one with no one to make it waits
   * and holds the switch from settling.
   */
  @Test
  void aProjectWithNoNameIsLeftAndOneWithNoCreatorWaits() {
    var named = new ChannelStore(db, log());
    var environments = new EnvironmentStore(db, log(), InstantSource.fixed(AT));
    for (var name : SwitchChannels.names("web")) {
      environments.link(named.createChannel(ada, "c-" + name, name).value().id(), "x-" + name);
    }
    var pass = pass();
    pass.pass();
    assertTrue(
        logged.contains("Project web gets no channel: every name offered for it is another's."),
        logged::toString);

    db.execute("UPDATE fdes SET role = 'member' WHERE id = ?1", ada);
    db.execute("UPDATE projects SET created_by = 'nobody' WHERE name = 'app'");
    logged.clear();
    var waiting = pass();
    waiting.pass();
    waiting.pass();
    waiting.pass();

    assertFalse(waiting.settled());
    assertEquals(
        List.of(
            "Project web gets no channel yet: its creator is not active here, and the box has no"
                + " active admin to create it."),
        logged);
  }

  /** A pass that fails is said, and decides nothing; one interrupted keeps the interrupt. */
  @Test
  void aFailedOrInterruptedPassDecidesNothing() {
    db.execute("DROP TABLE switched_workspaces");
    var pass = pass();
    pass.pass();
    pass.pass();
    assertFalse(pass.settled());
    assertTrue(
        logged.stream().anyMatch(line -> line.startsWith("The pass is left for the next: ")),
        logged::toString);

    box.down = new InterruptedException("stop");
    pass.pass();
    assertTrue(Thread.interrupted(), "the interrupt is kept");
    assertFalse(pass.settled());
  }

  /**
   * A workspace whose lock cannot be taken, or whose wait for it is interrupted, is left for the
   * next pass, the interrupt kept.
   */
  @Test
  void aWorkspaceWhoseLockFailsIsLeftForTheNextPass() {
    box.list(workspace("app", "try", bob, Map.of(), true));
    box.lockFails = new InterruptedException("stop");
    var pass = pass();

    pass.pass();

    assertTrue(Thread.interrupted(), "the interrupt is kept");
    box.lockFails = new IOException("the lock file is gone");
    pass.pass();
    assertEquals(List.of(), threadsOf(bob));
    assertTrue(
        logged.contains("Workspace app-try is left for the next pass: the lock file is gone"),
        logged::toString);
    assertFalse(pass.settled());
  }

  /**
   * The first pass runs at the start, then one each minute; the server's log says each line with
   * the switch's mark.
   */
  @Test
  void theFirstPassRunsAtTheStart() throws Exception {
    try (var started = pass().start()) {
      assertEquals(1, box.reads);
    }
    var err = new ByteArrayOutputStream();
    var saved = System.err;
    System.setErr(new PrintStream(err, true, StandardCharsets.UTF_8));
    try {
      SwitchPass.onTheServerLog("a line");
    } finally {
      System.setErr(saved);
    }
    assertEquals("  [switch] a line\n", err.toString(StandardCharsets.UTF_8));
  }

  /**
   * What a pass decides on reads may be overtaken by another's write meanwhile: a project the store
   * says is a channel already, one whose creator was disabled since the roster was read, a channel
   * the switch made that was deleted since, and a workspace converted meanwhile or of a project no
   * longer a channel the switch made, are each taken as the store says now.
   */
  @Test
  void whatAnotherPassWroteMeanwhileIsTakenAsTheStoreSaysIt() {
    var store = new SwitchStore(db, log(), InstantSource.fixed(AT));
    var channels = new SwitchChannels(store, this::person, logged::add);
    var app = row("app");
    pass().pass();

    var again = channels.pass(List.of(app), Map.of(), fdes.list());
    assertEquals(new SwitchChannels.Channel(channel("app"), "app"), again.standings().get("app"));
    assertFalse(again.wrote());

    HeldProjects.hold(db, "solo");
    db.execute("UPDATE projects SET created_by = 'bob' WHERE name = 'solo'");
    var roster = fdes.list();
    db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?1", bob);
    var stale =
        new SwitchChannels(
            store,
            id ->
                Optional.of(
                    new Actor(fdes.byId(id).orElseThrow().handle(), Role.MEMBER, Actor.Lane.API)),
            logged::add);
    var waiting = stale.pass(List.of(row("solo")), Map.of(), roster);
    assertEquals(new SwitchChannels.Waiting(), waiting.standings().get("solo"));
    db.execute("UPDATE fdes SET status = 'active' WHERE id = ?1", bob);

    assertEquals(
        new SwitchChannels.Never(),
        channels
            .pass(List.of(app), Map.of("app", new SwitchStore.Recorded("gone", null)), roster)
            .standings()
            .get("app"));

    var workspaces = new SwitchWorkspaces(store, fdes, box, logged::add);
    box.list(workspace("app", "try", bob, Map.of(), true));
    pass().pass();
    assertEquals(
        List.of(SwitchWorkspaces.Step.NONE),
        workspaces.pass(
            box.listed,
            AT,
            Map.of("app", new SwitchChannels.Channel(channel("app"), "app")),
            Set.of()));
    box.list(workspace("unswitched", "w", bob, Map.of(), true));
    assertEquals(
        List.of(SwitchWorkspaces.Step.WAITING),
        workspaces.pass(
            box.listed,
            AT,
            Map.of("unswitched", new SwitchChannels.Channel("ch", "unswitched")),
            Set.of()));
    assertEquals(
        List.of(SwitchWorkspaces.Step.WAITING, SwitchWorkspaces.Step.NONE),
        workspaces.pass(
            List.of(
                workspace("solo", "w", bob, Map.of(), true),
                workspace("Upper", "w", bob, Map.of(), true)),
            AT,
            Map.of("solo", new SwitchChannels.Waiting(), "Upper", new SwitchChannels.Never()),
            Set.of()));
  }

  /** What the server's log says of a channel kept, and of people a full channel left out. */
  @Test
  void theLogSaysAChannelKeptAndWhoAFullOneLeftOut() {
    assertEquals(
        "Project app is channel ops's Environment already: 1 person joined it.",
        SwitchChannels.said(
            new SwitchStore.Channeled("app", SwitchStore.Way.HELD, "c", "ops", 1, 0)));
    assertEquals(
        "Channel app was named like project app and not linked to it: it is that project's"
            + " channel now: 0 people joined it.",
        SwitchChannels.said(
            new SwitchStore.Channeled("app", SwitchStore.Way.LINKED, "c", "app", 0, 0)));
    assertEquals(
        "Project app is now channel app: 998 people joined it. The channel is full, so 2 people"
            + " more did not join.",
        SwitchChannels.said(
            new SwitchStore.Channeled("app", SwitchStore.Way.MADE, "c", "app", 998, 2)));
  }

  private Optional<Actor> person(String id) {
    return fdes.byId(id)
        .flatMap(fde -> roles.principal(RoleRule.Credential.person(fde.handle(), Actor.Lane.API)));
  }

  /** Catalogued project {@code name}'s row, as the pass reads the catalog. */
  private ProjectStore.ProjectRow row(String name) {
    return new ProjectStore(db).findByName(name).orElseThrow();
  }

  /** The words of Sail's note name the workspace. */
  @Test
  void theNoteNamesTheWorkspace() {
    assertEquals(
        "Your workspace api-v2 from before channels. Its Terminal and Files are here.",
        SwitchWorkspaces.note("api-v2"));
    assertEquals(99, SwitchChannels.names("app").size());
    assertEquals("app-99", SwitchChannels.names("app").getLast());
    assertEquals("a".repeat(61) + "-99", SwitchChannels.names("a".repeat(70)).getLast());
  }

  /** The switch of a box is built of its own database and Incus. */
  @Test
  void theSwitchOfABoxIsItsOwn() {
    var stores = MessagingRouter.Stores.open(db);
    assertFalse(SwitchPass.onTheBox(db, stores, id -> Optional.empty()).settled());
  }

  private SwitchPass pass() {
    return new SwitchPass(
        new SwitchStore(db, log(), InstantSource.fixed(AT)),
        new ProjectStore(db),
        fdes,
        this::person,
        box,
        logged::add);
  }

  private StreamLog log() {
    return new StreamLog(db, StreamLog.Listener.NONE);
  }

  private String channel(String project) {
    return db.queryOne(
            "SELECT channel_id FROM channel_environments WHERE project = ?1",
            row -> row.text(0),
            project)
        .orElseThrow(() -> new AssertionError("no channel for " + project));
  }

  private String name(String channelId) {
    return db.queryOne("SELECT name FROM channels WHERE id = ?1", row -> row.text(0), channelId)
        .orElseThrow();
  }

  private String creator(String channelId) {
    return db.queryOne(
            "SELECT created_by FROM channels WHERE id = ?1", row -> row.text(0), channelId)
        .orElseThrow();
  }

  private Set<String> members(String channelId) {
    return Set.copyOf(
        db.query(
            "SELECT member_id FROM channel_members WHERE channel_id = ?1 AND left_at IS NULL",
            row -> row.text(0),
            channelId));
  }

  private List<String> threadsOf(String ownerId) {
    return db.query(
        "SELECT id FROM threads WHERE owner_id = ?1 AND visibility = 'restricted'",
        row -> row.text(0),
        ownerId);
  }

  private ThreadStore.Thread only(String ownerId) {
    var all = threadsOf(ownerId);
    assertEquals(1, all.size(), all::toString);
    return threads.thread(ownerId, all.getFirst()).value();
  }

  private long count(String table) {
    return db.queryOne("SELECT COUNT(*) FROM " + table, row -> row.integer(0)).orElseThrow();
  }

  private static ContainerManager.ContainerInfo info(String name, boolean running) {
    return new ContainerManager.ContainerInfo(
        name, running ? new ContainerState.Running(null) : new ContainerState.Stopped(), null);
  }

  /** Workspace {@code name} of {@code project}, {@code ownerId}'s (none for null), whole. */
  private BoxInstances.Instance workspace(
      String project, String name, String ownerId, Map<String, String> more, boolean running) {
    var config = new LinkedHashMap<String, String>();
    config.put(BoxInstances.PROJECT_KEY, project);
    config.put(BoxInstances.WORKSPACE_KEY, name);
    config.put(BoxInstances.READY_KEY, "1762941601000");
    if (ownerId != null) {
      config.put(BoxInstances.OWNER_KEY, fdes.byId(ownerId).orElseThrow().handle());
      config.put(BoxInstances.OWNER_ID_KEY, ownerId);
    }
    config.putAll(more);
    return new BoxInstances.Instance(
        info(project + "-" + name, running), "container", "tank", Map.copyOf(config), BEFORE, null);
  }

  /** A box that answers what a test sets, and only that. */
  private static final class FakeBox implements SwitchBox {
    private List<BoxInstances.Instance> listed = List.of();
    private final Map<String, Optional<BoxInstances.Instance>> again = new HashMap<>();
    private final List<String> unspecced = new ArrayList<>();
    private Exception down;
    private Exception lockFails;
    private boolean busy;
    private boolean unspecFails;
    private int reads;

    void list(BoxInstances.Instance... instances) {
      listed = List.of(instances);
    }

    @Override
    public List<BoxInstances.Instance> instances() throws Exception {
      reads++;
      if (down != null) {
        throw down;
      }
      return listed;
    }

    @Override
    public boolean underLock(String name, Held held) throws Exception {
      if (lockFails != null) {
        throw lockFails;
      }
      if (busy) {
        return false;
      }
      held.on(
          again.getOrDefault(
              name, listed.stream().filter(each -> each.name().equals(name)).findFirst()));
      return true;
    }

    @Override
    public void unspec(String name) throws Exception {
      if (unspecFails) {
        throw new IOException("the label could not be written");
      }
      unspecced.add(name);
    }
  }
}
