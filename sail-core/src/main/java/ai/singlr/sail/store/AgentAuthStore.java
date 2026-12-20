/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.engine.PersonAuthStore;
import ai.singlr.sail.harness.Harness;
import ai.singlr.sail.harness.Harnesses;
import java.io.IOException;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Collection;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.TreeSet;

/**
 * Resolves and records per-person agent sign-in state ({@code signed_in} and {@code auth_source})
 * across {@link LoginStore} default API keys, host-side {@link PersonAuthStore} subscription files,
 * and durable {@code person_agent_auth.signed_out_at} markers written when a turn observes {@code
 * ChatItem.SignedOut}. Emits personal {@code agent_auth.changed} events strictly to {@link
 * StreamLog.Audience#personOnly(String)}.
 */
public final class AgentAuthStore {

  /** How a signed-in agent authenticates for a person. */
  public enum AuthSource {
    SUBSCRIPTION("subscription"),
    API_KEY("api_key");

    private final String wire;

    AuthSource(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }
  }

  /**
   * Effective sign-in status for one person and one harness: {@code signedIn == null} means unknown
   * (for example, an unprobed remote-only environment or unreadable auth store); {@code authSource}
   * is present only when {@code Boolean.TRUE.equals(signedIn)}.
   */
  public record Status(Boolean signedIn, AuthSource authSource) {

    public static Status signedIn(AuthSource source) {
      return new Status(Boolean.TRUE, Objects.requireNonNull(source, "source"));
    }

    public static Status signedOut() {
      return new Status(Boolean.FALSE, null);
    }

    public static Status unknown() {
      return new Status(null, null);
    }
  }

  private static final String SIGNED_OUT_FOR_PERSON_SQL =
      "SELECT harness, signed_out_at FROM person_agent_auth"
          + " WHERE person_id = ?1 AND signed_out_at IS NOT NULL";

  private static final String MARK_SIGNED_OUT_SQL =
      """
      INSERT INTO person_agent_auth (person_id, harness, signed_out_at)
      VALUES (?1, ?2, ?3)
      ON CONFLICT(person_id, harness) DO UPDATE SET signed_out_at = excluded.signed_out_at""";

  private static final String CLEAR_SIGNED_OUT_SQL =
      "DELETE FROM person_agent_auth WHERE person_id = ?1 AND harness = ?2";

  private AgentAuthStore() {}

  /**
   * Resolves effective sign-in status for {@code personId} across {@code harnesses} inside a single
   * SQLite read snapshot plus host-side filesystem checks (zero container startup).
   */
  public static Map<String, Status> resolveAll(
      Sqlite db,
      String personId,
      Collection<String> harnesses,
      LoginStore logins,
      PersonAuthStore personAuth) {
    Objects.requireNonNull(db, "db");
    MessagingLimits.requirePersonId(personId, "Person id");
    Objects.requireNonNull(harnesses, "harnesses");
    if (harnesses.isEmpty()) {
      return Map.of();
    }
    var signedOutAt =
        db.read(
            () -> {
              var map = new LinkedHashMap<String, Instant>();
              db.query(
                  SIGNED_OUT_FOR_PERSON_SQL,
                  row -> {
                    map.put(row.text(0), row.instant(1));
                    return Boolean.TRUE;
                  },
                  personId);
              return map;
            });
    var result = new LinkedHashMap<String, Status>(harnesses.size());
    for (var name : harnesses) {
      result.put(name, evaluate(personId, name, signedOutAt.get(name), logins, personAuth));
    }
    return result;
  }

  /** Resolves effective sign-in status for one person and one harness. */
  public static Status resolve(
      Sqlite db, String personId, String harness, LoginStore logins, PersonAuthStore personAuth) {
    return resolveAll(db, personId, java.util.List.of(harness), logins, personAuth)
        .getOrDefault(harness, Status.unknown());
  }

  /**
   * Records a turn-detected {@code SignedOut} for {@code (personId, harness)} and appends a
   * personal {@code agent_auth.changed} event inside the caller's active write transaction.
   */
  public static void recordSignedOutInTx(
      Sqlite db, StreamLog streamLog, String personId, String harness, Instant at) {
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(streamLog, "streamLog");
    MessagingLimits.requirePersonId(personId, "Person id");
    Objects.requireNonNull(harness, "harness");
    Objects.requireNonNull(at, "at");
    db.execute(MARK_SIGNED_OUT_SQL, personId, harness, at);
    streamLog.append(
        StreamLog.Audience.personOnly(personId),
        StreamLog.EventType.AGENT_AUTH_CHANGED,
        eventPayload(harness, Status.signedOut()),
        at);
  }

  private static final String SIGNED_OUT_FOR_HARNESS_SQL =
      "SELECT signed_out_at FROM person_agent_auth"
          + " WHERE person_id = ?1 AND harness = ?2 AND signed_out_at IS NOT NULL";

