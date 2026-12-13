/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.config.ProjectDefinition;
import ai.singlr.sail.config.ProjectDefinition.Repo;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import java.time.Clock;
import java.time.Instant;
import java.time.InstantSource;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * A channel's Environment as stored (V5a1): who reads it (rules 28 and 5), who changes it (rule 1),
 * a change under a stale tag, a change that changes nothing, setting a channel up (rule 3), and the
 * fingerprint that tells each real change once, a restart included, each at a fixed number of
 * statements.
 */
class EnvironmentStoreTest {

  private static final Instant AT = Instant.parse("2026-12-12T10:00:00Z");
  private static final Instant SAVED = Instant.parse("2026-12-12T09:00:00Z");

  /**
   * {@code GET}'s statements: the snapshot's begin and end, the membership, the link, the project,
   * the people it names in one, and the cursor.
   */
  static final int READ_STATEMENTS = 7;

  /**
   * A re-tell that finds the channel told already: the transaction's begin and end, the link with
   * its fingerprint, the project, and the people it names in one.
   */
  static final int RETELL_UNMOVED_STATEMENTS = 5;

  /**
   * A re-tell that tells: a read as above that finds it moved, then the transaction that renders it
   * again under the write lock, appends the event and records its fingerprint.
   */
  static final int RETELL_MOVED_STATEMENTS = 12;

  private Clock savedClock;
  private Sqlite db;
  private StreamLog log;
  private ChannelStore channels;
  private EnvironmentStore environments;
  private ProjectStore projects;
  private FakeFacts facts;
  private String ada;
  private String bob;
  private String carol;
  private String app;
  private String bare;

  /**
   * Links channel {@code channelId}'s Environment to project {@code project}, as the migration
   * links a channel to the project of its name: for a fixture that makes both after it.
   */
  static void link(Sqlite db, String channelId, String project) {
    new EnvironmentStore(db, new StreamLog(db, StreamLog.Listener.NONE), InstantSource.fixed(AT))
        .link(channelId, project);
  }

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(SAVED, ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var fdes = new FdeStore(db);
    log = new StreamLog(db, StreamLog.Listener.NONE);
    channels = new ChannelStore(db, log);
    environments = new EnvironmentStore(db, log, InstantSource.fixed(AT));
    projects = new ProjectStore(db);
    facts = new FakeFacts();
    ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "viewer").id();
    carol = fdes.add("carol", "Carol", "carol@example.com", "member").id();
    Acting.as(
        "ada",
        () ->
            projects.upsert(
                TestDefinitions.yaml(
                    """
                    name: app
                    resources:
                      cpu: 4
                      memory: 8GB
                      disk: 50GB
                    repos:
                      - url: https://github.com/acme/app.git
                        path: app
                        branch: dev
                    agent:
                      type: claude-code
                      install: [claude-code, codex]
                    """)));
    app = channels.createChannel(ada, "c-app", "app").value().id();
    link(db, app, "app");
    bare = channels.createChannel(ada, "c-bare", "bare").value().id();
    for (var channel : List.of(app, bare)) {
      channels.addMember(ada, channel, bob);
      channels.addMember(ada, channel, carol);
    }
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  void aMemberReadsTheEnvironmentItsPeopleByIdAndOneTheRosterLacksAsSail() {
    facts.template =
        new EnvironmentStore.Template(
            EnvironmentStore.State.BUILDING,
            "v4",
            true,
            "ada",
            SAVED,
            "Added the toolchain.",
            new EnvironmentStore.Editing("ghost", SAVED),
            new EnvironmentStore.Build("carol", SAVED, 3, 18, List.of("a", "b"), null, null, null));
    facts.sizing =
        new EnvironmentStore.Sizing(
            true, List.of(new EnvironmentStore.Unsized("t-1a2b3c4d", "The pool is full.")));

    var read = Acting.by(person("bob", Role.VIEWER), () -> environments.read(bob, app, facts));

    var template = new LinkedHashMap<String, Object>();
    template.put("state", "building");
    template.put("version", "v4");
    template.put("stale", true);
    template.put("saved_by", ada);
    template.put("saved_at", "2026-12-12T09:00:00.000Z");
    template.put("note", "Added the toolchain.");
    template.put("editing", Map.of("by", "sail", "since", "2026-12-12T09:00:00.000Z"));
    var build = new LinkedHashMap<String, Object>();
    build.put("by", carol);
    build.put("started_at", "2026-12-12T09:00:00.000Z");
    build.put("step", 3);
    build.put("steps", 18);
    build.put("step_names", List.of("a", "b"));
    template.put("build", build);
    var computer = new LinkedHashMap<String, Object>();
    computer.put("cpu", 4);
    computer.put("memory", "8GB");
    computer.put("disk", "50GB");
    computer.put("pending", true);
    computer.put("kept_old_size", 1);
    var expected = new LinkedHashMap<String, Object>();
    expected.put("channel_id", app);
    expected.put("set_up", true);
    expected.put(
        "repositories", List.of(Map.of("url", "https://github.com/acme/app.git", "path", "app")));
    expected.put("computer", computer);
    expected.put("template", template);
    expected.put("agents_found", List.of("claude-code", "codex"));
    expected.put("changed", Map.of("by", ada, "at", "2026-12-12T09:00:00.000Z"));
    expected.put("tag", read.value().get("tag"));
    expected.put("may", Map.of("change", false, "set_up", false));
    assertEquals(expected, read.value());
    assertEquals(log.position(), read.seq());
  }

