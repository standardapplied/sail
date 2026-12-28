/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Strings;
import java.time.Instant;
import java.util.Objects;

/**
 * Idempotent adoption of an existing local Incus workspace container into a private {@code
 * keep_alive = 1} thread sandbox (Slice A).
 */
public final class SandboxAdoption {

  public record Adopted(
      String threadId,
      String channelId,
      String channelName,
      String ownerId,
      String ownerHandle,
      String project,
      String workspace,
      String title,
      ComputerStore.State state,
      boolean alreadyAdopted) {}

  private static final String FIND_CHANNEL_SQL =
      "SELECT id, name FROM channels WHERE (id = ?1 OR name = ?1) AND archived_at IS NULL LIMIT 1";

  private static final String FIND_OWNER_SQL =
      "SELECT id, handle FROM fdes WHERE (id = ?1 OR handle = ?1) AND status = 'active' LIMIT 1";

  private static final String IS_MEMBER_SQL =
      "SELECT 1 FROM channel_members"
          + " WHERE channel_id = ?1 AND member_id = ?2 AND left_at IS NULL";

  private static final String FIND_EXISTING_SQL =
      """
      SELECT h.thread_id, t.channel_id, c.name, t.owner_id, COALESCE(f.handle, t.owner_id),
             t.title, h.state, h.template_version, h.since, h.keep_alive, t.visibility, %s
      FROM thread_computers h
      JOIN threads t ON t.id = h.thread_id
      JOIN channels c ON c.id = t.channel_id
      LEFT JOIN fdes f ON f.id = t.owner_id
      WHERE h.project = ?1 AND h.workspace = ?2 AND h.shared = 0 AND h.runner_id IS NULL AND h.state <> 'gone'
      ORDER BY h.since DESC, h.thread_id ASC
      LIMIT 1"""
          .formatted(MessagingAccess.RESTRICTED_PARTICIPANTS_SQL);

  private static final String INSERT_ADOPTED_COMPUTER_SQL =
      """
      INSERT INTO thread_computers
          (thread_id, project, workspace, state, template_version, reason, shared, keep_alive,
           pin_local, since, attempt, runner_id)
      VALUES (?1, ?2, ?3, ?4, ?5, NULL, 0, 1, 1, ?6, 1, NULL)""";

  private SandboxAdoption() {}

