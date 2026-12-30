/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

import ai.singlr.sail.capability.CapabilityTypes.Skill;
import ai.singlr.sail.capability.CapabilityTypes.SkillScope;
import ai.singlr.sail.capability.CapabilityTypes.SkillVersion;
import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.StageSkill;
import ai.singlr.sail.store.PreconditionConflictException;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.List;
import java.util.Optional;

/** Row mapping, validation, and {@code skill_versions} persistence helpers for skills. */
final class SkillCodec {

  static final int MAX_NAME_CHARS = 128;
  static final int MAX_DESCRIPTION_CHARS = 1024;
  static final int MAX_VERSIONS_LIST = 50;

  static final String SKILL_COLS =
      """
      s.id, s.slug, s.name, s.description, s.scope, s.person_id, s.version, s.content_md,
      s.content_sha256, s.auto_attach, s.created_by, s.updated_by, s.created_at, s.updated_at,
      COALESCE(
          (SELECT COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)
             FROM fdes f WHERE f.id = s.updated_by),
          (SELECT COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)
             FROM fdes f WHERE f.handle = s.updated_by))""";

  static final String VERSION_COLS =
      """
      sv.skill_id, sv.version, sv.name, sv.description, sv.content_md, sv.content_sha256,
      sv.created_by, sv.created_at,
      COALESCE(
          (SELECT COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)
             FROM fdes f WHERE f.id = sv.created_by),
          (SELECT COALESCE(NULLIF(TRIM(f.display_name), ''), f.handle)
             FROM fdes f WHERE f.handle = sv.created_by))""";

  private SkillCodec() {}

  static boolean slugExistsInTx(Sqlite db, SkillScope scope, String personId, String slug) {
    return (scope == SkillScope.COMPANY
            ? db.queryOne(
                "SELECT 1 FROM skills WHERE scope = 'company' AND slug = ?1", row -> 1, slug)
            : db.queryOne(
                "SELECT 1 FROM skills WHERE scope = 'person' AND person_id = ?1 AND slug = ?2",
                row -> 1,
                personId,
                slug))
        .isPresent();
  }

  static void validateRenderedSkill(
      String slug, String name, String description, String contentMd) {
    FieldsRefused.naming(
        "content_md",
        "Use valid Markdown instructions (start with valid YAML frontmatter or plain Markdown"
            + " without a leading '---' fence).",
        () -> {
          var rendered = SkillRegistryStore.renderSkillMd(slug, name, description, contentMd);
          var bytes = rendered.getBytes(StandardCharsets.UTF_8);
          return StageSkill.of(
              slug,
              rendered,
              List.of(
                  new StageSkill.File(
                      StageSkill.MANIFEST, Secrets.hash(rendered), bytes.length, 0644)));
        });
  }

  static String requireContent(String contentMd) {
    if (Strings.isBlank(contentMd)) {
      throw FieldsRefused.of(
          "content_md",
          "content_md must not be blank.",
          "Enter Markdown instructions for this skill.");
    }
    var trimmed = contentMd.trim();
    if (trimmed.codePointCount(0, trimmed.length()) > StageSkill.MAX_BODY_CODE_POINTS) {
      throw FieldsRefused.of(
          "content_md",
          "content_md exceeds maximum length of "
              + StageSkill.MAX_BODY_CODE_POINTS
              + " code points.",
          "Shorten content_md to at most " + StageSkill.MAX_BODY_CODE_POINTS + " characters.");
    }
    return trimmed;
  }

  static String requireBounded(String raw, String field, int max) {
    return FieldsRefused.naming(
        field,
        "Enter 1 to " + max + " characters for " + field + ".",
        () -> {
          var trimmed = Strings.requireNonBlank(raw, field).trim();
          if (trimmed.length() > max) {
            throw new IllegalArgumentException(field + " must be at most " + max + " characters.");
          }
          return trimmed;
        });
  }

  static String boundedOptional(String raw, String field, int max) {
    return FieldsRefused.naming(
        field,
        "Keep " + field + " to at most " + max + " characters.",
        () -> {
          if (raw == null) {
            return "";
          }
          var trimmed = raw.trim();
          if (trimmed.length() > max) {
            throw new IllegalArgumentException(field + " must be at most " + max + " characters.");
          }
          return trimmed;
        });
  }