  @Test
  void aChannelWithNoEnvironmentIsNotSetUpAndANewSizeOrTemplateUnreadIsLeftOut() {
    facts.template = null;

    var unset = Acting.by(member("ada"), () -> environments.read(ada, bare, facts)).value();
    var unread = Acting.by(member("ada"), () -> environments.read(ada, app, facts)).value();

    assertEquals(
        Map.of(
            "channel_id",
            bare,
            "set_up",
            false,
            "repositories",
            List.of(),
            "agents_found",
            List.of(),
            "tag",
            EnvironmentObjects.tagOf(null),
            "may",
            Map.of("change", false, "set_up", true)),
        unset);
    assertFalse(unread.containsKey("template"), "a template not read yet is left out");
  }

  @Test
  void onlyAMemberWhoHasNotLeftReadsItAndAScopedMemberReadsItByMembership() {
    var outsider = new FdeStore(db).add("dan", "Dan", "dan@example.com", "member").id();
    var scoped = member("carol").withScope(ProjectScope.of(List.of("elsewhere")));

    assertThrows(
        MessagingNotFoundException.class,
        () -> Acting.by(member("dan"), () -> environments.read(outsider, app, facts)));
    assertEquals(
        app,
        Acting.by(scoped, () -> environments.read(carol, app, facts)).value().get("channel_id"));
    channels.removeMember(carol, app, carol);
    assertThrows(
        MessagingNotFoundException.class,
        () -> Acting.by(scoped, () -> environments.read(carol, app, facts)));
  }

  @Test
  void aChangeOfRepositoriesKeepsEachOnesBranchAndTellsTheChannelOnce() {
    var tag = tagOf(app);
    var events = ChannelStoreTest.eventCount(db);

    var changed =
        Acting.by(
            member("ada"),
            () ->
                environments.change(
                    ada,
                    app,
                    new EnvironmentStore.Change(
                        List.of(
                            new Repo("https://github.com/acme/app.git", "app", null),
                            new Repo("https://github.com/acme/web.git", "web", null)),
                        null,
                        tag),
                    facts));

    var repos = projects.findByName("app").orElseThrow().definition().repos();
    assertEquals(
        List.of(
            new Repo("https://github.com/acme/app.git", "app", "dev"),
            new Repo("https://github.com/acme/web.git", "web", null)),
        repos);
    assertFalse(changed.setUp());
    assertFalse(changed.resized());
    assertEquals(events + 1, ChannelStoreTest.eventCount(db));
    var event = ChannelStoreTest.readEvents(db).getLast();
    assertEquals("environment.changed", event.get("type"));
    assertEquals(changed.seq(), ((Number) event.get("seq")).longValue());
    assertNotEquals(tag, changed.environment().get("tag"));
    assertEquals(List.of(), facts.resized);
  }

  @Test
  void aChangeThatChangesNothingWritesNothingAndTellsNothing() {
    var events = ChannelStoreTest.eventCount(db);
    var position = log.position();

    var changed =
        Acting.by(
            member("ada"),
            () ->
                environments.change(
                    ada,
                    app,
                    new EnvironmentStore.Change(
                        List.of(new Repo("https://github.com/acme/app.git", "app", null)),
                        new ProjectDefinition.Resources(4, "8GB", "50GB"),
                        tagOf(app)),
                    facts));

    assertEquals(events, ChannelStoreTest.eventCount(db));
    assertEquals(position, changed.seq());
    assertEquals(SAVED, projects.findByName("app").orElseThrow().updatedAt());
  }

