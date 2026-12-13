/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.api.OperationsFactory;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.store.ChatStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.RoomStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Instant;
import java.util.List;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class PtyHostAccessAdmissionTest {

  @TempDir Path dir;
  private Path path;
  private PtyHostAccess admission;

  @BeforeEach
  void seed() {
    Acting.system(
        () -> {
          path = dir.resolve("cp.db");
          try (var db = Sqlite.open(path)) {
            new SchemaManager(db).migrate();
            HeldProjects.hold(db, "acme");
            var fdes = new FdeStore(db);
            fdes.add("ada", "Ada", null, "member");
            fdes.add("mallory", "Mallory", null, "member");
            fdes.add("root", "Root", null, "admin");
            fdes.add("peek", "Peek", null, "viewer");
            new RoomStore(db)
                .create(
                    new RoomStore.RoomRow(
                        "adas-room",
                        "acme",
                        "Ada's room",
                        "ada",
                        "on",
                        null,
                        "ada",
                        null,
                        null,
                        "ada"));
            Acting.as(
                "ada",
                () ->
                    new RoomStore(db)
                        .create(
                            new RoomStore.RoomRow(
                                "open-room",
                                "acme",
                                "Unassigned",
                                null,
                                "on",
                                null,
                                null,
                                null,
                                null,
                                null)));
          }
          admission = new PtyHostAccess(() -> OperationsFactory.open(path));
        });
  }

  private String refusal(String room, String project, PtyIdentity.Person who) {
    return assertThrows(IOException.class, () -> admission.room(room, project, who)).getMessage();
  }

  private static final String CHAT = "0192f0c0-0000-7000-8000-000000000001";
  private static final String ENDED = "0192f0c0-0000-7000-8000-000000000002";
  private static final String ELSEWHERE = "0192f0c0-0000-7000-8000-000000000003";

  private void chats() {
    Acting.system(
        () -> {
          try (var db = Sqlite.open(path)) {
            var ada = new FdeStore(db).byHandle("ada").orElseThrow().id();
            var store = new ChatStore(db);
            var at = Instant.parse("2026-12-03T10:00:00Z");
            for (var chat : List.of(CHAT, ENDED)) {
              store.open(chat(chat, ada, "dock", at));
            }
            store.open(chat(ELSEWHERE, ada, "spare", at));
            store.ended(ENDED, at);
          }
        });
  }

  private static ChatStore.Chat chat(String id, String opener, String workspace, Instant at) {
    return new ChatStore.Chat(
        id,
        opener,
        "acme",
        workspace,
        "claude-code",
        "ask",
        false,
        null,
        false,
        false,
        0,
        at,
        null,
        null);
  }

  private static PtyIdentity.Person person(String handle, Role role) {
    return new PtyIdentity.Person(new Actor(handle, role, Actor.Lane.API));
  }

  /**
   * A chat takes what is attached only from the person who opened it, in its own workspace, while
   * it is open: an admin who may enter the workspace is not its person, and an id of no chat, of an
   * ended one or of another workspace's is none.
   */
  @Test
  void aChatTakesDropsOnlyFromItsOpenerInItsWorkspaceWhileItIsOpen() {
    chats();
    var ada = person("ada", Role.MEMBER);

    assertTrue(admission.chat("acme", "dock", CHAT, ada));
    assertFalse(admission.chat("acme", "dock", CHAT, person("mallory", Role.MEMBER)));
    assertFalse(admission.chat("acme", "dock", CHAT, person("root", Role.ADMIN)));
    assertFalse(admission.chat("acme", "dock", CHAT, person("nobody", Role.MEMBER)));
    assertFalse(admission.chat("acme", "dock", ENDED, ada));
    assertFalse(admission.chat("acme", "dock", ELSEWHERE, ada));
    assertFalse(admission.chat("acme", "spare", CHAT, ada));
    assertFalse(admission.chat("beta", "dock", CHAT, ada));
    assertFalse(admission.chat("acme", "dock", "in-dock", ada));
  }

  /** A sweep keeps the folders of a workspace's open chats: its own, and none that ended. */
  @Test
  void aWorkspacesOpenChatsAreItsOwnAndNoneThatEnded() {
    chats();

    assertEquals(List.of(CHAT), admission.chats("acme-dock"));
    assertEquals(List.of(ELSEWHERE), admission.chats("acme-spare"));
    assertEquals(List.of(), admission.chats("acme"));
  }

  @Test
  void theRoomsAssigneeAndAnAdminMayPinASessionThere() {
    assertDoesNotThrow(
        () ->
            admission.room(
                "adas-room",
                "acme",
                new PtyIdentity.Person(new Actor("ada", Role.MEMBER, Actor.Lane.API))));
    assertDoesNotThrow(
        () ->
            admission.room(
                "adas-room",
                "acme",
                new PtyIdentity.Person(new Actor("root", Role.ADMIN, Actor.Lane.API))));
  }

  @Test
  void anotherMemberPinsButAViewerIsRefusedByTheRoomsPostRight() {
    assertDoesNotThrow(
        () ->
            admission.room(
                "adas-room",
                "acme",
                new PtyIdentity.Person(new Actor("mallory", Role.MEMBER, Actor.Lane.API))),
        "every writer of the project may speak in its rooms");
    assertEquals(
        "Your credential is read-only and cannot post in rooms. Ask an admin for a member or admin"
            + " credential.",
        refusal(
            "adas-room",
            "acme",
            new PtyIdentity.Person(new Actor("peek", Role.VIEWER, Actor.Lane.API))),
        "the role the host resolved for the person decides");
  }

  @Test
  void aTerminalOpensInAProjectItsPersonHoldsOnThisBoxAndNoOther() {
    assertDoesNotThrow(
        () ->
            admission.project(
                "acme", new PtyIdentity.Person(new Actor("peek", Role.VIEWER, Actor.Lane.API))),
        "a viewer's terminal stays allowed");
    assertEquals(
        "Project 'acme' is not in the catalog. Create it with 'sail project create acme', or sync"
            + " it from main with 'sail sync'.",
        assertThrows(
                IOException.class,
                () ->
                    admission.project(
                        "acme",
                        new PtyIdentity.Person(
                            new Actor("mallory", Role.MEMBER, Actor.Lane.API)
                                .withScope(ProjectScope.of(List.of("beta"))))))
            .getMessage());
  }

  /**
   * Asked once a session runs: a workspace is whose it was when it was entered, and a template is
   * its editor's alone, so with no edit open nobody keeps a session there.
   */
  @Test
  void aSessionThatRunsIsAskedAgainOnlyOfATemplate() {
    var root = new PtyIdentity.Person(new Actor("root", Role.ADMIN, Actor.Lane.API));

    assertDoesNotThrow(() -> admission.entered("acme", "fix-login", root));
    assertEquals(
        "Only the person editing acme's template opens its terminal. Take the edit over in the"
            + " channel's Environment, or ask its editor.",
        assertThrows(IOException.class, () -> admission.entered("acme", "-tmpl", root))
            .getMessage());
    assertDoesNotThrow(() -> admission.typing("acme", "fix-login", root));
    assertEquals(
        "Only the person editing acme's template opens its terminal. Take the edit over in the"
            + " channel's Environment, or ask its editor.",
        assertThrows(IOException.class, () -> admission.typing("acme", "-tmpl", root)).getMessage(),
        "and so does each sweep of one that runs");
  }

  @Test
  void anUnassignedRoomIsPinnedByEveryWriterOfItsProject() {
    assertDoesNotThrow(
        () ->
            admission.room(
                "open-room",
                "acme",
                new PtyIdentity.Person(new Actor("ada", Role.MEMBER, Actor.Lane.API))));
    assertDoesNotThrow(
        () ->
            admission.room(
                "open-room",
                "acme",
                new PtyIdentity.Person(new Actor("mallory", Role.MEMBER, Actor.Lane.API))));
  }

  @Test
  void aMissingRoomOrTheWrongProjectIsRefusedBeforeAnyRightIsConsulted() {
    assertTrue(
        refusal(
                "ghost",
                "acme",
                new PtyIdentity.Person(new Actor("root", Role.ADMIN, Actor.Lane.API)))
            .contains("not found"));
    var elsewhere =
        refusal(
            "adas-room",
            "beta",
            new PtyIdentity.Person(new Actor("root", Role.ADMIN, Actor.Lane.API)));
    assertTrue(elsewhere.contains("--project acme"), elsewhere);
    var unprojected =
        refusal(
            "adas-room", "", new PtyIdentity.Person(new Actor("root", Role.ADMIN, Actor.Lane.API)));
    assertTrue(unprojected.contains("--project acme"), unprojected);
  }
}
