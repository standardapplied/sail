/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.ProjectScope;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.PreferenceStore.StartsIn;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.SchemaManager;
import ai.singlr.sail.store.Sqlite;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.TimeUnit;
import java.util.function.Supplier;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.Timeout;

/**
 * A person's own preference on this box: {@code chat} until they set another, each person's their
 * own, a viewer's too; three words and one field taken, anything else refused; no agent, container
 * credential or credential of no person reaches one.
 */
@Timeout(value = 60, unit = TimeUnit.SECONDS)
class PreferenceOperationsTest {

  private Sqlite db;
  private PreferenceOperations preferences;

  @BeforeEach
  void aBoxWithAMemberAViewerAndAnAdmin() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var fdes = new FdeStore(db);
    Acting.system(
        () -> {
          fdes.add("maya", "Maya", "maya@example.com", "member");
          fdes.add("vik", "Vik", null, "viewer");
          var projects = new ProjectStore(db);
          projects.upsert(TestDefinitions.named("acme"));
          projects.upsert(TestDefinitions.named("beta"));
          return fdes.add("ana", "Ana", "ana@example.com", "admin");
        });
    preferences = new PreferenceOperations(db);
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  /** L8: a person who never set it starts in a chat. */
  @Test
  void aNewPersonStartsInAChat() {
    assertEquals(
        Map.of("session_form", "chat"), as("maya", Role.MEMBER, () -> preferences.read()).toMap());
  }

  /** L9: each person sets their own, a viewer too, and reads back what they set. */
  @Test
  void eachPersonSetsTheirOwnAViewerToo() {
    var set = as("vik", Role.VIEWER, () -> preferences.keep(Map.of("session_form", "terminal")));
    as("ana", Role.ADMIN, () -> preferences.keep(Map.of("session_form", "both")));

    assertEquals(Map.of("session_form", "terminal"), set.toMap());
    assertEquals(
        List.of(StartsIn.TERMINAL, StartsIn.BOTH, StartsIn.CHAT),
        List.of(
            as("vik", Role.VIEWER, () -> preferences.read()).sessionForm(),
            as("ana", Role.ADMIN, () -> preferences.read()).sessionForm(),
            as("maya", Role.MEMBER, () -> preferences.read()).sessionForm()));
    as("vik", Role.VIEWER, () -> preferences.keep(Map.of("session_form", "chat")));
    assertEquals(StartsIn.CHAT, as("vik", Role.VIEWER, () -> preferences.read()).sessionForm());
  }

  /** I5, I9: three fixed words and one field; anything else is refused and nothing kept. */
  @Test
  void anyOtherValueOrFieldIsRefusedAndNothingKept() {
    var extra = new HashMap<String, Object>(Map.of("session_form", "chat", "theme", "dark"));
    var none = new HashMap<String, Object>();
    none.put("session_form", null);
    var refusals =
        List.<Map<String, Object>>of(
                Map.of("session_form", "tab"),
                Map.of("session_form", "Chat"),
                Map.of("session_form", " chat"),
                Map.of("session_form", 1),
                none,
                Map.of(),
                extra)
            .stream()
            .map(
                body ->
                    assertThrows(
                            IllegalArgumentException.class,
                            () -> as("maya", Role.MEMBER, () -> preferences.keep(body)))
                        .getMessage())
            .toList();

    var value = "session_form is chat, terminal or both.";
    assertEquals(
        List.of(value, value, value, value, value, value, "A preference names only session_form."),
        refusals);
    assertEquals(StartsIn.CHAT, as("maya", Role.MEMBER, () -> preferences.read()).sessionForm());
  }

  /** I5: no agent and no credential in a container keeps one, in the access table's words. */
  @Test
  void noAgentOrContainerCredentialReachesAPreference() {
    for (var lane : List.of(Actor.Lane.AGENT, Actor.Lane.ROOM, Actor.Lane.CONTAINER)) {
      for (Supplier<Object> door :
          List.<Supplier<Object>>of(
              () -> preferences.read(),
              () -> preferences.keep(Map.of("session_form", "terminal")))) {
        var refused =
            assertThrows(
                ApiException.class,
                () -> Actor.call(new Actor("maya", Role.MEMBER, lane), door::get));
        assertEquals(
            lane == Actor.Lane.CONTAINER
                ? List.of(
                    "agent_lane_forbidden",
                    "The credential in a project container cannot keep preferences.")
                : List.of("agent_lane_forbidden", "Agent principals cannot keep preferences."),
            List.of(refused.code(), refused.reason()),
            lane.toString());
      }
    }
    assertEquals(StartsIn.CHAT, as("maya", Role.MEMBER, () -> preferences.read()).sessionForm());
  }

