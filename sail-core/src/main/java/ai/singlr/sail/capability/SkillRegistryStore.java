/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

import ai.singlr.sail.capability.CapabilityTypes.ChannelSkill;
import ai.singlr.sail.capability.CapabilityTypes.CreateSkill;
import ai.singlr.sail.capability.CapabilityTypes.Skill;
import ai.singlr.sail.capability.CapabilityTypes.UpdateSkill;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.StageSkill;
import ai.singlr.sail.store.MessagingAccess;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.nio.charset.StandardCharsets;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Persistent registry for company skills ({@code skills}) and channel attachments ({@code
 * channel_skills}).
 */
public final class SkillRegistryStore {

  private static final int MAX_NAME_CHARS = 128;
  private static final int MAX_DESCRIPTION_CHARS = 1024;

  private static final String SKILL_COLS =
      """
      s.id, s.slug, s.name, s.description, s.version, s.content_md, s.content_sha256,
      s.auto_attach, s.created_by, s.updated_by, s.created_at, s.updated_at""";

  private final Sqlite db;
  private final MessagingAccess access;
  private final InstantSource clock;

  public SkillRegistryStore(Sqlite db, InstantSource clock) {
    this.db = Objects.requireNonNull(db, "db");
    this.access = new MessagingAccess(db);
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /** Lists all company skills ordered by slug. */
  public List<Skill> list() {
    return listPositioned().value();
  }

  /** Lists all company skills ordered by slug alongside the stream cursor of the same snapshot. */
  public Positioned<List<Skill>> listPositioned() {
    return db.read(
        () -> {
          var position = StreamLog.position(db);
          var list =
              db.query(
                  "SELECT " + SKILL_COLS + " FROM skills s ORDER BY s.slug ASC",
                  SkillRegistryStore::mapSkill);
          return new Positioned<>(list, position);
        });
  }

  /** Finds a company skill by id or slug. */
  public Optional<Skill> find(String idOrSlug) {
    return findPositioned(idOrSlug).map(Positioned::value);
  }

  /** Finds a company skill by id or slug alongside the stream cursor of the same snapshot. */
  public Optional<Positioned<Skill>> findPositioned(String idOrSlug) {
    Strings.requireNonBlank(idOrSlug, "Skill id");
    return db.read(
        () -> {
          var position = StreamLog.position(db);
          return findInTx(idOrSlug).map(skill -> new Positioned<>(skill, position));
        });
  }

  /** Creates a new company skill at version 1. */
  public Skill create(String actorId, CreateSkill spec) {
    return createPositioned(actorId, spec).value();
  }

  /** Creates a new company skill alongside the stream cursor of the same write transaction. */
  public Positioned<Skill> createPositioned(String actorId, CreateSkill spec) {
    Strings.requireNonBlank(actorId, "Actor id");
    Objects.requireNonNull(spec, "spec");
    StageSkill.requireName(spec.slug());
    var name = requireBounded(spec.name(), "name", MAX_NAME_CHARS);
    var description = boundedOptional(spec.description(), "description", MAX_DESCRIPTION_CHARS);
    var contentMd = requireContent(spec.contentMd());
    validateRenderedSkill(spec.slug(), name, description, contentMd);
    var sha256 = Secrets.hash(contentMd);
    var now = clock.instant();
    var id = Ids.newId().toString();
    return db.transaction(
        () -> {
          if (db.queryOne("SELECT 1 FROM skills WHERE slug = ?1", row -> 1, spec.slug())
              .isPresent()) {
            throw new MessagingConflictException(
                "Skill slug '" + spec.slug() + "' already exists.");
          }
          db.execute(
              """
              INSERT INTO skills (
                  id, slug, name, description, version, content_md, content_sha256, auto_attach,
                  created_by, updated_by, created_at, updated_at)
              VALUES (?1, ?2, ?3, ?4, 1, ?5, ?6, ?7, ?8, ?8, ?9, ?9)""",
              id,
              spec.slug(),
              name,
              description,
              contentMd,
              sha256,
              spec.autoAttach() ? 1 : 0,
              actorId,
              now);
          var created = findInTx(id).orElseThrow();
          StreamLog.foundationChanged(db, StreamLog.Audience.company(), "skill", created.id(), now);
          return new Positioned<>(created, StreamLog.position(db));
        });
  }

  /** Updates a company skill, incrementing its version whenever {@code content_md} changes. */
  public Skill update(String actorId, String idOrSlug, UpdateSkill spec) {
    return updatePositioned(actorId, idOrSlug, spec).value();
  }

  /** Updates a company skill alongside the stream cursor of the same write transaction. */
  public Positioned<Skill> updatePositioned(String actorId, String idOrSlug, UpdateSkill spec) {
    Strings.requireNonBlank(actorId, "Actor id");
    Strings.requireNonBlank(idOrSlug, "Skill id");
    Objects.requireNonNull(spec, "spec");
    var now = clock.instant();
    return db.transaction(
        () -> {
          var current = findInTx(idOrSlug).orElseThrow(MessagingNotFoundException::skill);
          var name =
              spec.name() != null
                  ? requireBounded(spec.name(), "name", MAX_NAME_CHARS)
                  : current.name();
          var description =
              spec.description() != null
                  ? boundedOptional(spec.description(), "description", MAX_DESCRIPTION_CHARS)
                  : current.description();
          var contentMd =
              spec.contentMd() != null ? requireContent(spec.contentMd()) : current.contentMd();
          validateRenderedSkill(current.slug(), name, description, contentMd);
          var sha256 = Secrets.hash(contentMd);
          var version =
              sha256.equals(current.contentSha256()) ? current.version() : current.version() + 1;
          var autoAttach = spec.autoAttach() != null ? spec.autoAttach() : current.autoAttach();
          if (Objects.equals(name, current.name())
              && Objects.equals(description, current.description())
              && Objects.equals(contentMd, current.contentMd())
              && autoAttach == current.autoAttach()) {
            return new Positioned<>(current, StreamLog.position(db));
          }
          db.execute(
              """
              UPDATE skills
              SET name = ?2, description = ?3, version = ?4, content_md = ?5,
                  content_sha256 = ?6, auto_attach = ?7, updated_by = ?8, updated_at = ?9
              WHERE id = ?1""",
              current.id(),
              name,
              description,
              version,
              contentMd,
              sha256,
              autoAttach ? 1 : 0,
              actorId,
              now);
          var updated = findInTx(current.id()).orElseThrow();
          StreamLog.foundationChanged(db, StreamLog.Audience.company(), "skill", updated.id(), now);
          return new Positioned<>(updated, StreamLog.position(db));
        });
  }

  /** Deletes a company skill by id or slug. */
  public void delete(String idOrSlug) {
    deletePositioned(idOrSlug);
  }

  /** Deletes a company skill and returns the stream cursor of the same write transaction. */
  public long deletePositioned(String idOrSlug) {
    Strings.requireNonBlank(idOrSlug, "Skill id");
    return db.transaction(
        () -> {
          var current = findInTx(idOrSlug).orElseThrow(MessagingNotFoundException::skill);
          db.execute("DELETE FROM skills WHERE id = ?1", current.id());
          StreamLog.foundationChanged(
              db, StreamLog.Audience.company(), "skill", current.id(), clock.instant());
          return StreamLog.position(db);
        });
  }

  /** Lists skills explicitly attached to {@code channelId}, visible to active channel members. */
  public List<ChannelSkill> channelSkills(String personId, String channelId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    return db.read(
        () -> {
          access.checkChannelMember(personId, channelId);
          return db.query(
              "SELECT "
                  + SKILL_COLS
                  + ", cs.attached_by, cs.attached_at"
                  + " FROM channel_skills cs"
                  + " JOIN skills s ON s.id = cs.skill_id"
                  + " WHERE cs.channel_id = ?1"
                  + " ORDER BY s.slug ASC",
              row -> new ChannelSkill(mapSkill(row), row.text(12), row.instant(13)),
              channelId);
        });
  }

  /** Attaches {@code skillIdOrSlug} to {@code channelId} (idempotent upsert). */
  public ChannelSkill attachToChannel(String personId, String channelId, String skillIdOrSlug) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    Strings.requireNonBlank(skillIdOrSlug, "Skill id");
    var now = clock.instant();
    return db.transaction(
        () -> {
          access.checkChannelMember(personId, channelId);
          var skill = findInTx(skillIdOrSlug).orElseThrow(MessagingNotFoundException::skill);
          db.execute(
              """
              INSERT INTO channel_skills (channel_id, skill_id, attached_by, attached_at)
              VALUES (?1, ?2, ?3, ?4)
              ON CONFLICT (channel_id, skill_id) DO UPDATE
                SET attached_by = excluded.attached_by, attached_at = excluded.attached_at""",
              channelId,
              skill.id(),
              personId,
              now);
          return new ChannelSkill(skill, personId, now);
        });
  }

