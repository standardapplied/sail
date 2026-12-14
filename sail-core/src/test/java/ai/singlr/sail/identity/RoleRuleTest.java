/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.identity;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.identity.RoleRule.Credential;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.time.Duration;
import java.util.List;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class RoleRuleTest {

  private static final String OPERATOR = "uday";

  private Sqlite db;
  private FdeStore roster;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    roster = new FdeStore(db);
    roster.add("uday", null, null, "member");
    roster.add("mady", null, null, "member");
    roster.add("raj", null, null, "admin");
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  private Optional<Role> roleOf(String boxHandle, String handle, Role cap) {
    return roleOf(new RoleRule(() -> boxHandle, roster), handle, cap);
  }

  /** The role {@code rule} gives a credential naming FDE {@code handle}, minted as {@code cap}. */
  private static Optional<Role> roleOf(RoleRule rule, String handle, Role cap) {
    return rule.principal(new Credential.Person(handle, cap, Actor.Lane.API)).map(Actor::role);
  }

  /** The role {@code rule} gives a credential naming no FDE, minted as {@code cap}. */
  private static Optional<Role> unbound(RoleRule rule, Role cap) {
    return rule.principal(new Credential.Machine(cap)).map(Actor::role);
  }

  @Test
  void theOperatorIsAdminWhateverTheRoster() {
    assertEquals(Optional.of(Role.ADMIN), roleOf(OPERATOR, "uday", Role.ADMIN));
  }

  @Test
  void everyOtherFdeActsWithItsRosterRole() {
    assertEquals(Optional.of(Role.MEMBER), roleOf(OPERATOR, "mady", Role.ADMIN));
    assertEquals(Optional.of(Role.ADMIN), roleOf(OPERATOR, "raj", Role.ADMIN));
  }

  @Test
  void theCredentialsOwnRoleCapsWhateverTheRosterOrTheBoxGives() {
    assertEquals(Optional.of(Role.VIEWER), roleOf(OPERATOR, "uday", Role.VIEWER));
    assertEquals(Optional.of(Role.MEMBER), roleOf(OPERATOR, "raj", Role.MEMBER));
  }

  @Test
  void aDemotedFdeActsWithItsDemotedRole() {
    roster.update("raj", null, null, "viewer");

    assertEquals(Optional.of(Role.VIEWER), roleOf(OPERATOR, "raj", Role.ADMIN));
  }

  @Test
  void aDisabledFdeIsRefusedEvenAsTheOperator() {
    db.execute("UPDATE fdes SET status = 'disabled' WHERE handle IN ('uday', 'mady')");

    assertEquals(Optional.empty(), roleOf(OPERATOR, "uday", Role.ADMIN));
    assertEquals(Optional.empty(), roleOf(OPERATOR, "mady", Role.ADMIN));
  }

  @Test
  void anFdeTheRosterDoesNotKnowIsRefusedUnlessItIsTheOperator() {
    assertEquals(Optional.empty(), roleOf(OPERATOR, "stranger", Role.ADMIN));
    assertEquals(
        Optional.of(Role.ADMIN), roleOf(new RoleRule(() -> "root", roster), "root", Role.ADMIN));
  }

  @Test
  void aBlankHandleIsNoFdeAndABoxWithNoRosterKnowsOnlyItsOperator() {
    assertEquals(Optional.empty(), roleOf(OPERATOR, " ", Role.ADMIN));
    assertEquals(Optional.empty(), roleOf(OPERATOR, null, Role.ADMIN));
    var bare = new RoleRule(() -> OPERATOR, null);
    assertEquals(Optional.of(Role.ADMIN), roleOf(bare, "uday", Role.ADMIN));
    assertEquals(Optional.empty(), roleOf(bare, "mady", Role.ADMIN));
  }

  @Test
  void aCredentialNamingNoFdeActsAsTheBoxsFdeOrAdminWhenUnset() {
    assertEquals(
        Optional.of(Role.ADMIN), unbound(new RoleRule(() -> OPERATOR, roster), Role.ADMIN));
    assertEquals(
        Optional.of(Role.MEMBER), unbound(new RoleRule(() -> OPERATOR, roster), Role.MEMBER));
    assertEquals(
        Optional.of(Role.ADMIN),
        unbound(new RoleRule(() -> null, roster), Role.ADMIN),
        "a box with no handle has no FDE to cap it");
  }

  @Test
  void aRoleIsCappedByTheLesserOfTheTwo() {
    assertEquals(Role.MEMBER, Role.ADMIN.cappedBy(Role.MEMBER));
    assertEquals(Role.VIEWER, Role.VIEWER.cappedBy(Role.ADMIN));
    assertEquals(Role.MEMBER, Role.MEMBER.cappedBy(Role.MEMBER));
    assertEquals("viewer", Role.VIEWER.attribute());
  }

  @Test
  void theOperatorIsNeverScopedWhateverTheRosterSaysAndAnActorCarriesItsRoleAndScopeTogether() {
    roster.restrict("uday");
    roster.restrict("mady");
    roster.grant("mady", "alpha");
    var rule = new RoleRule(() -> OPERATOR, roster);

    assertEquals(
        Optional.of(ProjectScope.all()),
        rule.principal(Credential.person("uday", Actor.Lane.API)).map(Actor::scope),
        "the box's own FDE acts as an admin");
    assertEquals(
        Optional.of(new Actor("uday", Role.ADMIN, Actor.Lane.API)),
        rule.principal(Credential.person("uday", Actor.Lane.API)));
    assertEquals(
        Optional.of(
            new Actor("mady", Role.MEMBER, Actor.Lane.CLI)
                .withScope(ProjectScope.of(List.of("alpha")))),
        rule.principal(Credential.person("mady", Actor.Lane.CLI)));
    assertEquals(Optional.empty(), rule.principal(Credential.person("nobody", Actor.Lane.API)));
    assertEquals(
        Optional.of(ProjectScope.all()),
        new RoleRule(() -> OPERATOR, null)
            .principal(new Credential.Machine(Role.ADMIN))
            .map(Actor::scope),
        "a box that keeps no roster scopes no one");
  }

  @Test
  void aPersonAndATokenActAsTheFdeTheyNameWithItsRoleCappedAndItsScope() {
    roster.restrict("mady");
    roster.grant("mady", "alpha");
    var rule = new RoleRule(() -> OPERATOR, roster);
    var alpha = ProjectScope.of(List.of("alpha"));

    assertEquals(
        Optional.of(new Actor("mady", Role.VIEWER, Actor.Lane.API).withScope(alpha)),
        rule.principal(Credential.token("mady", "viewer")));
    assertEquals(
        Optional.of(new Actor("raj", Role.ADMIN, Actor.Lane.API)),
        rule.principal(Credential.token("raj", "admin")));
    assertEquals(
        Optional.of(new Actor("raj", Role.ADMIN, Actor.Lane.CLI)),
        rule.principal(Credential.person("raj", Actor.Lane.CLI)));
    assertEquals(
        Optional.of(new Actor("raj", Role.ADMIN, Actor.Lane.API)),
        rule.principal(Credential.person("raj", Actor.Lane.API)),
        "a person's own credential carries their whole role");
  }

  @Test
  void aSessionIsItsPersonWithThePrincipalTheRuleGivesThemOrNothing() {
    var rule = new RoleRule(() -> OPERATOR, roster);
    var sessions = new AuthSessionStore(db);
    var mady = sessions.create(roster.byHandle("mady").orElseThrow().id(), Duration.ofMinutes(1));

    assertEquals(Optional.empty(), rule.session(sessions, "sess_bogus", Actor.Lane.API));
    assertEquals(
        Optional.of(new Actor("mady", Role.MEMBER, Actor.Lane.API)),
        rule.session(sessions, mady.token(), Actor.Lane.API).orElseThrow().principal());
    db.execute("UPDATE fdes SET status = 'disabled' WHERE handle = 'mady'");
    assertEquals(
        Optional.empty(),
        rule.session(sessions, mady.token(), Actor.Lane.API).orElseThrow().principal(),
        "a disabled FDE's session is its person, refused a principal");
    assertEquals(
        Optional.empty(),
        new RoleRule(() -> OPERATOR, null).session(sessions, mady.token(), Actor.Lane.API),
        "a box that keeps no roster knows no session's person");
  }

  @Test
  void aCredentialNamingNoOneHereIsRefused() {
    var rule = new RoleRule(() -> OPERATOR, roster);
    db.execute("UPDATE fdes SET status = 'disabled' WHERE handle = 'mady'");

    assertEquals(Optional.empty(), rule.principal(Credential.person(" ", Actor.Lane.API)));
    assertEquals(Optional.empty(), rule.principal(Credential.token("mady", "member")));
    roster.add("stranger", null, null, "admin");
    assertEquals(
        Optional.empty(),
        new RoleRule(() -> OPERATOR, null).principal(Credential.person("stranger", Actor.Lane.API)),
        "a box that keeps no roster knows no one but its operator");
    assertThrows(NullPointerException.class, () -> rule.principal(null));
  }

  @Test
  void theBoxsOwnCredentialsAndAMachineTokenActWithTheBoxFdesRole() {
    var rule = new RoleRule(() -> OPERATOR, roster);

    assertEquals(
        Optional.of(new Actor("uday", Role.ADMIN, Actor.Lane.CLI)),
        rule.principal(Credential.box()));
    assertEquals(
        Optional.of(new Actor("uday", Role.VIEWER, Actor.Lane.API)),
        rule.principal(Credential.hostToken("viewer")));
    assertEquals(
        Optional.of(new Actor(null, Role.ADMIN, Actor.Lane.API)),
        rule.principal(Credential.machine("admin")));
    assertEquals(
        Optional.of(new Actor(null, Role.VIEWER, Actor.Lane.API)),
        rule.principal(Credential.machine("viewer")));
    assertEquals(
        Optional.of(new Actor(null, Role.ADMIN, Actor.Lane.CLI)),
        new RoleRule(() -> null, roster).principal(Credential.box()),
        "a box with no handle has no FDE to be, and its root is an admin");
  }
}
