/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TokenStore;
import java.util.function.Supplier;

/**
 * The API's production authentication over a test database, on a box with no operator handle unless
 * a test names one.
 */
public final class TestAuth {

  private TestAuth() {}

  /** The role rule over {@code db}'s roster, on a box that operates as no FDE. */
  public static RoleRule roles(Sqlite db) {
    return roles(db, (String) null);
  }

  /** The role rule over {@code db}'s roster, on a box whose operator handle is {@code handle}. */
  public static RoleRule roles(Sqlite db, String handle) {
    return new RoleRule(() -> handle, new FdeStore(db));
  }

  /** Bearer-token authentication over {@code db}. */
  public static TokenAuth tokens(Sqlite db) {
    return new TokenAuth(new TokenStore(db), roles(db));
  }

  /** Session-then-token authentication over {@code db}, as {@code sail server start} wires it. */
  public static SessionAwareAuth sessions(Sqlite db) {
    return sessions(db, (String) null);
  }

  /**
   * Session-then-token authentication over {@code db} on a box whose operator is {@code handle}.
   */
  public static SessionAwareAuth sessions(Sqlite db, String handle) {
    return sessions(db, () -> handle);
  }

  /** Session-then-token authentication over {@code db} on a box whose handle may change. */
  public static SessionAwareAuth sessions(Sqlite db, Supplier<String> handle) {
    var roles = new RoleRule(handle, new FdeStore(db));
    return new SessionAwareAuth(
        new AuthSessionStore(db), roles, new TokenAuth(new TokenStore(db), roles));
  }

  /** Runs {@code work} as this box's CLI operator, as the host CLI binds it. */
  public static <T> T asOperator(HostOperations operations, Supplier<T> work) {
    return Actor.call(operations.identity().operator(), work::get);
  }
}