  /**
   * Called strictly after a zero-exit sign-in session's host-side {@code
   * PersonAuthMount.captureFromContainer} completes durably: when {@code personAuth} holds fresh
   * credentials for {@code (personId, harness)} (newer than any recorded {@code signed_out_at}),
   * clears any prior {@code signed_out_at} marker and emits personal {@code agent_auth.changed} in
   * one transaction. Returns the resulting status when credentials were confirmed and announced,
   * else empty (never clearing {@code signed_out_at} on stale files).
   */
  public static Optional<Status> recordCaptured(
      Sqlite db,
      StreamLog streamLog,
      String personId,
      String harness,
      LoginStore logins,
      PersonAuthStore personAuth,
      Instant at) {
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(streamLog, "streamLog");
    MessagingLimits.requirePersonId(personId, "Person id");
    Objects.requireNonNull(harness, "harness");
    Objects.requireNonNull(at, "at");
    var known = findHarness(harness);
    if (known.isEmpty() || personAuth == null) {
      return Optional.empty();
    }
    Optional<Instant> modifiedAt;
    try {
      modifiedAt = personAuth.credentialsModifiedAt(personId, known.get());
    } catch (IOException | IllegalArgumentException unreadable) {
      return Optional.empty();
    }
    if (modifiedAt.isEmpty()) {
      return Optional.empty();
    }
    var capturedAt = modifiedAt.get();
    return db.transaction(
        () -> {
          var signedOutAt =
              db.queryOne(SIGNED_OUT_FOR_HARNESS_SQL, row -> row.instant(0), personId, harness)
                  .orElse(null);
          if (signedOutAt != null && !capturedAt.isAfter(signedOutAt)) {
            return Optional.empty();
          }
          var status =
              hasDefaultApiKey(logins, personId, known.get())
                  ? Status.signedIn(AuthSource.API_KEY)
                  : Status.signedIn(AuthSource.SUBSCRIPTION);
          db.execute(CLEAR_SIGNED_OUT_SQL, personId, harness);
          streamLog.append(
              StreamLog.Audience.personOnly(personId),
              StreamLog.EventType.AGENT_AUTH_CHANGED,
              eventPayload(harness, status),
              at);
          return Optional.of(status);
        });
  }

  /**
   * Overload of {@link #recordCaptured(Sqlite, StreamLog, String, String, LoginStore,
   * PersonAuthStore, Instant)} using {@code db}'s registered stream listener.
   */
  public static Optional<Status> recordCaptured(
      Sqlite db,
      String personId,
      String harness,
      LoginStore logins,
      PersonAuthStore personAuth,
      Instant at) {
    return recordCaptured(
        db, new StreamLog(db, db.streamListener()), personId, harness, logins, personAuth, at);
  }

  /**
   * Recomputes effective auth status for {@code (personId, harness)} (for example after storing,
   * selecting, or removing a default API key in {@link LoginStore}) and emits personal {@code
   * agent_auth.changed} when the resolved state is known ({@code signedIn != null}).
   */
  public static Optional<Status> notifyChanged(
      Sqlite db,
      String personId,
      String harness,
      LoginStore logins,
      PersonAuthStore personAuth,
      Instant at) {
    return notifyChanged(
        db, new StreamLog(db, db.streamListener()), personId, harness, logins, personAuth, at);
  }

  /**
   * Recomputes effective auth status for {@code (personId, harness)} (for example after storing,
   * selecting, or removing a default API key in {@link LoginStore}) atomically in the write
   * transaction that appends personal {@code agent_auth.changed} when the resolved state is known
   * ({@code signedIn != null}).
   */
  public static Optional<Status> notifyChanged(
      Sqlite db,
      StreamLog streamLog,
      String personId,
      String harness,
      LoginStore logins,
      PersonAuthStore personAuth,
      Instant at) {
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(streamLog, "streamLog");
    MessagingLimits.requirePersonId(personId, "Person id");
    Objects.requireNonNull(harness, "harness");
    Objects.requireNonNull(at, "at");
    var known = findHarness(harness);
    if (known.isEmpty()) {
      return Optional.empty();
    }
    var probe = probeSubscription(personId, known.get(), personAuth);
    return db.transaction(
        () -> {
          var signedOutAt =
              db.queryOne(SIGNED_OUT_FOR_HARNESS_SQL, row -> row.instant(0), personId, harness)
                  .orElse(null);
          var status = decideStatus(personId, known.get(), signedOutAt, logins, probe);
          if (status.signedIn() == null) {
            return Optional.empty();
          }
          streamLog.append(
              StreamLog.Audience.personOnly(personId),
              StreamLog.EventType.AGENT_AUTH_CHANGED,
              eventPayload(harness, status),
              at);
          return Optional.of(status);
        });
  }

  private record SubProbe(boolean readable, Instant modifiedAt) {}

