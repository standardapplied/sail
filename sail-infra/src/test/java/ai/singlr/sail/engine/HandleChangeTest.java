/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.api.Event;
import ai.singlr.sail.api.RunLauncher;
import ai.singlr.sail.api.RunReports;
import ai.singlr.sail.api.RunTracker;
import ai.singlr.sail.api.SyncRequest;
import ai.singlr.sail.api.SyncScheduler;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.HostYaml;
import ai.singlr.sail.config.SyncConfig;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.harness.RunReport;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.BoxCredentialStore;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.RunStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.SyncScope;
import ai.singlr.sail.store.TestRuns;
import ai.singlr.sail.sync.SyncBox;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * A change of this box's sync identity, as {@code sail host config set sync-handle}, {@code sail
 * join} and {@code sail host sync --as-main} make it: refused while a run main holds under the old
 * handle would be stranded, and once written, every run main has not taken is stamped as the box's
 * and the box holds the credential of its new handle.
 */
class HandleChangeTest {

  private static final SyncConfig STANDALONE = SyncConfig.unset();
  private static final Actor ADA = new Actor("ada", Role.MEMBER, Actor.Lane.SYNC);
  private static final Actor UDAY = new Actor("uday", Role.MEMBER, Actor.Lane.SYNC);
  private static final SyncOperations.Channels UNREACHABLE =
      target -> {
        throw new IOException("ssh: connect to host main: Connection refused");
      };

  @TempDir Path dir;
  private Path dbPath;
  private Sqlite db;
  private RunStore runs;
  private SyncBox main;
  private final AtomicBoolean written = new AtomicBoolean();

  @BeforeEach
  void setUp() {
    dbPath = dir.resolve("box.db");
    db = Sqlite.open(dbPath);
    new SchemaManager(db).migrate();
    runs = new RunStore(db);
    main = new SyncBox("main");
  }

  @AfterEach
  void tearDown() {
    main.close();
    db.close();
  }

  private static SyncConfig node(String handle) {
    return new SyncConfig(SyncConfig.ROLE_NODE, "sail@main", handle, "box");
  }

  private static SyncConfig main(String handle) {
    return new SyncConfig(SyncConfig.ROLE_MAIN, null, handle, "box");
  }

  private List<String> apply(SyncConfig before, SyncConfig after) throws Exception {
    return apply(before, after, target -> PipedSyncChannel.to(main.server(ADA)));
  }

  private List<String> apply(SyncConfig before, SyncConfig after, SyncOperations.Channels channels)
      throws Exception {
    return HandleChange.apply(
        dbPath, before, after, channels, OperatorCommand.PLAIN, () -> written.set(true));
  }

  private String run(String handle, String project) {
    var id = DateTimeUtils.newId().toString();
    Acting.system(
        () ->
            runs.reserveDispatch(
                id, project, "s", handle, "build", List.of(), "claude-code", "b", "t", "/l", "u"));
    return id;
  }

  private void acknowledge(String id) {
    Acting.system(
        () -> runs.applyRevision(id, runs.comparableSnapshot(id), "9-main-" + System.nanoTime()));
  }

  private void finish(String id) {
    Acting.system(() -> TestRuns.complete(runs, id, "completed", 0));
  }

  private HostYaml host(SyncConfig sync) {
    return HostYaml.fromMap(Map.of("storage_backend", "dir")).withSync(sync);
  }

  private void write(SyncConfig before, SyncConfig after) throws Exception {
    HandleChange.write(
        dir.resolve("host.yaml"),
        dbPath,
        host(before),
        host(after),
        UNREACHABLE,
        OperatorCommand.PLAIN);
  }

  private String boxCredential() throws IOException {
    return Files.readString(SailPaths.apiSocketHostDir(dir).resolve(BoxCredentialFile.FILE_NAME))
        .strip();
  }

  @Test
  void aBoxThatTakesAHandleWhileSailApiServesHoldsItsCredentialAtOnce() throws Exception {
    write(STANDALONE, node("ada"));

    assertEquals("ada", handleInHostYaml());
    assertEquals(Optional.of("ada"), new BoxCredentialStore(db).resolve(boxCredential()));
  }

  @Test
  void aHandleChangeRevokesTheOldHandlesCredentialAndIssuesTheNewOnes() throws Exception {
    write(STANDALONE, node("ada"));
    var ada = boxCredential();

    write(node("ada"), node("grace"));

    var store = new BoxCredentialStore(db);
    assertEquals(Optional.of("grace"), store.resolve(boxCredential()));
    assertEquals(Optional.empty(), store.resolve(ada));
  }

