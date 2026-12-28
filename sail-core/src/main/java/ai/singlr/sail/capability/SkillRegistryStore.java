/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

import ai.singlr.sail.capability.CapabilityTypes.AttachResult;
import ai.singlr.sail.capability.CapabilityTypes.ChannelSkill;
import ai.singlr.sail.capability.CapabilityTypes.CreateSkill;
import ai.singlr.sail.capability.CapabilityTypes.Skill;
import ai.singlr.sail.capability.CapabilityTypes.SkillScope;
import ai.singlr.sail.capability.CapabilityTypes.SkillVersion;
import ai.singlr.sail.capability.CapabilityTypes.UpdateSkill;
import ai.singlr.sail.common.FieldsRefused;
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
import java.time.Instant;
import java.time.InstantSource;
import java.time.temporal.ChronoUnit;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

/**
 * Persistent registry for company and personal skills ({@code skills}), skill version history
 * ({@code skill_versions}), and channel attachments ({@code channel_skills}).
 */
public final class SkillRegistryStore {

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
                  "SELECT "
                      + SkillCodec.SKILL_COLS
                      + " FROM skills s WHERE s.scope = 'company' ORDER BY s.slug ASC",
                  SkillCodec::mapSkill);
          return new Positioned<>(list, position);
        });
  }

  /** Lists all personal skills owned by {@code personId}, ordered by slug. */
  public Positioned<List<Skill>> listPersonalPositioned(String personId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    return db.read(
        () -> {
          var position = StreamLog.position(db);
          var list =
              db.query(
                  "SELECT "
                      + SkillCodec.SKILL_COLS
                      + " FROM skills s WHERE s.scope = 'person' AND s.person_id = ?1"
                      + " ORDER BY s.slug ASC",
                  SkillCodec::mapSkill,
                  personId);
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
          return SkillCodec.findScoped(db, SkillScope.COMPANY, null, idOrSlug)
              .map(skill -> new Positioned<>(skill, position));
        });
  }

  /** Finds a personal skill owned by {@code personId} by id or slug. */
  public Optional<Positioned<Skill>> findPersonalPositioned(String personId, String idOrSlug) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(idOrSlug, "Skill id");
    return db.read(
        () -> {
          var position = StreamLog.position(db);
          return SkillCodec.findScoped(db, SkillScope.PERSON, personId, idOrSlug)
              .map(skill -> new Positioned<>(skill, position));
        });
  }

  /** Creates a new company skill at version 1. */
  public Skill create(String actorId, CreateSkill spec) {
    return createPositioned(actorId, spec).value();
  }

  /** Creates a new company skill alongside the stream cursor of the same write transaction. */
  public Positioned<Skill> createPositioned(String actorId, CreateSkill spec) {
    Strings.requireNonBlank(actorId, "Actor id");
    return createScoped(actorId, SkillScope.COMPANY, null, spec);
  }

  /** Creates a new personal skill owned strictly by {@code personId} at version 1. */
  public Positioned<Skill> createPersonalPositioned(String personId, CreateSkill spec) {
    MessagingLimits.requirePersonId(personId, "Person id");
    return createScoped(
        personId,
        SkillScope.PERSON,
        personId,
        new CreateSkill(spec.slug(), spec.name(), spec.description(), spec.contentMd(), false));
  }

  private Positioned<Skill> createScoped(
      String actorId, SkillScope scope, String personId, CreateSkill spec) {
    Objects.requireNonNull(spec, "spec");
    FieldsRefused.naming(
        "slug",
        () -> {
          StageSkill.requireName(spec.slug());
          return spec.slug();
        });
    var name = SkillCodec.requireBounded(spec.name(), "name", SkillCodec.MAX_NAME_CHARS);
    var description =
        SkillCodec.boundedOptional(
            spec.description(), "description", SkillCodec.MAX_DESCRIPTION_CHARS);
    var contentMd = SkillCodec.requireContent(spec.contentMd());
    SkillCodec.validateRenderedSkill(spec.slug(), name, description, contentMd);
    var sha256 = Secrets.hash(contentMd);
    var now = clock.instant();
    var id = Ids.newId().toString();
    var autoAttach = scope == SkillScope.COMPANY && spec.autoAttach();
    return db.transaction(
        () -> {
          var duplicate =
              scope == SkillScope.COMPANY
                  ? db.queryOne(
                      "SELECT 1 FROM skills WHERE scope = 'company' AND slug = ?1",
                      row -> 1,
                      spec.slug())
                  : db.queryOne(
                      "SELECT 1 FROM skills WHERE scope = 'person' AND person_id = ?1 AND slug = ?2",
                      row -> 1,
                      personId,
                      spec.slug());
          if (duplicate.isPresent()) {
            throw new MessagingConflictException(
                "Skill slug '" + spec.slug() + "' already exists.", "slug");
          }
          db.execute(
              """
              INSERT INTO skills (
                  id, slug, name, description, scope, person_id, version, content_md,
                  content_sha256, auto_attach, created_by, updated_by, created_at, updated_at)
              VALUES (?1, ?2, ?3, ?4, ?5, ?6, 1, ?7, ?8, ?9, ?10, ?10, ?11, ?11)""",
              id,
              spec.slug(),
              name,
              description,
              scope.wire(),
              personId,
              contentMd,
              sha256,
              autoAttach ? 1 : 0,
              actorId,
              now);
          SkillCodec.recordVersion(db, id, 1, name, description, contentMd, sha256, actorId, now);
          var created = SkillCodec.findById(db, id).orElseThrow();
          SkillCodec.emitChanged(db, created, now);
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
    return updateScoped(actorId, SkillScope.COMPANY, null, idOrSlug, spec);
  }

  /** Updates a personal skill owned by {@code personId}. */
  public Positioned<Skill> updatePersonalPositioned(
      String personId, String idOrSlug, UpdateSkill spec) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(idOrSlug, "Skill id");
    Objects.requireNonNull(spec, "spec");
    return updateScoped(personId, SkillScope.PERSON, personId, idOrSlug, spec);
  }

  private Positioned<Skill> updateScoped(
      String actorId, SkillScope scope, String personId, String idOrSlug, UpdateSkill spec) {
    var now = clock.instant().truncatedTo(ChronoUnit.MILLIS);
    return db.transaction(
        () -> {
          var current =
              SkillCodec.findScoped(db, scope, personId, idOrSlug)
                  .orElseThrow(MessagingNotFoundException::skill);
          SkillCodec.checkPrecondition(
              db, current, spec.expectedVersion(), spec.expectedUpdatedAt());
          var name =
              spec.name() != null
                  ? SkillCodec.requireBounded(spec.name(), "name", SkillCodec.MAX_NAME_CHARS)
                  : current.name();
          var description =
              spec.description() != null
                  ? SkillCodec.boundedOptional(
                      spec.description(), "description", SkillCodec.MAX_DESCRIPTION_CHARS)
                  : current.description();
          var contentMd =
              spec.contentMd() != null
                  ? SkillCodec.requireContent(spec.contentMd())
                  : current.contentMd();
          SkillCodec.validateRenderedSkill(current.slug(), name, description, contentMd);
          var sha256 = Secrets.hash(contentMd);
          var contentChanged = !sha256.equals(current.contentSha256());
          var version = contentChanged ? current.version() + 1 : current.version();
          var autoAttach =
              scope == SkillScope.COMPANY && spec.autoAttach() != null
                  ? spec.autoAttach()
                  : current.autoAttach();
          if (Objects.equals(name, current.name())
              && Objects.equals(description, current.description())
              && Objects.equals(contentMd, current.contentMd())
              && autoAttach == current.autoAttach()) {
            return new Positioned<>(current, StreamLog.position(db));
          }
          var writeAt = now.isAfter(current.updatedAt()) ? now : current.updatedAt().plusMillis(1);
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
              writeAt);
          if (contentChanged) {
            SkillCodec.recordVersion(
                db, current.id(), version, name, description, contentMd, sha256, actorId, writeAt);
          }
          var updated = SkillCodec.findById(db, current.id()).orElseThrow();
          SkillCodec.emitChanged(db, updated, writeAt);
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
          var current =
              SkillCodec.findScoped(db, SkillScope.COMPANY, null, idOrSlug)
                  .orElseThrow(MessagingNotFoundException::skill);
          db.execute("DELETE FROM skills WHERE id = ?1", current.id());
          SkillCodec.emitChanged(db, current, clock.instant());
          return StreamLog.position(db);
        });
  }

  /** Deletes a personal skill owned by {@code personId}. */
  public long deletePersonalPositioned(String personId, String idOrSlug) {
    MessagingLimits.requirePersonId(personId, "Person id");
    Strings.requireNonBlank(idOrSlug, "Skill id");
    return db.transaction(
        () -> {
          var current =
              SkillCodec.findScoped(db, SkillScope.PERSON, personId, idOrSlug)
                  .orElseThrow(MessagingNotFoundException::skill);
          db.execute("DELETE FROM skills WHERE id = ?1", current.id());
          SkillCodec.emitChanged(db, current, clock.instant());
          return StreamLog.position(db);
        });
  }

  /** Lists recorded versions of a company or personal skill, newest first. */
  public Positioned<List<SkillVersion>> listVersionsPositioned(
      SkillScope scope, String personId, String idOrSlug) {
    Objects.requireNonNull(scope, "scope");
    if (scope == SkillScope.PERSON) {
      MessagingLimits.requirePersonId(personId, "Person id");
    }
    Strings.requireNonBlank(idOrSlug, "Skill id");
    return db.read(
        () -> {
          var skill =
              SkillCodec.findScoped(db, scope, personId, idOrSlug)
                  .orElseThrow(MessagingNotFoundException::skill);
          return new Positioned<>(SkillCodec.listVersions(db, skill.id()), StreamLog.position(db));
        });
  }

  /** Rolls a company or personal skill back to {@code targetVersion} by appending a new version. */
  public Positioned<Skill> rollbackPositioned(
      String actorId,
      SkillScope scope,
      String personId,
      String idOrSlug,
      int targetVersion,
      Integer expectedVersion,
      Instant expectedUpdatedAt) {
    Strings.requireNonBlank(actorId, "Actor id");
    Objects.requireNonNull(scope, "scope");
    if (scope == SkillScope.PERSON) {
      MessagingLimits.requirePersonId(personId, "Person id");
    }
    Strings.requireNonBlank(idOrSlug, "Skill id");
    if (targetVersion < 1) {
      throw new IllegalArgumentException("Skill version must be at least 1.");
    }
    var now = clock.instant().truncatedTo(ChronoUnit.MILLIS);
    return db.transaction(
        () -> {
          var current =
              SkillCodec.findScoped(db, scope, personId, idOrSlug)
                  .orElseThrow(MessagingNotFoundException::skill);
          SkillCodec.checkPrecondition(db, current, expectedVersion, expectedUpdatedAt);
          var target =
              SkillCodec.findVersion(db, current.id(), targetVersion)
                  .orElseThrow(MessagingNotFoundException::skill);
          var nextVersion = current.version() + 1;
          var writeAt = now.isAfter(current.updatedAt()) ? now : current.updatedAt().plusMillis(1);
          db.execute(
              """
              UPDATE skills
              SET name = ?2, description = ?3, version = ?4, content_md = ?5,
                  content_sha256 = ?6, updated_by = ?7, updated_at = ?8
              WHERE id = ?1""",
              current.id(),
              target.name(),
              target.description(),
              nextVersion,
              target.contentMd(),
              target.contentSha256(),
              actorId,
              writeAt);
          SkillCodec.recordVersion(
              db,
              current.id(),
              nextVersion,
              target.name(),
              target.description(),
              target.contentMd(),
              target.contentSha256(),
              actorId,
              writeAt);
          var updated = SkillCodec.findById(db, current.id()).orElseThrow();
          SkillCodec.emitChanged(db, updated, writeAt);
          return new Positioned<>(updated, StreamLog.position(db));
        });
  }

  /**
   * Lists skills explicitly attached to {@code channelId} alongside the stream cursor of the same
   * read snapshot, visible to active channel members.
   */
  public Positioned<List<ChannelSkill>> channelSkillsPositioned(String personId, String channelId) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    return db.read(
        () -> {
          access.checkChannelMember(personId, channelId);
          var pos = StreamLog.position(db);
          var list =
              db.query(
                  "SELECT "
                      + SkillCodec.SKILL_COLS
                      + ", cs.attached_by, cs.attached_at"
                      + " FROM channel_skills cs"
                      + " JOIN skills s ON s.id = cs.skill_id"
                      + " WHERE cs.channel_id = ?1 AND s.scope = 'company'"
                      + " ORDER BY s.slug ASC",
                  row -> new ChannelSkill(SkillCodec.mapSkill(row), row.text(15), row.instant(16)),
                  channelId);
          return new Positioned<>(list, pos);
        });
  }

  /**
   * Attaches {@code skillIdOrSlug} to {@code channelId} (idempotent) with its {@code Seq} and
   * whether the attachment was newly created ({@code created == true}) or already existed.
   */
  public Positioned<AttachResult> attachToChannel(
      String personId, String channelId, String skillIdOrSlug) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    Strings.requireNonBlank(skillIdOrSlug, "Skill id");
    var now = clock.instant();
    return db.transaction(
        () -> {
          access.checkChannelMember(personId, channelId);
          var skill =
              SkillCodec.findScoped(db, SkillScope.COMPANY, null, skillIdOrSlug)
                  .orElseThrow(MessagingNotFoundException::skill);
          var existing =
              db.queryOne(
                  """
                  SELECT attached_by, attached_at
                  FROM channel_skills
                  WHERE channel_id = ?1 AND skill_id = ?2""",
                  row -> new ChannelSkill(skill, row.text(0), row.instant(1)),
                  channelId,
                  skill.id());
          if (existing.isPresent()) {
            return new Positioned<>(
                new AttachResult(existing.get(), false), StreamLog.position(db));
          }
          db.execute(
              """
              INSERT INTO channel_skills (channel_id, skill_id, attached_by, attached_at)
              VALUES (?1, ?2, ?3, ?4)""",
              channelId,
              skill.id(),
              personId,
              now);
          StreamLog.foundationChanged(
              db, StreamLog.Audience.channel(channelId), "skill", skill.id(), now);
          return new Positioned<>(
              new AttachResult(new ChannelSkill(skill, personId, now), true),
              StreamLog.position(db));
        });
  }

  /** Detaches {@code skillIdOrSlug} from {@code channelId} and returns the commit {@code Seq}. */
  public long detachFromChannel(String personId, String channelId, String skillIdOrSlug) {
    MessagingLimits.requirePersonId(personId, "Person id");
    MessagingLimits.requireChannelId(channelId);
    Strings.requireNonBlank(skillIdOrSlug, "Skill id");
    var now = clock.instant();
    return db.transaction(
        () -> {
          access.checkChannelMember(personId, channelId);
          var skill =
              SkillCodec.findScoped(db, SkillScope.COMPANY, null, skillIdOrSlug)
                  .orElseThrow(MessagingNotFoundException::skill);
          db.execute(
              "DELETE FROM channel_skills WHERE channel_id = ?1 AND skill_id = ?2",
              channelId,
              skill.id());
          StreamLog.foundationChanged(
              db, StreamLog.Audience.channel(channelId), "skill", skill.id(), now);
          return StreamLog.position(db);
        });
  }

  /** Effective company skills for {@code channelId}: union of {@code auto_attach} and attached. */
  public List<Skill> effectiveForChannel(String channelId) {
    return effectiveForTurn(channelId, null, false);
  }

  /**
   * Effective skills for a turn: company {@code auto_attach} + channel-attached skills, plus the
   * acting person's personal skills when {@code personalAllowed} is true (company/channel slugs win
   * on collision).
   */
  public List<Skill> effectiveForTurn(String channelId, String personId, boolean personalAllowed) {
    MessagingLimits.requireChannelId(channelId);
    var merged = new java.util.LinkedHashMap<String, Skill>();
    db.read(
        () -> {
          var company =
              db.query(
                  "SELECT "
                      + SkillCodec.SKILL_COLS
                      + " FROM skills s"
                      + " WHERE s.scope = 'company' AND s.auto_attach = 1"
                      + " UNION ALL"
                      + " SELECT "
                      + SkillCodec.SKILL_COLS
                      + " FROM channel_skills cs"
                      + " JOIN skills s ON s.id = cs.skill_id"
                      + " WHERE cs.channel_id = ?1 AND s.scope = 'company' AND s.auto_attach = 0",
                  SkillCodec::mapSkill,
                  channelId);
          for (var skill : company) {
            merged.putIfAbsent(skill.slug(), skill);
          }
          if (personalAllowed && Strings.isNotBlank(personId)) {
            var personal =
                db.query(
                    "SELECT "
                        + SkillCodec.SKILL_COLS
                        + " FROM skills s WHERE s.scope = 'person' AND s.person_id = ?1"
                        + " ORDER BY s.slug ASC",
                    SkillCodec::mapSkill,
                    personId);
            for (var skill : personal) {
              merged.putIfAbsent(skill.slug(), skill);
            }
          }
          return null;
        });
    var found = new ArrayList<>(merged.values());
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
}