  private static SubProbe probeSubscription(
      String personId, Harness harness, PersonAuthStore personAuth) {
    if (personAuth == null) {
      return new SubProbe(false, null);
    }
    try {
      return new SubProbe(true, personAuth.credentialsModifiedAt(personId, harness).orElse(null));
    } catch (IOException | IllegalArgumentException unreadable) {
      return new SubProbe(false, null);
    }
  }

  private static Status decideStatus(
      String personId, Harness harness, Instant signedOutAt, LoginStore logins, SubProbe probe) {
    if (hasDefaultApiKey(logins, personId, harness)) {
      return Status.signedIn(AuthSource.API_KEY);
    }
    if (!probe.readable()) {
      return Status.unknown();
    }
    if (probe.modifiedAt() == null) {
      return Status.signedOut();
    }
    if (signedOutAt != null && !probe.modifiedAt().isAfter(signedOutAt)) {
      return Status.signedOut();
    }
    return Status.signedIn(AuthSource.SUBSCRIPTION);
  }

  /** A running local ({@code runner_id IS NULL}) thread computer owned by a person. */
  public record LocalComputer(String threadId, String project, String workspace, boolean shared) {}

  /**
   * Lists visible projects offering {@code harness} for {@code personId}, preferring {@link
   * DefaultCompanyTemplate#PROJECT} first, then deterministic project name order.
   */
  public static List<String> projectsOffering(Sqlite db, String personId, String harness) {
    Objects.requireNonNull(db, "db");
    MessagingLimits.requirePersonId(personId, "Person id");
    Objects.requireNonNull(harness, "harness");
    return db.read(
        () -> {
          var parsedByProject = new HashMap<String, List<String>>();
          var offering = new TreeSet<String>();
          db.query(
              ChannelAgents.VISIBLE_CHANNEL_PROJECTS_SQL,
              row -> {
                var project = row.text(1);
                var def = row.text(2);
                var harnesses =
                    parsedByProject.computeIfAbsent(
                        project, ignored -> ChannelAgents.safeOffered(def));
                if (harnesses.contains(harness)) {
                  offering.add(project);
                }
                return Boolean.TRUE;
              },
              personId);
          if (offering.isEmpty()) {
            return List.of();
          }
          var ordered = new ArrayList<String>(offering.size());
          if (offering.remove(DefaultCompanyTemplate.PROJECT)) {
            ordered.add(DefaultCompanyTemplate.PROJECT);
          }
          ordered.addAll(offering);
          return List.copyOf(ordered);
        });
  }

  /**
   * Lists {@code ownerId}'s currently running local ({@code runner_id IS NULL}) thread computers,
   * newest first, so sign-in can reuse an already-warm container instead of cold-booting one.
   */
  public static List<LocalComputer> runningLocalComputers(Sqlite db, String ownerId) {
    Objects.requireNonNull(db, "db");
    MessagingLimits.requirePersonId(ownerId, "Owner id");
    return db.read(
        () ->
            db.query(
                """
                SELECT h.thread_id, h.project, h.workspace, h.shared
                FROM thread_computers h
                JOIN threads t ON t.id = h.thread_id
                WHERE t.owner_id = ?1
                  AND h.state = 'running'
                  AND h.runner_id IS NULL
                ORDER BY h.since DESC, h.thread_id DESC""",
                row ->
                    new LocalComputer(row.text(0), row.text(1), row.text(2), row.integer(3) != 0),
                ownerId));
  }

  /** Wire payload for {@code agent_auth.changed} {@code data.object}. */
  public static Map<String, Object> eventPayload(String harness, Status status) {
    var payload = new LinkedHashMap<String, Object>();
    payload.put("harness", harness);
    payload.put("signed_in", status.signedIn());
    if (Boolean.TRUE.equals(status.signedIn()) && status.authSource() != null) {
      payload.put("auth_source", status.authSource().wire());
    }
    return payload;
  }

  private static Status evaluate(
      String personId,
      String harnessName,
      Instant signedOutAt,
      LoginStore logins,
      PersonAuthStore personAuth) {
    var known = findHarness(harnessName);
    if (known.isEmpty()) {
      return Status.unknown();
    }
    return decideStatus(
        personId,
        known.get(),
        signedOutAt,
        logins,
        probeSubscription(personId, known.get(), personAuth));
  }

  private static boolean hasDefaultApiKey(LoginStore logins, String personId, Harness harness) {
    if (logins == null) {
      return false;
    }
    try {
      return logins.defaultFor(personId, harness).isPresent();
    } catch (IllegalStateException | IllegalArgumentException unavailable) {
      return false;
    }
  }

  private static Optional<Harness> findHarness(String name) {
    try {
      return Optional.of(Harnesses.of(name));
    } catch (IllegalArgumentException unknown) {
      return Optional.empty();
    }
  }
}