  @Test
  void rewritingTheSameHandleKeepsTheCredentialAndHealsAMissingOne() throws Exception {
    write(STANDALONE, node("ada"));
    var ada = boxCredential();

    write(node("ada"), node("ada"));
    assertEquals(ada, boxCredential());

    Files.delete(SailPaths.apiSocketHostDir(dir).resolve(BoxCredentialFile.FILE_NAME));
    write(node("ada"), node("ada"));
    assertEquals(Optional.of("ada"), new BoxCredentialStore(db).resolve(boxCredential()));
  }

  @Test
  void anIdentityWriteOverlappingAHandleChangeWaitsForItAndIsRefusedAsStale() throws Exception {
    var hostYaml = dir.resolve("host.yaml");
    write(STANDALONE, node("ada"));
    var rewrite = new AtomicReference<Thread>();
    var refused = new AtomicReference<Throwable>();

    HandleChange.apply(
        dbPath,
        node("ada"),
        node("grace"),
        UNREACHABLE,
        OperatorCommand.PLAIN,
        () -> {
          YamlUtil.dumpToFile(host(node("grace")).toMap(), hostYaml);
          rewrite.set(
              Thread.ofVirtual()
                  .start(
                      () -> {
                        try {
                          write(node("ada"), node("ada"));
                        } catch (Throwable e) {
                          refused.set(e);
                        }
                      }));
          FileMutexTest.awaitParked(rewrite.get());
          assertEquals("grace", handleInHostYaml(), "a write that read 'ada' waits for the change");
        });
    rewrite.get().join();

    assertNotNull(refused.get(), "the write that read 'ada' is refused");
    var message = refused.get().getMessage();
    assertTrue(message.contains("changed while this command ran"), message);
    assertTrue(message.contains("read the box as a node of sail@main as 'ada'"), message);
    assertTrue(message.contains("the box is now a node of sail@main as 'grace'"), message);
    assertEquals("grace", handleInHostYaml(), "the change that won the lock is what stands");
    assertEquals(Optional.of("grace"), new BoxCredentialStore(db).resolve(boxCredential()));
  }

  @Test
  void anIdentityReadBeforeTheBoxTookItsHandleCannotWriteTheHandleAway() throws Exception {
    write(STANDALONE, node("ada"));
    var ada = boxCredential();

    var stale =
        assertThrows(
            IllegalStateException.class,
            () -> write(STANDALONE, new SyncConfig(SyncConfig.ROLE_MAIN, null, null, "box")));

    assertTrue(
        stale.getMessage().contains("read the box as standalone with no handle"),
        stale.getMessage());
    assertTrue(
        stale.getMessage().contains("the box is now a node of sail@main as 'ada'"),
        stale.getMessage());
    assertEquals("ada", handleInHostYaml());
    assertEquals(ada, boxCredential(), "the credential still names the handle host.yaml holds");
    assertEquals(Optional.of("ada"), new BoxCredentialStore(db).resolve(ada));
  }

  private String handleInHostYaml() throws IOException {
    return HostYaml.fromMap(YamlUtil.parseFile(dir.resolve("host.yaml"))).sync().handle();
  }

  @Test
  void aBoxThatBecomesMainGivesUpItsCredentialAndACopyStandsForNoOne() throws Exception {
    write(STANDALONE, node("ada"));
    var copied = boxCredential();

    write(node("ada"), main("ada"));

    assertFalse(
        Files.exists(SailPaths.apiSocketHostDir(dir).resolve(BoxCredentialFile.FILE_NAME)),
        "every person's workspace on main reads the socket's mount");
    assertEquals(Optional.empty(), new BoxCredentialStore(db).resolve(copied));
  }

  @Test
  void mainTakingAHandleHoldsNoCredential() throws Exception {
    write(STANDALONE, main("ada"));

    assertFalse(Files.exists(SailPaths.apiSocketHostDir(dir).resolve(BoxCredentialFile.FILE_NAME)));
  }

  @Test
  void aBoxWithNoHandleHoldsNoCredential() throws Exception {
    write(STANDALONE, new SyncConfig(SyncConfig.ROLE_MAIN, null, null, "box"));

    assertFalse(Files.exists(SailPaths.apiSocketHostDir(dir)));
  }

  @Test
  void aBoxWithNoDatabaseLeavesItsCredentialToSailApisFirstStart() throws Exception {
    var absent = dir.resolve("fresh").resolve("sail.db");

    HandleChange.write(
        dir.resolve("host.yaml"),
        absent,
        host(STANDALONE),
        host(main("ada")),
        UNREACHABLE,
        OperatorCommand.PLAIN);

    assertFalse(Files.exists(absent), "no database is made for sail-api to find half-built");
    assertFalse(Files.exists(SailPaths.apiSocketHostDir(absent.getParent())));
  }