  /** I9: a credential that acts for no person holds no preference to read or set. */
  @Test
  void aCredentialOfNoPersonHoldsNone() {
    for (Supplier<Object> door :
        List.<Supplier<Object>>of(
            () -> preferences.read(), () -> preferences.keep(Map.of("session_form", "chat")))) {
      var refused = assertThrows(ApiException.class, () -> as("ci", Role.MEMBER, door));
      assertEquals(
          List.of(
              "forbidden",
              "This credential acts for no person, so it holds no preferences.",
              "Use a credential of your own."),
          List.of(refused.code(), refused.reason(), refused.remedy().plain()));
    }
  }

  /** A person who set none commits with their roster email, said as not an override. */
  @Test
  void aPersonWhoSetNoCommitEmailForAProjectCommitsWithTheirRosterEmail() {
    assertEquals(
        List.of(
            Map.of("project", "acme", "email", "maya@example.com", "override", false),
            Map.of("project", "acme", "override", false)),
        List.of(
            as("maya", Role.MEMBER, () -> preferences.commitEmail("acme")).toMap(),
            withoutNulls(as("vik", Role.VIEWER, () -> preferences.commitEmail("acme")).toMap())));
  }

  /**
   * A person sets the email they commit with in one project, reads it back as an override there and
   * their roster email everywhere else, and clears it; the roster's email is never changed.
   */
  @Test
  void aPersonSetsReadsAndClearsTheirOwnCommitEmailForOneProject() {
    var set =
        as(
            "maya",
            Role.MEMBER,
            () -> preferences.keepCommitEmail("acme", Map.of("email", "maya@client.example")));

    assertEquals(
        Map.of("project", "acme", "email", "maya@client.example", "override", true), set.toMap());
    assertEquals(
        List.of(
            new PreferenceOperations.CommitEmail("acme", "maya@client.example", true),
            new PreferenceOperations.CommitEmail("beta", "maya@example.com", false)),
        List.of(
            as("maya", Role.MEMBER, () -> preferences.commitEmail("acme")),
            as("maya", Role.MEMBER, () -> preferences.commitEmail("beta"))));

    var cleared = as("maya", Role.MEMBER, () -> preferences.forgetCommitEmail("acme"));
    var again = as("maya", Role.MEMBER, () -> preferences.forgetCommitEmail("acme"));

    assertEquals(new PreferenceOperations.CommitEmail("acme", "maya@example.com", false), cleared);
    assertEquals(cleared, again);
    assertEquals(cleared, as("maya", Role.MEMBER, () -> preferences.commitEmail("acme")));
    assertEquals("maya@example.com", new FdeStore(db).byHandle("maya").orElseThrow().email());
  }

  /**
   * No door names a person: each sets, reads and clears the caller's own, an admin's too, so nobody
   * changes the email another person commits with.
   */
  @Test
  void nobodyReadsSetsOrClearsAnotherPersonsCommitEmailAnAdminNeither() {
    as(
        "maya",
        Role.MEMBER,
        () -> preferences.keepCommitEmail("acme", Map.of("email", "maya@client.example")));

    var admins = as("ana", Role.ADMIN, () -> preferences.commitEmail("acme"));
    as(
        "ana",
        Role.ADMIN,
        () -> preferences.keepCommitEmail("acme", Map.of("email", "ana@client.example")));
    as("ana", Role.ADMIN, () -> preferences.forgetCommitEmail("acme"));

    assertEquals(new PreferenceOperations.CommitEmail("acme", "ana@example.com", false), admins);
    assertEquals(
        new PreferenceOperations.CommitEmail("acme", "maya@client.example", true),
        as("maya", Role.MEMBER, () -> preferences.commitEmail("acme")));
  }