  @Test
  void aChangeOfSizeSaysItIsOnItsWayAndAnswersTheSizeItMovedFrom() {
    var changed =
        Acting.by(
            member("ada"),
            () ->
                environments.change(
                    ada,
                    app,
                    new EnvironmentStore.Change(
                        null, new ProjectDefinition.Resources(8, "16GB", "100GB"), tagOf(app)),
                    facts));

    assertTrue(changed.resized());
    assertEquals(List.of(new ProjectDefinition.Resources(4, "8GB", "50GB")), facts.from);
    assertEquals(List.of("app"), facts.resized);
    assertEquals("app", changed.project());
    assertEquals(
        new ProjectDefinition.Resources(8, "16GB", "100GB"),
        projects.findByName("app").orElseThrow().definition().resources());
  }

  @Test
  void aFirstSizeOnAnEnvironmentSetUpWithNoneIsOnItsWayFromNone() {
    Acting.by(
        member("ada"),
        () ->
            environments.change(
                ada, bare, new EnvironmentStore.Change(List.of(), null, tagOf(bare)), facts));
    assertEquals(List.of(), facts.resized, "Set Up makes a project with no workspaces to size");

    var changed =
        Acting.by(
            member("ada"),
            () ->
                environments.change(
                    ada,
                    bare,
                    new EnvironmentStore.Change(
                        null, new ProjectDefinition.Resources(2, "4GB", "30GB"), tagOf(bare)),
                    facts));

    assertTrue(changed.resized());
    assertEquals(List.of("bare"), facts.resized);
    assertEquals(Collections.singletonList(null), facts.from);
  }

  @Test
  void aChangeOverAStaleTagIsRefusedAndWritesNothing() {
    var events = ChannelStoreTest.eventCount(db);

    var stale =
        assertThrows(
            EnvironmentStore.Stale.class,
            () ->
                Acting.by(
                    member("ada"),
                    () ->
                        environments.change(
                            ada,
                            app,
                            new EnvironmentStore.Change(List.of(), null, "not-the-tag"),
                            facts)));

    assertEquals("The Environment changed since you read it.", stale.getMessage());
    assertEquals(events, ChannelStoreTest.eventCount(db));
  }

  @Test
  void onlyAMemberWhoMayConfigureTheProjectChangesItAndAScopedOneIsNotWidened() {
    var change = new EnvironmentStore.Change(List.of(), null, tagOf(app));

    for (var refused :
        List.of(
            person("bob", Role.VIEWER),
            member("carol").withScope(ProjectScope.of(List.of("elsewhere"))))) {
      var who = refused.handle().equals("bob") ? bob : carol;
      assertEquals(
          "Only people who may configure projects change a channel's Environment.",
          assertThrows(
                  MessagingRefusedException.class,
                  () -> Acting.by(refused, () -> environments.change(who, app, change, facts)))
              .getMessage());
    }
    assertThrows(
        MessagingRefusedException.class,
        () ->
            Acting.by(
                member("carol").withScope(ProjectScope.of(List.of("elsewhere"))),
                () ->
                    environments.change(
                        carol,
                        bare,
                        new EnvironmentStore.Change(null, null, EnvironmentObjects.tagOf(null)),
                        facts)));
  }

  @Test
  void settingAChannelUpMakesTheProjectOfItsNameLinksItAndTellsIt() {
    facts.template = null;
    var events = ChannelStoreTest.eventCount(db);

    var setUp =
        Acting.by(
            member("carol"),
            () ->
                environments.change(
                    carol,
                    bare,
                    new EnvironmentStore.Change(
                        List.of(new Repo("https://github.com/acme/bare.git", "bare", null)),
                        new ProjectDefinition.Resources(2, "4GB", "30GB"),
                        EnvironmentObjects.tagOf(null)),
                    facts));

    assertTrue(setUp.setUp());
    assertEquals("bare", setUp.project());
    assertEquals(Optional.of(bare), environments.channelOf("bare"));
    var made = projects.findByName("bare").orElseThrow();
    assertEquals("carol", made.createdBy());
    assertEquals(
        List.of(new Repo("https://github.com/acme/bare.git", "bare", null)),
        made.definition().repos());
    assertEquals(
        List.of("claude-code", "codex", "antigravity"), made.definition().agent().installs());
    assertEquals(true, setUp.environment().get("set_up"));
    assertEquals(events + 1, ChannelStoreTest.eventCount(db));
    assertEquals(List.of(), facts.resized, "a channel set up resizes nothing");
  }