  @Test
  void aStandaloneBoxStampsEveryRunItMadeWhenItTakesAHandle() throws Exception {
    var finished = run(null, "p");
    finish(finished);
    var live = run(null, "q");

    assertEquals(List.of(finished, live), apply(STANDALONE, node("ada"), UNREACHABLE));

    assertTrue(written.get());
    for (var id : List.of(finished, live)) {
      assertEquals("ada", runs.findById(id).orElseThrow().node());
      assertEquals("ada", runs.findById(id).orElseThrow().owner());
    }
  }

  @Test
  void aNodesHandleChangeWaitsForTheRunsMainHoldsUnderTheOldHandle() throws Exception {
    var held = run("ada", "p");
    acknowledge(held);
    var unheld = run("ada", "q");

    var live = assertThrows(IllegalStateException.class, () -> apply(node("ada"), node("uday")));
    assertTrue(live.getMessage().contains(held), live.getMessage());
    assertTrue(live.getMessage().contains("from 'ada' to 'uday'"), live.getMessage());
    assertTrue(live.getMessage().contains("run 'sail sync'"), live.getMessage());
    assertFalse(live.getMessage().contains(unheld), "a run main never took is re-stamped");
    assertFalse(written.get(), "nothing is written");
    finish(held);
    assertThrows(IllegalStateException.class, () -> apply(node("ada"), node("uday")));
    assertEquals("ada", runs.findById(unheld).orElseThrow().node(), "nothing is stamped");

    acknowledge(held);
    assertEquals(List.of(unheld), apply(node("ada"), node("uday")));

    assertTrue(written.get());
    assertEquals("ada", runs.findById(held).orElseThrow().node(), "main holds it under 'ada'");
    assertEquals("uday", runs.findById(unheld).orElseThrow().owner());
  }

  @Test
  void mainsHandleChangeWaitsForTheRunsItExecutesAndStampsNone() throws Exception {
    var live = run("ada", "p");

    var refused = assertThrows(IllegalStateException.class, () -> apply(main("ada"), main("uday")));
    assertTrue(refused.getMessage().contains(live), refused.getMessage());
    assertFalse(refused.getMessage().contains("sail sync"), refused.getMessage());
    finish(live);

    assertEquals(List.of(), apply(main("ada"), main("uday")), "main's runs are its own already");
    assertEquals("ada", runs.findById(live).orElseThrow().node());
  }

  @Test
  void aBoxBecomingMainStampsItsUnstampedRunsAndTheyFinishLocally() throws Exception {
    var unstamped = run(null, "p");
    var stamped = run("ada", "q");
    var standalone = new SyncConfig(null, null, "ada", "box");

    assertEquals(List.of(unstamped), apply(standalone, main("ada")));

    try (var scheduler = new SyncScheduler(() -> {}, Duration.ofMillis(1), Duration.ofMillis(1))) {
      var tracker =
          new RunTracker(
              runs,
              new RunReports(finished -> RunReport.NONE, RunLauncher.Room.NONE, event -> {}),
              scheduler,
              () -> "ada");
      for (var id : List.of(unstamped, stamped)) {
        tracker.onEvent(
            Event.of(
                "p",
                "s",
                Event.WellKnownTypes.AGENT_SESSION_COMPLETED,
                "claude-code",
                "host",
                Map.of(Event.WellKnownData.RUN_ID, id)));
      }
    }
    assertEquals("completed", runs.findById(unstamped).orElseThrow().status());
    assertEquals("completed", runs.findById(stamped).orElseThrow().status());
  }

  @Test
  void aRunReservedWhileTheIdentityIsWrittenIsStampedForTheNewOne() throws Exception {
    var during = new AtomicReference<String>();

    var stamped =
        HandleChange.apply(
            dbPath,
            node("ada"),
            node("uday"),
            UNREACHABLE,
            OperatorCommand.PLAIN,
            () -> during.set(run("ada", "p")));

    assertEquals(List.of(during.get()), stamped);
    assertEquals("uday", runs.findById(during.get()).orElseThrow().owner());
  }

  @Test
  void aChangeThatLeavesTheHandleAloneOnlyWrites() throws Exception {
    var unstamped = run(null, "p");

    assertEquals(List.of(), apply(node("ada"), node(" ada ")));

    assertTrue(written.get());
    assertEquals(null, runs.findById(unstamped).orElseThrow().node());
  }

