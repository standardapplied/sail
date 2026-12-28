/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

import ai.singlr.sail.capability.CapabilityTypes.AttachedChannel;
import ai.singlr.sail.capability.CapabilityTypes.AttachedChannelRef;
import ai.singlr.sail.capability.CapabilityTypes.SkillScope;
import ai.singlr.sail.capability.CapabilityTypes.SkillWithChannels;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Optional;

/**
 * Visibility-scoped reverse queries of {@code channel_skills}: lists which active channels visible
 * to a caller have a company skill attached, under atomic read snapshots.
 */
public final class SkillAttachments {

  /** Skill id paired with its visible attached channels. */
  public record SkillChannels(String skillId, List<AttachedChannel> channels) {}

  private record SkillChannelRow(String skillId, AttachedChannelRef channel) {}

  private SkillAttachments() {}

  /**
   * Lists every active, non-archived channel where {@code personId} is an active member and {@code
   * skillIdOrSlug} is attached, paired with the atomic stream cursor.
   */
  public static Positioned<SkillChannels> channelsForSkillPositioned(
      Sqlite db, String personId, String skillIdOrSlug) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(skillIdOrSlug, "Skill id");
    return db.read(
        () -> {
          var pos = StreamLog.position(db);
          var skill =
              SkillCodec.findScoped(db, SkillScope.COMPANY, null, skillIdOrSlug)
                  .orElseThrow(MessagingNotFoundException::skill);
          var channels =
              db.query(
                  """
                  SELECT ch.id, ch.name, cs.attached_by, cs.attached_at
                  FROM channel_skills cs
                  JOIN channels ch ON ch.id = cs.channel_id AND ch.archived_at IS NULL
                  JOIN channel_members cm ON cm.channel_id = cs.channel_id
                   AND cm.member_id = ?1 AND cm.left_at IS NULL
                  WHERE cs.skill_id = ?2
                  ORDER BY ch.name ASC, ch.id ASC""",
                  row -> new AttachedChannel(row.text(0), row.text(1), row.text(2), row.instant(3)),
                  personId,
                  skill.id());
          return new Positioned<>(new SkillChannels(skill.id(), channels), pos);
        });
  }

  /** Lists all company skills alongside each skill's visible attached channels in one snapshot. */
  public static Positioned<List<SkillWithChannels>> listCompanyWithChannelsPositioned(
      Sqlite db, String personId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    return db.read(
        () -> {
          var pos = StreamLog.position(db);
          var skills =
              db.query(
                  "SELECT "
                      + SkillCodec.SKILL_COLS
                      + " FROM skills s WHERE s.scope = 'company' ORDER BY s.slug ASC",
                  SkillCodec::mapSkill);
          var bySkill = new LinkedHashMap<String, List<AttachedChannelRef>>();
          var attachments =
              db.query(
                  """
                  SELECT cs.skill_id, ch.id, ch.name
                  FROM channel_skills cs
                  JOIN channels ch ON ch.id = cs.channel_id AND ch.archived_at IS NULL
                  JOIN channel_members cm ON cm.channel_id = cs.channel_id
                   AND cm.member_id = ?1 AND cm.left_at IS NULL
                  ORDER BY cs.skill_id ASC, ch.name ASC, ch.id ASC""",
                  row ->
                      new SkillChannelRow(
                          row.text(0), new AttachedChannelRef(row.text(1), row.text(2))),
                  personId);
          for (var attachment : attachments) {
            bySkill
                .computeIfAbsent(attachment.skillId(), k -> new ArrayList<>())
                .add(attachment.channel());
          }
          var enriched =
              skills.stream()
                  .map(
                      skill ->
                          new SkillWithChannels(
                              skill, List.copyOf(bySkill.getOrDefault(skill.id(), List.of()))))
                  .toList();
          return new Positioned<>(enriched, pos);
        });
  }

  /**
   * Finds a company skill by id or slug alongside its visible attached channels in one snapshot.
   */
  public static Optional<Positioned<SkillWithChannels>> findCompanyWithChannelsPositioned(
      Sqlite db, String personId, String idOrSlug) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(idOrSlug, "Skill id");
    return db.read(
        () -> {
          var pos = StreamLog.position(db);
          return SkillCodec.findScoped(db, SkillScope.COMPANY, null, idOrSlug)
              .map(
                  skill -> {
                    var channels =
                        db.query(
                            """
                            SELECT ch.id, ch.name
                            FROM channel_skills cs
                            JOIN channels ch ON ch.id = cs.channel_id AND ch.archived_at IS NULL
                            JOIN channel_members cm ON cm.channel_id = cs.channel_id
                             AND cm.member_id = ?1 AND cm.left_at IS NULL
                            WHERE cs.skill_id = ?2
                            ORDER BY ch.name ASC, ch.id ASC""",
                            row -> new AttachedChannelRef(row.text(0), row.text(1)),
                            personId,
                            skill.id());
                    return new Positioned<>(new SkillWithChannels(skill, channels), pos);
                  });
        });
  }
}