  /**
   * A channel named like a project it is not linked to (one the upgrade left, or a project made
   * again) is linked to that project by one who may configure it, its definition left as it is; to
   * anyone else it is refused in words; and a name no project could take is refused.
   */
  @Test
  void settingUpOverAProjectOfTheChannelsNameLinksItForOneWhoMayConfigureIt() {
    Acting.as("ada", () -> projects.upsert(TestDefinitions.named("bare")));
    var unset = new EnvironmentStore.Change(null, null, EnvironmentObjects.tagOf(null));
    var scoped = member("carol").withScope(ProjectScope.of(List.of("elsewhere")));

    assertEquals(
        "A project named bare already exists, and only someone who may configure it links this"
            + " channel to it.",
        assertThrows(
                MessagingRefusedException.class,
                () -> Acting.by(scoped, () -> environments.change(carol, bare, unset, facts)))
            .getMessage());
    var unlinked = Acting.by(scoped, () -> environments.read(carol, bare, facts)).value();
    assertEquals(Map.of("change", false, "set_up", false), unlinked.get("may"));
    var linked = Acting.by(member("ada"), () -> environments.change(ada, bare, unset, facts));

    assertTrue(linked.setUp());
    assertEquals(Optional.of(bare), environments.channelOf("bare"));
    assertEquals(
        TestDefinitions.named("bare"), projects.findByName("bare").orElseThrow().definition());
    assertEquals(Map.of("change", true, "set_up", false), linked.environment().get("may"));
    var tooLong = channels.createChannel(ada, "c-long", "a".repeat(64)).value().id();
    assertTrue(
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    Acting.by(member("ada"), () -> environments.change(ada, tooLong, unset, facts)))
            .getMessage()
            .startsWith("This channel's name cannot name a project: Invalid project name: 'aaaa"));
  }

  /**
   * A repository's address is never shown with a user or token in it, nor a build's words naming
   * one, and a change never writes one; a definition stored with one before still loads.
   */
  @Test
  void anAddressWithAUserInItIsNeverShownNorWrittenAndOneStoredBeforeStillLoads() {
    db.execute(
        "UPDATE projects SET definition = replace(definition, 'https://github.com',"
            + " 'https://ada:ghp_secret@github.com') WHERE name = 'app'");
    facts.template =
        new EnvironmentStore.Template(
            EnvironmentStore.State.FAILED,
            null,
            false,
            null,
            null,
            null,
            null,
            new EnvironmentStore.Build(
                "ada",
                SAVED,
                11,
                18,
                List.of(),
                SAVED,
                "fatal: could not read from https://ada:ghp_secret@github.com/acme/app.git",
                List.of(Map.of("words", "Clone https://x:ghp_secret@github.com/acme/app.git"))));

    var read = Acting.by(member("ada"), () -> environments.read(ada, app, facts)).value();

    assertEquals(
        List.of(Map.of("url", "https://github.com/acme/app.git", "path", "app")),
        read.get("repositories"));
    assertFalse(YamlUtil.dumpJson(read).contains("ghp_secret"), YamlUtil.dumpJson(read));
    assertEquals(
        "repositories[0].url",
        assertThrows(
                FieldsRefused.class,
                () ->
                    Acting.by(
                        member("ada"),
                        () ->
                            environments.change(
                                ada,
                                app,
                                new EnvironmentStore.Change(
                                    List.of(
                                        new Repo(
                                            "https://ada:ghp_secret@github.com/acme/app.git",
                                            "app",
                                            null)),
                                    null,
                                    (String) read.get("tag")),
                                facts)))
            .fields()
            .keySet()
            .iterator()
            .next());
  }

  @Test
  void repositoriesClonedToOnePathAreRefusedUnderTheChangesOwnFields() {
    var refused =
        assertThrows(
            FieldsRefused.class,
            () ->
                Acting.by(
                    member("ada"),
                    () ->
                        environments.change(
                            ada,
                            app,
                            new EnvironmentStore.Change(
                                List.of(
                                    new Repo("https://github.com/acme/app.git", "app", null),
                                    new Repo("https://github.com/acme/web.git", "app", null)),
                                null,
                                tagOf(app)),
                            facts)));

    assertEquals(
        List.of("repositories[0].path", "repositories[1].path"),
        List.copyOf(refused.fields().keySet()));
  }

  @Test
  void aChannelIsToldItsEnvironmentOncePerRealChangeARestartIncludedAtFixedCounts() {
    assertTrue(environments.retell(app, facts), "never told, so told");
    var events = ChannelStoreTest.eventCount(db);

    var before = db.statements();
    assertFalse(environments.retell(app, facts));
    assertEquals(RETELL_UNMOVED_STATEMENTS, db.statements() - before);
    assertFalse(
        new EnvironmentStore(db, log, InstantSource.fixed(AT)).retell(app, facts),
        "a restart tells nothing that did not move");
    assertEquals(events, ChannelStoreTest.eventCount(db));

    facts.template =
        new EnvironmentStore.Template(
            EnvironmentStore.State.READY, "v5", false, null, null, null, null, null);
    before = db.statements();
    assertTrue(environments.retell(app, facts));
    assertEquals(RETELL_MOVED_STATEMENTS, db.statements() - before);
    Acting.as(
        "ada",
        () ->
            projects.writeSection(
                "app",
                ProjectDefinition.Section.RESOURCES,
                "{\"cpu\":2,\"memory\":\"4GB\",\"disk\":\"30GB\"}",
                null));
    assertTrue(environments.retell(app, facts), "a change out of band is told");
    assertFalse(environments.retell(app, facts));
    assertEquals(events + 2, ChannelStoreTest.eventCount(db));
    assertFalse(environments.retell(bare, facts), "a channel with no Environment is told nothing");
    assertEquals(List.of(new EnvironmentStore.Linked(app, "app")), environments.linked());
  }

  @Test
  void aReadTakesAFixedNumberOfStatements() {
    var before = db.statements();

    Acting.by(member("ada"), () -> environments.read(ada, app, facts));

    assertEquals(READ_STATEMENTS, db.statements() - before);
  }

  @Test
  void theProjectAChangeWritesIsTheLinkedOneOrTheOneNamedLikeTheChannel() {
    assertEquals("app", environments.projectFor(ada, app));
    assertEquals("bare", environments.projectFor(ada, bare));
    assertEquals(Optional.empty(), environments.definition("bare"));
    assertEquals("app", environments.definition("app").orElseThrow().name());
    assertEquals("repositories[2].url", EnvironmentChanges.fieldOf("repos[2].url"));
    assertEquals("computer.memory", EnvironmentChanges.fieldOf("resources.memory"));
    assertEquals("name", EnvironmentChanges.fieldOf("name"));
  }

  @Test
  void aProjectRenamedKeepsItsChannelAndOneDeletedTakesItsLinkWithIt() {
    Acting.as(
        "ada",
        () ->
            projects.rename(
                "app",
                "studio",
                projects.findByName("app").orElseThrow().definition().withName("studio")));

    assertEquals(Optional.of(app), environments.channelOf("studio"));
    assertEquals(Optional.empty(), environments.channelOf("app"));
    assertEquals(
        true,
        Acting.by(member("ada"), () -> environments.read(ada, app, facts)).value().get("set_up"));
    Acting.as("ada", () -> projects.delete("studio"));
    assertEquals(
        false,
        Acting.by(member("ada"), () -> environments.read(ada, app, facts)).value().get("set_up"));
    assertEquals(List.of(), environments.linked(), "a project deleted takes its link with it");
    Acting.as("ada", () -> projects.upsert(TestDefinitions.named("studio")));
    assertEquals(
        Optional.empty(),
        environments.channelOf("studio"),
        "a project made again of that name is no channel's");
  }

  /** What a box knows of no project: nothing read, no size on its way. */
  static EnvironmentStore.Facts nothingKnown() {
    var facts = new FakeFacts();
    facts.template = null;
    return facts;
  }

  private String tagOf(String channel) {
    return (String)
        Acting.by(member("ada"), () -> environments.read(ada, channel, facts)).value().get("tag");
  }

  private static Actor member(String handle) {
    return person(handle, Role.MEMBER);
  }

  private static Actor person(String handle, Role role) {
    return new Actor(handle, role, Actor.Lane.API);
  }

  /** What a box knows beside the definition, as a test sets it. */
  private static final class FakeFacts implements EnvironmentStore.Facts {
    private EnvironmentStore.Template template = EnvironmentStore.Template.unavailable();
    private EnvironmentStore.Sizing sizing;
    private final List<String> resized = new ArrayList<>();
    private final List<ProjectDefinition.Resources> from = new ArrayList<>();

    @Override
    public Optional<EnvironmentStore.Template> template(
        String project, ProjectDefinition definition) {
      return Optional.ofNullable(template);
    }

    @Override
    public Optional<EnvironmentStore.Sizing> sizing(String project) {
      return Optional.ofNullable(sizing);
    }

    @Override
    public void resizes(String project, ProjectDefinition.Resources from) {
      resized.add(project);
      this.from.add(from);
    }
  }
}