  @Test
  void aBoxWithNoDatabaseOnlyWrites() throws Exception {
    assertEquals(
        List.of(),
        HandleChange.apply(
            dir.resolve("absent.db"),
            STANDALONE,
            node("ada"),
            UNREACHABLE,
            OperatorCommand.PLAIN,
            () -> written.set(true)));
    assertTrue(written.get());
  }

  @Test
  void aRunMainTookWhoseAnswerWasLostIsHeldUnderTheOldHandleAndNeverReStamped() throws Exception {
    try (var ada = new SyncBox(dir, "box").syncsAs(ADA)) {
      var live = run("ada", "p");
      SyncBox.pushLosingTheAnswer(main, ada);
      assertTrue(new RunStore(main.db).findById(live).isPresent(), "main took it");
      assertEquals(null, runs.baseRevOf(live), "but this box never heard");

      var refused =
          assertThrows(IllegalStateException.class, () -> apply(node("ada"), node("uday")));
      assertTrue(refused.getMessage().contains(live), refused.getMessage());
      assertFalse(written.get(), "nothing is written");
      assertEquals("ada", runs.findById(live).orElseThrow().node(), "nor re-stamped");

      finish(live);
      SyncBox.quiesce(main, ada);
      assertEquals(List.of(), apply(node("ada"), node("uday")));
      assertEquals("completed", new RunStore(main.db).findById(live).orElseThrow().status());
      assertEquals("ada", runs.findById(live).orElseThrow().node());
      SyncBox.assertConverged(main, ada.syncsAs(UDAY));
    }
  }

  @Test
  void aRunMainTookAndMovedOnWhoseAnswerWasLostIsAcknowledgedAndKeepsItsHandle() throws Exception {
    try (var ada = new SyncBox(dir, "box").syncsAs(ADA)) {
      var held = run("ada", "p");
      finish(held);
      SyncBox.pushLosingTheAnswer(main, ada);
      Acting.system(
          () -> new RunStore(main.db).recordSession(held, "main-session", "claude", "/t"));

      assertEquals(List.of(), apply(node("ada"), node("uday")), "main took it: nothing re-stamped");

      assertTrue(written.get());
      assertNotNull(runs.baseRevOf(held), "acknowledged at the version main took");
      assertEquals("ada", runs.findById(held).orElseThrow().node(), "main holds it as 'ada''s");
      SyncBox.quiesce(main, ada.syncsAs(UDAY));
      assertEquals("main-session", runs.findById(held).orElseThrow().sessionId(), "main's change");
      SyncBox.assertEqualToMain(main, ada);
    }
  }

  @Test
  void aHandleChangeIsRefusedUntilSettledAndThenTheFleetConvergesUnderTheNewHandle()
      throws Exception {
    try (var ada = new SyncBox(dir, "box").syncsAs(ADA)) {
      var acknowledged = run("ada", "p");
      SyncBox.quiesce(main, ada);

      assertThrows(IllegalStateException.class, () -> apply(node("ada"), node("uday")));
      finish(acknowledged);
      SyncBox.quiesce(main, ada);
      var finishedUnheld = run("ada", "q");
      finish(finishedUnheld);
      var liveUnheld = run("ada", "r");

      assertEquals(List.of(finishedUnheld, liveUnheld), apply(node("ada"), node("uday")));
      SyncBox.quiesce(main, ada.syncsAs(UDAY));

      SyncBox.assertEqualToMain(main, ada);
      var onMain = new RunStore(main.db);
      assertEquals("ada", onMain.findById(acknowledged).orElseThrow().node(), "never re-stamped");
      assertEquals("uday", onMain.findById(finishedUnheld).orElseThrow().owner());
      assertEquals("uday", onMain.findById(liveUnheld).orElseThrow().owner());
      assertEquals("running", runs.findById(liveUnheld).orElseThrow().status(), "never removed");
    }
  }

  @Test
  void aMainBecomingANodeStampsOnlyTheRunsItMadeNeverOneAnotherBoxExecuted() throws Exception {
    var own = run(null, "p");
    finish(own);
    String madys;
    try (var asMain = new SyncBox(dir, "box");
        var mady = new SyncBox("mady")) {
      madys = DateTimeUtils.newId().toString();
      var id = madys;
      Acting.system(
          () ->
              new RunStore(mady.db)
                  .reserveDispatch(
                      id,
                      "acme",
                      null,
                      "mady",
                      "adhoc",
                      List.of(),
                      "claude-code",
                      "b",
                      "t",
                      "/l",
                      "u"));
      SyncBox.quiesce(asMain, mady);
    }

    assertEquals(List.of(own), apply(main(null), node("uday"), UNREACHABLE));

    assertEquals("uday", runs.findById(own).orElseThrow().owner());
    assertEquals("mady", runs.findById(madys).orElseThrow().node(), "mady's run stays hers");
    assertEquals("mady", runs.findById(madys).orElseThrow().owner());
  }