  /** Detaches {@code skillIdOrSlug} from {@code channelId}. */
  public void detachFromChannel(String personId, String channelId, String skillIdOrSlug) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    Strings.requireNonBlank(skillIdOrSlug, "Skill id");
    db.transaction(
        () -> {
          access.checkChannelMember(personId, channelId);
          var skill = findInTx(skillIdOrSlug).orElseThrow(MessagingNotFoundException::skill);
          db.execute(
              "DELETE FROM channel_skills WHERE channel_id = ?1 AND skill_id = ?2",
              channelId,
              skill.id());
        });
  }

  /** Effective skills for {@code channelId}: union of {@code auto_attach} and attached skills. */
  public List<Skill> effectiveForChannel(String channelId) {
    MessagingLimits.requireChannelId(channelId);
    var found =
        new ArrayList<>(
            db.read(
                () ->
                    db.query(
                        "SELECT "
                            + SKILL_COLS
                            + " FROM skills s"
                            + " WHERE s.auto_attach = 1"
                            + " UNION ALL"
                            + " SELECT "
                            + SKILL_COLS
                            + " FROM channel_skills cs"
                            + " JOIN skills s ON s.id = cs.skill_id"
                            + " WHERE cs.channel_id = ?1 AND s.auto_attach = 0",
                        SkillRegistryStore::mapSkill,
                        channelId)));
    found.sort(Comparator.comparing(Skill::slug));
    return List.copyOf(found);
  }

  /**
   * Renders a skill's {@code SKILL.md} body, synthesizing YAML-safe frontmatter when the stored
   * markdown does not already supply one.
   */
  public static String renderSkillMd(String slug, String name, String description, String raw) {
    if (raw.startsWith("---\n") || raw.startsWith("---\r\n")) {
      return raw;
    }
    var summary = description == null || description.isBlank() ? name : description;
    return "---\nname: "
        + slug
        + "\ndescription: "
        + YamlUtil.dumpJsonValue(summary)
        + "\n---\n\n"
        + raw;
  }

  private static void validateRenderedSkill(
      String slug, String name, String description, String contentMd) {
    var rendered = renderSkillMd(slug, name, description, contentMd);
    var bytes = rendered.getBytes(StandardCharsets.UTF_8);
    StageSkill.of(
        slug,
        rendered,
        List.of(
            new StageSkill.File(StageSkill.MANIFEST, Secrets.hash(rendered), bytes.length, 0644)));
  }

  private Optional<Skill> findInTx(String idOrSlug) {
    return db.queryOne(
        "SELECT " + SKILL_COLS + " FROM skills s WHERE s.id = ?1 OR s.slug = ?1",
        SkillRegistryStore::mapSkill,
        idOrSlug);
  }

  private static String requireContent(String contentMd) {
    var trimmed = Strings.requireNonBlank(contentMd, "content_md");
    if (trimmed.codePointCount(0, trimmed.length()) > StageSkill.MAX_BODY_CODE_POINTS) {
      throw new IllegalArgumentException(
          "content_md exceeds maximum length of "
              + StageSkill.MAX_BODY_CODE_POINTS
              + " code points.");
    }
    return trimmed;
  }

  private static String requireBounded(String raw, String field, int max) {
    var trimmed = Strings.requireNonBlank(raw, field).trim();
    if (trimmed.length() > max) {
      throw new IllegalArgumentException(field + " must be at most " + max + " characters.");
    }
    return trimmed;
  }

  private static String boundedOptional(String raw, String field, int max) {
    if (raw == null) {
      return "";
    }
    var trimmed = raw.trim();
    if (trimmed.length() > max) {
      throw new IllegalArgumentException(field + " must be at most " + max + " characters.");
    }
    return trimmed;
  }

  private static Skill mapSkill(Sqlite.Row row) {
    return new Skill(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        (int) row.integer(4),
        row.text(5),
        row.text(6),
        row.integer(7) != 0,
        row.text(8),
        row.text(9),
        row.instant(10),
        row.instant(11));
  }
}