  static void checkPrecondition(
      Sqlite db, Skill current, Integer expectedVersion, Instant expectedUpdatedAt) {
    if (expectedVersion != null && current.version() != expectedVersion) {
      throw new PreconditionConflictException(
          "Skill '"
              + current.slug()
              + "' is at version "
              + current.version()
              + " (expected "
              + expectedVersion
              + ").",
          current.version(),
          current.updatedBy(),
          current.updatedByName(),
          current.updatedAt(),
          StreamLog.position(db));
    }
    if (expectedUpdatedAt != null && !current.updatedAt().equals(expectedUpdatedAt)) {
      throw new PreconditionConflictException(
          "Skill '"
              + current.slug()
              + "' was updated at "
              + current.updatedAt()
              + " (expected "
              + expectedUpdatedAt
              + ").",
          current.version(),
          current.updatedBy(),
          current.updatedByName(),
          current.updatedAt(),
          StreamLog.position(db));
    }
  }

  static List<SkillVersion> listVersions(Sqlite db, String skillId) {
    return db.query(
        "SELECT "
            + VERSION_COLS
            + " FROM skill_versions sv"
            + " WHERE sv.skill_id = ?1"
            + " ORDER BY sv.version DESC"
            + " LIMIT ?2",
        SkillCodec::mapVersion,
        skillId,
        MAX_VERSIONS_LIST);
  }

  static Optional<SkillVersion> findVersion(Sqlite db, String skillId, int version) {
    return db.queryOne(
        "SELECT "
            + VERSION_COLS
            + " FROM skill_versions sv WHERE sv.skill_id = ?1 AND sv.version = ?2",
        SkillCodec::mapVersion,
        skillId,
        version);
  }

  static void recordVersion(
      Sqlite db,
      String skillId,
      int version,
      String name,
      String description,
      String contentMd,
      String sha256,
      String actorId,
      Instant now) {
    db.execute(
        """
        INSERT INTO skill_versions (
            skill_id, version, name, description, content_md, content_sha256,
            created_by, created_at)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)""",
        skillId,
        version,
        name,
        description,
        contentMd,
        sha256,
        actorId,
        now);
  }

  static Skill mapSkill(Sqlite.Row row) {
    return new Skill(
        row.text(0),
        row.text(1),
        row.text(2),
        row.text(3),
        SkillScope.of(row.text(4)).orElse(SkillScope.COMPANY),
        row.text(5),
        (int) row.integer(6),
        row.text(7),
        row.text(8),
        row.integer(9) != 0,
        row.text(10),
        row.text(11),
        row.instant(12),
        row.instant(13),
        row.text(14));
  }

  static SkillVersion mapVersion(Sqlite.Row row) {
    return new SkillVersion(
        row.text(0),
        (int) row.integer(1),
        row.text(2),
        row.text(3),
        row.text(4),
        row.text(5),
        row.text(6),
        row.instant(7),
        row.text(8));
  }

  static Optional<Skill> findById(Sqlite db, String id) {
    return db.queryOne(
        "SELECT " + SKILL_COLS + " FROM skills s WHERE s.id = ?1", SkillCodec::mapSkill, id);
  }

  static Optional<Skill> findScoped(Sqlite db, SkillScope scope, String personId, String idOrSlug) {
    if (scope == SkillScope.COMPANY) {
      return db.queryOne(
          "SELECT "
              + SKILL_COLS
              + " FROM skills s WHERE s.scope = 'company' AND (s.id = ?1 OR s.slug = ?1)",
          SkillCodec::mapSkill,
          idOrSlug);
    }
    return db.queryOne(
        "SELECT "
            + SKILL_COLS
            + " FROM skills s WHERE s.scope = 'person' AND s.person_id = ?1"
            + " AND (s.id = ?2 OR s.slug = ?2)",
        SkillCodec::mapSkill,
        personId,
        idOrSlug);
  }

  static void emitChanged(Sqlite db, Skill skill, Instant now) {
    var audience =
        skill.scope() == SkillScope.PERSON
            ? StreamLog.Audience.personOnly(skill.personId())
            : StreamLog.Audience.company();
    StreamLog.foundationChanged(db, audience, "skill", skill.id(), now);
  }
}
