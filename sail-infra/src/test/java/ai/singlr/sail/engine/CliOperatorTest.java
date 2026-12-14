/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.api.ApiException;
import ai.singlr.sail.api.ErrorCode;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.nio.file.Path;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class CliOperatorTest {

  @TempDir Path dir;

  @Test
  void aBoxIsOperatedByAnAdminOnTheCliLane() {
    assertEquals(new Actor("uday", Role.ADMIN, Actor.Lane.CLI), CliOperator.of("uday", null));
    assertEquals(new Actor(null, Role.ADMIN, Actor.Lane.CLI), CliOperator.of((String) null, null));
  }

  @Test
  void aDisabledOperatorIsRefused() {
    try (var db = roster()) {
      var fdes = new FdeStore(db);
      fdes.add("mady", null, "mady@x.dev", "member");
      db.execute("UPDATE fdes SET status = 'disabled' WHERE handle = 'mady'");

      var refused = assertThrows(ApiException.class, () -> CliOperator.of("mady", fdes));

      assertEquals(ErrorCode.CONFLICT, refused.failure().errorCode());
      assertTrue(refused.getMessage().contains("mady"), refused.getMessage());
    }
  }

  private Sqlite roster() {
    var db = Sqlite.open(dir.resolve("roster.db"));
    new SchemaManager(db).migrate();
    return db;
  }
}