  @Test
  void aBoxThatStopsBeingANodeForgetsTheScopeAndTheCatalogMainNamedIt() throws Exception {
    new SyncScope(db).record(ProjectScope.of(List.of("acme")));
    new DatabaseCatalog(db).recordMain("cat-a");

    apply(node("ada"), main("ada"));

    assertTrue(new SyncScope(db).held().unrestricted());
    assertEquals(Optional.empty(), new DatabaseCatalog(db).main());
    assertTrue(written.get());
  }

  /**
   * 0.69.1: an address is not an identity. A node given a new address for its main keeps the main's
   * catalog, so its next round admits only the database it synced with; only one told it follows
   * another main ('--another-main') forgets it.
   */
  @Test
  void aNodeGivenANewAddressForItsMainKeepsTheCatalogAndOnlyAnotherMainForgetsIt()
      throws Exception {
    new DatabaseCatalog(db).recordMain("cat-a");
    var moved = new SyncConfig(SyncConfig.ROLE_NODE, "sail@10.0.0.9", "ada", "box");

    apply(node("ada"), moved);
    var kept = new DatabaseCatalog(db).main();
    HandleChange.apply(
        dbPath,
        moved,
        new SyncConfig(SyncConfig.ROLE_NODE, "sail@main2", "ada", "box"),
        target -> PipedSyncChannel.to(main.server(ADA)),
        OperatorCommand.PLAIN,
        () -> written.set(true),
        true);

    assertEquals(Optional.of("cat-a"), kept);
    assertEquals(Optional.empty(), new DatabaseCatalog(db).main());
  }

  @Test
  void aNodeRenamedStaysANodeAndKeepsTheScopeAndTheCatalogMainNamedIt() throws Exception {
    var granted = ProjectScope.of(List.of("acme"));
    new SyncScope(db).record(granted);
    new DatabaseCatalog(db).recordMain("cat-a");

    apply(node("ada"), node("uday"));

    assertEquals(granted, new SyncScope(db).held());
    assertEquals(Optional.of("cat-a"), new DatabaseCatalog(db).main());
    assertTrue(written.get());
  }

  @Test
  void aRoundStartedWhileTheHandleChangesWaitsForItAndOffersTheRunUnderTheNewHandle()
      throws Exception {
    var unheld = run("ada", "p");
    var opened = new AtomicInteger();
    var syncing =
        new SyncOperations(
            db,
            "box",
            dir.resolve("projects"),
            () -> node("uday"),
            target -> {
              opened.incrementAndGet();
              return PipedSyncChannel.to(main.server(UDAY));
            },
            SyncOperations.PLAIN_NOTICES);
    var failure = new AtomicReference<Throwable>();
    var round = new AtomicReference<Thread>();

    var stamped =
        apply(
            node("ada"),
            node("uday"),
            target -> {
              round.set(
                  Thread.ofVirtual()
                      .start(
                          () -> {
                            try {
                              syncing.sync(new SyncRequest(null));
                            } catch (Throwable e) {
                              failure.set(e);
                            }
                          }));
              FileMutexTest.awaitParked(round.get());
              assertEquals(0, opened.get(), "no round runs while the handle changes");
              return PipedSyncChannel.to(main.server(ADA));
            });
    round.get().join();

    assertEquals(null, failure.get());
    assertEquals(List.of(unheld), stamped);
    assertEquals(1, opened.get());
    assertEquals("uday", new RunStore(main.db).findById(unheld).orElseThrow().node());
    try (var box = new SyncBox(dir, "box").syncsAs(UDAY)) {
      SyncBox.assertConverged(main, box);
    }
  }

  @Test
  void aNodeThatCannotAskMainWhichRunsItTookChangesNothing() throws Exception {
    var unheld = run("ada", "p");

    var refused =
        assertThrows(
            IllegalStateException.class, () -> apply(node("ada"), node("uday"), UNREACHABLE));

    assertTrue(refused.getMessage().contains("from 'ada' to 'uday'"), refused.getMessage());
    assertTrue(refused.getMessage().contains("Connection refused"), refused.getMessage());
    assertFalse(written.get(), "nothing is written");
    assertEquals("ada", runs.findById(unheld).orElseThrow().node(), "nor re-stamped");
  }
}
