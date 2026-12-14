/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.api.TestAuth;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.pty.PtyIdentity;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.HeldProjects;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.io.IOException;
import java.time.Duration;
import java.util.List;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/** The terminal door: who a PTY session acts as. */
class HostAccessTest {

  private Sqlite db;
  private HostAccess access;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    HeldProjects.hold(db, "acme");
    var fdes = new FdeStore(db);
    Acting.system(
        () -> {
          fdes.add("root", "Root", "root@x", "admin");
          fdes.add("ada", "Ada", "ada@x", "member");
          fdes.add("vic", "Vic", "vic@x", "viewer");
        });
    access = new HostAccess(db, TestAuth.roles(db, "root"));
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void aSessionWithNoTokenIsTheBoxsPersonOnTheCliLaneAndABoxWithNoneIsRefused() throws IOException {
    var adas = new HostAccess(db, TestAuth.roles(db, "ada"));

    assertEquals(
        new PtyIdentity.Person(new Actor("root", Role.ADMIN, Actor.Lane.CLI)),
        access.identity(null));
    assertEquals(
        new PtyIdentity.Person(new Actor("ada", Role.ADMIN, Actor.Lane.CLI)), adas.identity(" "));
    assertThrows(
        Remedied.Io.class,
        () -> new HostAccess(db, TestAuth.roles(db, (String) null)).identity(null));
    assertEquals(
        "Session token is not valid or has expired.",
        assertThrows(IOException.class, () -> access.identity("nope")).getMessage());
    db.execute("UPDATE fdes SET status = 'disabled' WHERE handle = 'ada'");
    assertThrows(Remedied.Io.class, () -> adas.identity(null));
  }

  @Test
  void aSessionTokenIsItsFdeOnTheApiLaneWithItsRoleAndScope() throws IOException {
    var sessions = new AuthSessionStore(db);
    var fdes = new FdeStore(db);
    fdes.restrict("ada");
    fdes.grant("ada", "acme");
    var root = sessions.create(fdes.byHandle("root").orElseThrow().id(), Duration.ofHours(1));
    var ada = sessions.create(fdes.byHandle("ada").orElseThrow().id(), Duration.ofHours(1));

    assertEquals(
        new PtyIdentity.Person(new Actor("root", Role.ADMIN, Actor.Lane.API)),
        access.identity(root.token()));
    assertEquals(
        new PtyIdentity.Person(
            new Actor("ada", Role.MEMBER, Actor.Lane.API)
                .withScope(ProjectScope.of(List.of("acme")))),
        access.identity(ada.token()));
  }
}