  /** Anything but one plain address under {@code email} alone is refused, and nothing is kept. */
  @Test
  void aCommitEmailThatIsNotOnePlainAddressOrAnyOtherFieldIsRefusedAndNothingKept() {
    var extra = new HashMap<String, Object>(Map.of("email", "maya@client.example", "name", "M"));
    var refusals =
        List.<Map<String, Object>>of(
                Map.of("email", "maya"),
                Map.of("email", "-c core.sshCommand=x@client.example"),
                Map.of("email", "maya@client.example; rm -rf /"),
                Map.of("email", "maya@client.example\n[alias]"),
                Map.of("email", "'); DROP TABLE commit_emails; --@client.example"),
                Map.of("email", 7),
                Map.of(),
                extra)
            .stream()
            .map(
                body ->
                    assertThrows(
                            IllegalArgumentException.class,
                            () ->
                                as(
                                    "maya",
                                    Role.MEMBER,
                                    () -> preferences.keepCommitEmail("acme", body)))
                        .getMessage())
            .toList();

    var value = "Invalid commit email. Must be one plain address, like ada@example.com.";
    assertEquals(
        List.of(
            value, value, value, value, value, value, value, "A commit email names only email."),
        refusals);
    assertEquals(
        new PreferenceOperations.CommitEmail("acme", "maya@example.com", false),
        as("maya", Role.MEMBER, () -> preferences.commitEmail("acme")));
  }

  /**
   * A project this box does not hold, one the caller was not granted and a name that is no
   * project's are each refused, the first two in the same words, and nothing is kept for them.
   */
  @Test
  void aCommitEmailIsOnlyForAProjectThisBoxHoldsAndTheCallerReads() {
    var scoped =
        new Actor("maya", Role.MEMBER, Actor.Lane.API).withScope(ProjectScope.of(List.of("acme")));
    for (var project : List.of("beta", "ghost")) {
      for (Supplier<Object> door :
          List.<Supplier<Object>>of(
              () -> preferences.commitEmail(project),
              () -> preferences.keepCommitEmail(project, Map.of("email", "m@client.example")),
              () -> preferences.forgetCommitEmail(project))) {
        var refused = assertThrows(ApiException.class, () -> Actor.call(scoped, door::get));
        assertEquals(
            List.of("project_not_in_catalog", "Project '" + project + "' is not in the catalog."),
            List.of(refused.code(), refused.reason()),
            project);
      }
    }
    assertThrows(
        IllegalArgumentException.class,
        () -> as("maya", Role.MEMBER, () -> preferences.commitEmail("../etc")));
    var outside =
        assertThrows(
            ApiException.class,
            () ->
                Actor.call(
                    scoped, () -> preferences.keepCommitEmail("beta", Map.of("email", "x"))));
    assertEquals(
        "project_not_in_catalog",
        outside.code(),
        "a project not read is absent before its email is read");
    assertEquals(
        0L, db.queryOne("SELECT COUNT(*) FROM commit_emails", row -> row.integer(0)).orElseThrow());
  }

  /** No agent, no credential in a container and no credential of no person reaches one. */
  @Test
  void noAgentContainerCredentialOrCredentialOfNoPersonReachesACommitEmail() {
    var doors =
        List.<Supplier<Object>>of(
            () -> preferences.commitEmail("acme"),
            () -> preferences.keepCommitEmail("acme", Map.of("email", "m@client.example")),
            () -> preferences.forgetCommitEmail("acme"));
    for (var door : doors) {
      for (var lane : List.of(Actor.Lane.AGENT, Actor.Lane.ROOM, Actor.Lane.CONTAINER)) {
        var refused =
            assertThrows(
                ApiException.class,
                () -> Actor.call(new Actor("maya", Role.MEMBER, lane), door::get));
        assertEquals("agent_lane_forbidden", refused.code(), lane.toString());
      }
      var nobodys = assertThrows(ApiException.class, () -> as("ci", Role.MEMBER, door));
      assertEquals(
          "This credential acts for no person, so it holds no preferences.", nobodys.reason());
    }
    assertEquals(
        0L, db.queryOne("SELECT COUNT(*) FROM commit_emails", row -> row.integer(0)).orElseThrow());
  }

  private static Map<String, Object> withoutNulls(Map<String, Object> map) {
    var kept = new HashMap<>(map);
    kept.values().removeIf(Objects::isNull);
    return kept;
  }

  private static <T> T as(String handle, Role role, Supplier<T> work) {
    return Actor.call(new Actor(handle, role, Actor.Lane.API), work::get);
  }
}
