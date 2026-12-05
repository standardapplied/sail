/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.SpecStatus;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.engine.WatcherSpawner;
import ai.singlr.sail.harness.Harnesses;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.ActingAs;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.MessageStore;
import ai.singlr.sail.store.ReviewStore;
import ai.singlr.sail.store.RoomStore;
import ai.singlr.sail.store.RunStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.SpecStore;
import ai.singlr.sail.store.Sqlite;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CyclicBarrier;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * The rooms surface end-to-end through the real {@link SailOperations}: a chat-only room is
 * created, listed with activity decoration, messaged, and deleted without ever minting a spec — the
 * decouple's core promise — while a room holding specs refuses deletion.
 */
@ActingAs
class RoomsSurfaceTest {

  private static final String HANDLE = "uday";

  @TempDir Path tempDir;
  private Sqlite db;
  private SailOperations ops;
  private SpecStore specStore;
  private RoomStore roomStore;

  @BeforeEach
  void setUp() throws Exception {
    var yaml = tempDir.resolve("sail.yaml");
    Files.writeString(yaml, "name: acme\n");
    db = Sqlite.open(tempDir.resolve("rooms.db"));
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    specStore = new SpecStore(db);
    roomStore = new RoomStore(db);
    new FdeStore(db).add(HANDLE, null, null, "admin");
    ops =
        new SailOperations(
                new ShellExecutor(false),
                TestProjects.reading(yaml),
                WatcherSpawner::spawnProcess,
                null,
                specStore,
                new ReviewStore(db),
                new RunStore(db))
            .useMessages(new MessageStore(db))
            .useRooms(roomStore);
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  private static Actor admin() {
    return new Actor(HANDLE, Role.ADMIN, Actor.Lane.CLI);
  }

  private RoomDetailResponse create(String id, String title) {
    return Acting.system(
        () -> {
          var result =
              Actor.call(
                  admin(),
                  () ->
                      ops.createRoom(
                          RoomCreateRequest.fromMap(
                              Map.of("id", id, "project", "acme", "title", title)),
                          null));
          assertTrue(result instanceof Result.Success<RoomDetailResponse>, result.toString());
          return ((Result.Success<RoomDetailResponse>) result).value();
        });
  }

  @Test
  void aChatOnlyRoomLivesWithoutASpecAndNeverTouchesTheBoard() {
    var created = create("design-room", "Design talk");
    assertEquals("design-room", created.room().id());
    assertTrue(created.room().specIds().isEmpty(), "no spec is minted beside a chat room");
    assertTrue(specStore.findById("design-room").isEmpty(), "the board never sees it");

    var posted =
        Actor.call(
            admin(),
            () ->
                ops.postRoomMessage(
                    "design-room",
                    new SpecMessageRequest("hello chat-only world", null, MessageStore.Mark.PLAIN),
                    HANDLE));
    assertTrue(posted instanceof Result.Success<SpecMessageResponse>, posted.toString());

    var messages = ops.roomMessages("design-room", null, null, 10);
    assertEquals(
        1,
        ((Result.Success<SpecMessagesResponse>) messages).value().messages().size(),
        "a room with no spec still holds its conversation");

    var members = ops.roomMembers("design-room");
    assertTrue(
        ((Result.Success<RoomMembersResponse>) members).value().members().isEmpty(),
        "a fresh chat room seats nobody");

    var listed = Actor.call(admin(), () -> ops.rooms("acme"));
    var view = ((Result.Success<RoomsListResponse>) listed).value();
    assertEquals(1, view.rooms().size());
    assertNotNull(view.latestByRoom().get("design-room"), "the message decorates the rooms list");
  }

  @Test
  void theAgentsRosterDeclaresMemberModeSupportWithTheSeamRefusal() {
    var agents = ((Result.Success<AgentsResponse>) ops.agents()).value().agents();

    var claude =
        agents.stream()
            .filter(a -> a.harness().yamlName().equals("claude-code"))
            .findFirst()
            .orElseThrow();
    var codex =
        agents.stream()
            .filter(a -> a.harness().yamlName().equals("codex"))
            .findFirst()
            .orElseThrow();
    assertEquals(
        List.of("claude-code", "codex", "antigravity"),
        agents.stream().map(agent -> agent.harness().yamlName()).toList(),
        "every harness sail knows, in the order it lists them");
    assertTrue(claude.modes().stream().allMatch(AgentModeView::supported));
    assertTrue(
        claude.modes().stream().allMatch(mode -> mode.reason() == null),
        "a mode a harness supports carries no reason");
    var codexReadOnly =
        codex.modes().stream().filter(m -> m.mode().equals("read_only")).findFirst().orElseThrow();
    assertTrue(!codexReadOnly.supported(), "codex has no harness-enforced read-only session");
    assertEquals(
        Harnesses.of("codex").readOnlyRefusal().orElseThrow(),
        codexReadOnly.reason(),
        "the reason is the one the launch gate refuses with");
    var antigravity = Harnesses.of("antigravity");
    assertEquals(
        List.of(
            new AgentModeView("read_only", false, antigravity.readOnlyRefusal().orElseThrow()),
            new AgentModeView("full", false, antigravity.runRefusal().orElseThrow())),
        agents.getLast().modes(),
        "a harness Sail starts no run on seats in neither mode, each in its own words");
  }

  @Test
  void aDuplicateRoomIdIsRefusedAsConflict() {
    create("dup-room", "First");

    var second =
        Actor.call(
            admin(),
            () ->
                ops.createRoom(
                    RoomCreateRequest.fromMap(
                        Map.of("id", "dup-room", "project", "acme", "title", "Two")),
                    null));

    assertTrue(second instanceof Result.Failure<RoomDetailResponse>);
    assertEquals(ErrorCode.CONFLICT, ((Result.Failure<RoomDetailResponse>) second).errorCode());
  }

  @Test
  void aRoomIdAlreadyOwnedByASpecIsRefusedSoTheNewRoomIsNeverShadowed() {
    create("adas-room", "Ada's room");
    Acting.as(
        HANDLE,
        () ->
            specStore.create(
                new SpecStore.SpecRow(
                    "auth",
                    "acme",
                    "Auth",
                    SpecStatus.DRAFT,
                    HANDLE,
                    null,
                    null,
                    null,
                    null,
                    0,
                    HANDLE,
                    null,
                    null,
                    HANDLE,
                    List.of(),
                    List.of(),
                    "adas-room")));

    var shadowed =
        Actor.call(
            admin(),
            () ->
                ops.createRoom(
                    RoomCreateRequest.fromMap(
                        Map.of("id", "auth", "project", "acme", "title", "Namesake")),
                    null));

    assertTrue(shadowed instanceof Result.Failure<RoomDetailResponse>, shadowed.toString());
    var failure = (Result.Failure<RoomDetailResponse>) shadowed;
    assertEquals(ErrorCode.CONFLICT, failure.errorCode());
    assertTrue(failure.errorMessage().contains("Spec 'auth'"), failure.errorMessage());
    assertTrue(roomStore.findById("auth").isEmpty(), "no unaddressable room is left behind");
  }

  @Test
  void deleteTombstonesAChatRoomButRefusesARoomHoldingSpecs() {
    create("empty-room", "Empty");
    var deleted = Actor.call(admin(), () -> ops.deleteRoom("empty-room"));
    assertTrue(deleted instanceof Result.Success<RoomDeletedResponse>);
    assertTrue(roomStore.findById("empty-room").isEmpty());
    assertNotNull(roomStore.latestRev("empty-room"), "the deletion tombstones for sync");

    create("busy-room", "Busy");
    var spec =
        Actor.call(
            admin(),
            () ->
                ops.createGlobalSpec(
                    SpecCreateRequest.fromMap(
                        Map.of(
                            "id",
                            "work",
                            "title",
                            "Work",
                            "project",
                            "acme",
                            "room_id",
                            "busy-room"))));
    assertTrue(spec instanceof Result.Success<GlobalSpecCreatedResponse>, spec.toString());

    var refused = Actor.call(admin(), () -> ops.deleteRoom("busy-room"));
    assertTrue(refused instanceof Result.Failure<RoomDeletedResponse>);
    assertEquals(ErrorCode.CONFLICT, ((Result.Failure<RoomDeletedResponse>) refused).errorCode());

    var detail = ((Result.Success<RoomDetailResponse>) ops.room("busy-room")).value();
    assertEquals(List.of("work"), detail.room().specIds());
  }

  @Test
  void invalidCreatesAndMissingRoomsFailLoudly() {
    var noTitle =
        Actor.call(
            admin(),
            () ->
                ops.createRoom(
                    RoomCreateRequest.fromMap(Map.of("id", "x-room", "project", "acme")), null));
    assertEquals(
        ErrorCode.INVALID_REQUEST, ((Result.Failure<RoomDetailResponse>) noTitle).errorCode());

    var badWake =
        Actor.call(
            admin(),
            () ->
                ops.createRoom(
                    RoomCreateRequest.fromMap(
                        Map.of(
                            "id", "y-room", "project", "acme", "title", "Y", "wake", "sometimes")),
                    null));
    assertEquals(
        ErrorCode.INVALID_REQUEST, ((Result.Failure<RoomDetailResponse>) badWake).errorCode());

    var missing = ops.room("ghost-room");
    assertEquals(
        ErrorCode.ROOM_NOT_FOUND, ((Result.Failure<RoomDetailResponse>) missing).errorCode());

    var missingPost =
        Actor.call(
            admin(),
            () ->
                ops.postRoomMessage(
                    "ghost-room",
                    new SpecMessageRequest("hi", null, MessageStore.Mark.PLAIN),
                    HANDLE));
    assertEquals(
        ErrorCode.ROOM_NOT_FOUND, ((Result.Failure<SpecMessageResponse>) missingPost).errorCode());
  }

  @Test
  void aValidWakeModeIsAcceptedAndListsAcrossAllProjects() {
    var created =
        Actor.call(
            admin(),
            () ->
                ops.createRoom(
                    RoomCreateRequest.fromMap(
                        Map.of(
                            "id",
                            "wakey-room",
                            "project",
                            "acme",
                            "title",
                            "Wakey",
                            "wake",
                            "mention")),
                    null));
    assertEquals("mention", ((Result.Success<RoomDetailResponse>) created).value().room().wake());

    var all = Actor.call(admin(), () -> ops.rooms(null));
    assertEquals(1, ((Result.Success<RoomsListResponse>) all).value().rooms().size());
  }

  @Test
  void aBoxWithoutARoomAggregateRefusesTheRoomsSurfaceLoudly() throws Exception {
    var yaml = tempDir.resolve("sail-norooms.yaml");
    Files.writeString(yaml, "name: acme\n");
    var unwired =
        new SailOperations(
                new ShellExecutor(false),
                TestProjects.reading(yaml),
                WatcherSpawner::spawnProcess,
                null,
                specStore,
                new ReviewStore(db),
                new RunStore(db))
            .useMessages(new MessageStore(db));

    assertEquals(
        ErrorCode.COMMAND_FAILED,
        ((Result.Failure<RoomDetailResponse>)
                Actor.call(
                    admin(),
                    () ->
                        unwired.createRoom(
                            RoomCreateRequest.fromMap(
                                Map.of("id", "z-room", "project", "acme", "title", "Z")),
                            null)))
            .errorCode());
    assertEquals(
        ErrorCode.COMMAND_FAILED,
        ((Result.Failure<RoomsListResponse>) Actor.call(admin(), () -> unwired.rooms(null)))
            .errorCode());
    assertEquals(
        ErrorCode.COMMAND_FAILED,
        ((Result.Failure<RoomDetailResponse>) unwired.room("any")).errorCode());
    assertEquals(
        ErrorCode.COMMAND_FAILED,
        ((Result.Failure<RoomDeletedResponse>) Actor.call(admin(), () -> unwired.deleteRoom("any")))
            .errorCode());
  }

  @Test
  void aBoxWithoutAMessageStoreServesRoomsUndecorated() throws Exception {
    var yaml = tempDir.resolve("sail-nomsg.yaml");
    Files.writeString(yaml, "name: acme\n");
    var quiet =
        new SailOperations(
                new ShellExecutor(false),
                TestProjects.reading(yaml),
                WatcherSpawner::spawnProcess,
                null,
                specStore,
                new ReviewStore(db),
                new RunStore(db))
            .useRooms(roomStore);
    create("quiet-room", "Quiet");

    var listed =
        ((Result.Success<RoomsListResponse>) Actor.call(admin(), () -> quiet.rooms("acme")))
            .value();
    assertTrue(listed.latestByRoom().isEmpty(), "no message store, no decoration");
    var detail = ((Result.Success<RoomDetailResponse>) quiet.room("quiet-room")).value();
    assertEquals("quiet-room", detail.room().id());
  }

  @Test
  void roomMessageCursorsAndUnknownDeletesFailLoudly() {
    create("cursor-room", "Cursors");

    var both = ops.roomMessages("cursor-room", "a", "b", 10);
    assertEquals(ErrorCode.BAD_REQUEST, ((Result.Failure<SpecMessagesResponse>) both).errorCode());

    var badCursor = ops.roomMessages("cursor-room", null, "not-a-uuid", 10);
    assertEquals(
        ErrorCode.BAD_REQUEST, ((Result.Failure<SpecMessagesResponse>) badCursor).errorCode());

    var ghostDelete = Actor.call(admin(), () -> ops.deleteRoom("ghost-room"));
    assertEquals(
        ErrorCode.ROOM_NOT_FOUND, ((Result.Failure<RoomDeletedResponse>) ghostDelete).errorCode());
  }

  @Test
  void blankIdentityFieldsOnCreateAreEachRefused() {
    var blankId =
        Actor.call(
            admin(), () -> ops.createRoom(new RoomCreateRequest(" ", "acme", "T", null), null));
    assertEquals(
        ErrorCode.INVALID_REQUEST, ((Result.Failure<RoomDetailResponse>) blankId).errorCode());

    var blankProject =
        Actor.call(
            admin(), () -> ops.createRoom(new RoomCreateRequest("p-room", " ", "T", null), null));
    assertEquals(
        ErrorCode.INVALID_REQUEST, ((Result.Failure<RoomDetailResponse>) blankProject).errorCode());
  }

  @Test
  void aBoxWithoutAnyStoresAnswersTheRoomDoorWithNotFound() throws Exception {
    var yaml = tempDir.resolve("sail-bare.yaml");
    Files.writeString(yaml, "name: acme\n");
    var bare =
        new SailOperations(
            new ShellExecutor(false),
            TestProjects.reading(yaml),
            WatcherSpawner::spawnProcess,
            null,
            null,
            new ReviewStore(db),
            new RunStore(db));
    var posted =
        Actor.call(
            admin(),
            () ->
                bare.postRoomMessage(
                    "anywhere",
                    new SpecMessageRequest("hi", null, MessageStore.Mark.PLAIN),
                    HANDLE));
    assertEquals(
        ErrorCode.ROOM_NOT_FOUND, ((Result.Failure<SpecMessageResponse>) posted).errorCode());

    var specless =
        new SailOperations(
                new ShellExecutor(false),
                TestProjects.reading(yaml),
                WatcherSpawner::spawnProcess,
                null,
                null,
                new ReviewStore(db),
                new RunStore(db))
            .useRooms(roomStore);
    create("no-spec-store", "NoSpecs");
    var listed =
        ((Result.Success<RoomsListResponse>) Actor.call(admin(), () -> specless.rooms(null)))
            .value();
    assertTrue(
        listed.rooms().stream().allMatch(view -> view.specIds().isEmpty()),
        "a box without a spec store lists rooms with empty attachments");
  }

  @Test
  void aSpecsIdentityRoomAnswersOnTheRoomDoorEvenBeforeItsRowExists() {
    Acting.as(
        HANDLE,
        () ->
            specStore.create(
                new SpecStore.SpecRow(
                    "legacy",
                    "acme",
                    "Legacy spec",
                    SpecStatus.DRAFT,
                    HANDLE,
                    null,
                    null,
                    null,
                    null,
                    0,
                    HANDLE,
                    null,
                    null,
                    HANDLE,
                    List.of(),
                    List.of())));

    var posted =
        Actor.call(
            admin(),
            () ->
                ops.postRoomMessage(
                    "legacy",
                    new SpecMessageRequest("via room door", null, MessageStore.Mark.PLAIN),
                    HANDLE));

    assertTrue(
        posted instanceof Result.Success<SpecMessageResponse>,
        "a pre-decouple spec without a room row still answers on the room door");
  }

  @Test
  void deletionNeverOrphansASpecOntoATombstonedRoom() throws Exception {
    for (var i = 0; i < 150; i++) {
      var roomId = "race-room-" + i;
      var specId = "race-spec-" + i;
      create(roomId, "Race");
      var barrier = new CyclicBarrier(2);
      var deleter =
          Thread.ofVirtual()
              .start(
                  () -> {
                    align(barrier);
                    Actor.call(admin(), () -> ops.deleteRoom(roomId));
                  });
      var binder =
          Thread.ofVirtual()
              .start(
                  () -> {
                    align(barrier);
                    Actor.call(
                        admin(),
                        () ->
                            ops.createGlobalSpec(
                                SpecCreateRequest.fromMap(
                                    Map.of(
                                        "id", specId, "title", "Race", "project", "acme", "room_id",
                                        roomId))));
                  });
      deleter.join();
      binder.join();
      if (specStore.findById(specId).isPresent()) {
        assertTrue(
            roomStore.findById(roomId).isPresent(),
            "iteration " + i + ": spec '" + specId + "' bound to a room tombstoned underneath it");
      }
    }
  }

  private static void align(CyclicBarrier barrier) {
    try {
      barrier.await();
    } catch (Exception interrupted) {
      throw new IllegalStateException(interrupted);
    }
  }
}
