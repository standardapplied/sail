/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import java.util.Arrays;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.stream.Collectors;

/**
 * Each person's preferences on this box, keyed by their FDE id: box-local, never synced, and erased
 * with the person (the roster's cascade). A person using two boxes sets each. A commit email is one
 * project's, and leaves with the project too ({@link Erasure}).
 */
public final class PreferenceStore {

  /** What a person starts a session in: a chat, a terminal, or {@code both}, chosen each time. */
  public enum StartsIn {
    CHAT,
    TERMINAL,
    BOTH;

    /** The choice as the API says it. */
    public String wire() {
      return name().toLowerCase(Locale.ROOT);
    }

    /**
     * The choice {@code wire} says, exactly as {@link #wire} writes it; empty for any other word.
     */
    public static Optional<StartsIn> of(String wire) {
      return Arrays.stream(values()).filter(choice -> choice.wire().equals(wire)).findFirst();
    }
  }

  private final Sqlite db;

  public PreferenceStore(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
  }

  /** What {@code person} starts a session in, or empty when they never set it here. */
  public Optional<StartsIn> sessionForm(String person) {
    return db.queryOne(
        "SELECT session_form FROM preferences WHERE person = ?",
        row -> StartsIn.of(row.text(0)).orElseThrow(),
        person);
  }

  /** {@code person} starts a session in {@code form} from now on. */
  public void sessionForm(String person, StartsIn form) {
    db.execute(
        "INSERT INTO preferences (person, session_form) VALUES (?, ?)"
            + " ON CONFLICT (person) DO UPDATE SET session_form = excluded.session_form",
        person,
        form.wire());
  }

  /** The email {@code person} commits with in each project they set one for, by project. */
  public Map<String, String> commitEmails(String person) {
    return db
        .query(
            "SELECT project, email FROM commit_emails WHERE person = ?",
            row -> Map.entry(row.text(0), row.text(1)),
            person)
        .stream()
        .collect(Collectors.toUnmodifiableMap(Map.Entry::getKey, Map.Entry::getValue));
  }

  /** {@code person} commits with {@code email} in {@code project} from now on. */
  public void commitEmail(String person, String project, String email) {
    db.execute(
        "INSERT INTO commit_emails (person, project, email) VALUES (?, ?, ?)"
            + " ON CONFLICT (person, project) DO UPDATE SET email = excluded.email",
        person,
        project,
        email);
  }

  /** {@code person} commits with their roster email in {@code project} again. */
  public void forgetCommitEmail(String person, String project) {
    db.execute("DELETE FROM commit_emails WHERE person = ? AND project = ?", person, project);
  }

  /** Nobody keeps a commit email for {@code project}: it is erased, or left this box. */
  public void forgetProject(String project) {
    db.execute("DELETE FROM commit_emails WHERE project = ?", project);
  }
}