  /**
   * Ensures container {@code (project, workspace)} is bound to a {@code keep_alive = 1} private
   * thread in {@code channelRef} owned by {@code ownerRef}. Re-running for an already-adopted
   * container verifies channel/owner match, promotes {@code keep_alive = 1} (with a {@code
   * computer.changed} stream event) if needed, and returns {@code alreadyAdopted = true} without
   * creating duplicate threads.
   */
  public static Adopted adopt(
      Sqlite db,
      StreamLog streamLog,
      String channelRef,
      String ownerRef,
      String project,
      String workspace,
      String title,
      String templateVersion,
      ComputerStore.State state) {
    Objects.requireNonNull(db, "db");
    Objects.requireNonNull(streamLog, "streamLog");
    Strings.requireNonBlank(channelRef, "Channel");
    Strings.requireNonBlank(ownerRef, "Owner");
    Strings.requireNonBlank(project, "Project");
    Strings.requireNonBlank(workspace, "Workspace");
    Objects.requireNonNull(state, "state");
    if (state != ComputerStore.State.RUNNING && state != ComputerStore.State.STOPPED) {
      throw new IllegalArgumentException("Adopted sandbox state must be running or stopped.");
    }
    var cleanTitle = MessagingLimits.requireTitle(title);
    if (cleanTitle.isBlank()) {
      cleanTitle = MessagingLimits.requireTitle(project + "-" + workspace);
    }
    var resolvedTitle = cleanTitle;
    return db.transaction(
        () -> {
          record ChannelRow(String id, String name) {}
          var channel =
              db.queryOne(
                      FIND_CHANNEL_SQL,
                      row -> new ChannelRow(row.text(0), row.text(1)),
                      channelRef.trim())
                  .orElseThrow(
                      () ->
                          new IllegalArgumentException(
                              "Channel '" + channelRef + "' was not found or is archived."));
          record OwnerRow(String id, String handle) {}
          var owner =
              db.queryOne(
                      FIND_OWNER_SQL,
                      row -> new OwnerRow(row.text(0), row.text(1)),
                      ownerRef.trim())
                  .orElseThrow(
                      () ->
                          new IllegalArgumentException(
                              "Active user '" + ownerRef + "' was not found."));
          if (db.queryOne(IS_MEMBER_SQL, row -> 1, channel.id(), owner.id()).isEmpty()) {
            throw new IllegalArgumentException(
                "User '"
                    + owner.handle()
                    + "' is not an active member of #"
                    + channel.name()
                    + ".");
          }
          record ExistingRow(
              Adopted adopted,
              String templateVersion,
              Instant since,
              boolean keepAlive,
              String visibility,
              String participants) {}
          var existing =
              db.queryOne(
                  FIND_EXISTING_SQL,
                  row ->
                      new ExistingRow(
                          new Adopted(
                              row.text(0),
                              row.text(1),
                              row.text(2),
                              row.text(3),
                              row.text(4),
                              project,
                              workspace,
                              row.text(5),
                              ComputerStore.State.of(row.text(6)).orElseThrow(),
                              true),
                          row.text(7),
                          row.instant(8),
                          row.integer(9) != 0,
                          row.text(10),
                          row.text(11)),
                  project,
                  workspace);
          if (existing.isPresent()) {
            var found = existing.get();
            var adopted = found.adopted();
            if (!adopted.channelId().equals(channel.id())) {
              throw new IllegalArgumentException(
                  "Container "
                      + project
                      + "-"
                      + workspace
                      + " is already adopted in channel #"
                      + adopted.channelName()
                      + " (requested #"
                      + channel.name()
                      + ").");
            }
            if (!adopted.ownerId().equals(owner.id())) {
              throw new IllegalArgumentException(
                  "Container "
                      + project
                      + "-"
                      + workspace
                      + " is already owned by @"
                      + adopted.ownerHandle()
                      + " (requested @"
                      + owner.handle()
                      + ").");
            }
            if (!found.keepAlive()) {
              db.execute(
                  "UPDATE thread_computers SET keep_alive = 1, pin_local = 1"
                      + " WHERE thread_id = ?1 AND state <> 'gone'",
                  adopted.threadId());
              var promoted =
                  new ThreadStore.Computer(
                      project,
                      workspace,
                      adopted.state(),
                      found.templateVersion(),
                      found.since(),
                      false,
                      null,
                      null,
                      null,
                      null,
                      0,
                      true);
              var audience =
                  StreamLog.Audience.thread(
                      adopted.channelId(),
                      adopted.threadId(),
                      ThreadStore.Visibility.RESTRICTED.wire().equals(found.visibility())
                          ? MessagingAccess.parseParticipants(found.participants())
                          : null);
              streamLog.append(
                  audience,
                  StreamLog.EventType.COMPUTER_CHANGED,
                  MessagingObjects.computerObject(promoted),
                  DateTimeUtils.now());
            }
            return adopted;
          }
          Instant now = DateTimeUtils.now();
          var computer =
              new ThreadStore.Computer(
                  project,
                  workspace,
                  state,
                  templateVersion,
                  now,
                  false,
                  null,
                  null,
                  null,
                  null,
                  0,
                  true);
          var note = "Adopted workspace " + project + "-" + workspace + " as a keep-alive sandbox.";
          var thread =
              ThreadCreation.openPrivate(
                  db, streamLog, owner.id(), channel.id(), resolvedTitle, note, computer, now);
          db.execute(
              INSERT_ADOPTED_COMPUTER_SQL,
              thread.id(),
              project,
              workspace,
              state.wire(),
              templateVersion,
              now);
          return new Adopted(
              thread.id(),
              channel.id(),
              channel.name(),
              owner.id(),
              owner.handle(),
              project,
              workspace,
              resolvedTitle,
              state,
              false);
        });
  }
}
