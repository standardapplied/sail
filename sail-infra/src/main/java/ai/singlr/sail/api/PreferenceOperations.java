/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.engine.NameValidator;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.PreferenceStore;
import ai.singlr.sail.store.PreferenceStore.StartsIn;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.Sqlite;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;

/**
 * The doors to a person's own preferences on this box (Keep preferences): the form they start a
 * session in, {@code chat} until they set another, and the email they commit with in one project,
 * their roster email until they set another for it. Each reads and writes its caller's own alone, a
 * viewer's too; a credential that acts for no person holds none, and no agent or container
 * credential reaches them.
 */
public final class PreferenceOperations {

  static final String SESSION_FORM = "session_form";

  /** What a person starts a session in until they say otherwise: new people start in a chat. */
  static final StartsIn STARTS_IN = StartsIn.CHAT;

  /** A person's preferences, as the API says them. */
  record Preferences(StartsIn sessionForm) implements Mappable {
    @Override
    public Map<String, Object> toMap() {
      return Map.of(SESSION_FORM, sessionForm.wire());
    }
  }

  static final String EMAIL = "email";

  /**
   * The email the caller's workspaces of {@code project} commit with, absent when the roster holds
   * none for them, and whether it is one they set for the project rather than the roster's.
   */
  record CommitEmail(String project, String email, boolean override) implements Mappable {
    @Override
    public Map<String, Object> toMap() {
      var map = new LinkedHashMap<String, Object>();
      map.put("project", project);
      map.put(EMAIL, email);
      map.put("override", override);
      return map;
    }
  }

  private final FdeStore fdes;
  private final PreferenceStore preferences;
  private final ProjectStore projects;

  PreferenceOperations(Sqlite db) {
    Objects.requireNonNull(db, "db");
    this.fdes = new FdeStore(db);
    this.preferences = new PreferenceStore(db);
    this.projects = new ProjectStore(db);
  }

  /** The caller's preferences. */
  Preferences read() {
    return new Preferences(preferences.sessionForm(person().id()).orElse(STARTS_IN));
  }

  /** The email the caller commits with in {@code project}, a project they read. */
  CommitEmail commitEmail(String project) {
    var person = person();
    var held = in(project);
    var set = preferences.commitEmails(person.id()).get(held);
    return new CommitEmail(held, set == null ? person.email() : set, set != null);
  }

  /**
   * Sets the email the caller commits with in {@code project} to {@code body}'s {@code email}, its
   * one field; answers it. A workspace takes it when it is given its owner's credentials: at its
   * making and at each start.
   *
   * @throws IllegalArgumentException for any other field, or an email that is not one plain address
   */
  CommitEmail keepCommitEmail(String project, Map<String, Object> body) {
    var person = person();
    var held = in(project);
    if (!body.keySet().stream().allMatch(EMAIL::equals)) {
      throw new IllegalArgumentException("A commit email names only email.");
    }
    var email = body.get(EMAIL) instanceof String said ? said : null;
    NameValidator.requireValidCommitEmail(email);
    preferences.commitEmail(person.id(), held, email);
    return new CommitEmail(held, email, true);
  }

  /** The caller commits with their roster email in {@code project} again; answers it. */
  CommitEmail forgetCommitEmail(String project) {
    var person = person();
    var held = in(project);
    preferences.forgetCommitEmail(person.id(), held);
    return new CommitEmail(held, person.email(), false);
  }

  /**
   * {@code project} once this box holds it and the caller reads it; answered as absent otherwise.
   */
  private String in(String project) {
    NameValidator.requireValidProjectName(project);
    return ProjectGate.readable(projects, project).name();
  }

  /**
   * Sets the caller's preferences to {@code body}, which names {@code session_form} alone, as
   * {@code chat}, {@code terminal} or {@code both}; answers them.
   *
   * @throws IllegalArgumentException for any other field or value
   */
  Preferences keep(Map<String, Object> body) {
    var person = person();
    if (!body.keySet().stream().allMatch(SESSION_FORM::equals)) {
      throw new IllegalArgumentException("A preference names only session_form.");
    }
    var said =
        body.get(SESSION_FORM) instanceof String word
            ? StartsIn.of(word)
            : Optional.<StartsIn>empty();
    var form =
        said.orElseThrow(
            () -> new IllegalArgumentException("session_form is chat, terminal or both."));
    preferences.sessionForm(person.id(), form);
    return new Preferences(form);
  }

  /** The person the bound caller is, once they may keep preferences at all. */
  private FdeStore.Fde person() {
    var actor = Actor.current();
    if (Access.decide(actor, Action.KEEP_PREFERENCES, Resources.people())
        instanceof Decision.Refused(var refusal)) {
      throw Refusals.exception(refusal);
    }
    return Access.attendee(actor)
        .flatMap(fdes::byHandle)
        .orElseThrow(
            () ->
                new ApiException(
                    ErrorCode.FORBIDDEN,
                    "This credential acts for no person, so it holds no preferences.",
                    "Use a credential of your own."));
  }
}
