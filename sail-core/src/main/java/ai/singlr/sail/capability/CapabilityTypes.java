/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

import java.time.Instant;
import java.util.Arrays;
import java.util.List;
import java.util.Optional;

/** Value types and enums for the company skills registry and connector tool policies. */
public final class CapabilityTypes {

  private CapabilityTypes() {}

  /**
   * Fail-closed approval policy for an MCP tool call. Higher {@link #rank()} means strictly more
   * restrictive: non-admins may tighten a channel override but never lower its rank.
   */
  public enum ToolPolicy {
    AUTO("auto", 0),
    ASK_INBOX("ask_inbox", 1),
    DENY("deny", 2);

    private final String wire;
    private final int rank;

    ToolPolicy(String wire, int rank) {
      this.wire = wire;
      this.rank = rank;
    }

    public String wire() {
      return wire;
    }

    public int rank() {
      return rank;
    }

    public static Optional<ToolPolicy> of(String wire) {
      return Arrays.stream(values()).filter(v -> v.wire.equals(wire)).findFirst();
    }
  }

  /** Ownership scope of a stored skill. */
  public enum SkillScope {
    COMPANY("company"),
    PERSON("person");

    private final String wire;

    SkillScope(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<SkillScope> of(String wire) {
      return Arrays.stream(values()).filter(v -> v.wire.equals(wire)).findFirst();
    }
  }

  /** Stored company or personal skill definition. */
  public record Skill(
      String id,
      String slug,
      String name,
      String description,
      SkillScope scope,
      String personId,
      int version,
      String contentMd,
      String contentSha256,
      boolean autoAttach,
      String createdBy,
      String updatedBy,
      Instant createdAt,
      Instant updatedAt,
      String updatedByName) {

    public Skill {
      scope = scope == null ? SkillScope.COMPANY : scope;
    }

    /** Backwards-compatible constructor without resolved {@code updatedByName}. */
    public Skill(
        String id,
        String slug,
        String name,
        String description,
        SkillScope scope,
        String personId,
        int version,
        String contentMd,
        String contentSha256,
        boolean autoAttach,
        String createdBy,
        String updatedBy,
        Instant createdAt,
        Instant updatedAt) {
      this(
          id,
          slug,
          name,
          description,
          scope,
          personId,
          version,
          contentMd,
          contentSha256,
          autoAttach,
          createdBy,
          updatedBy,
          createdAt,
          updatedAt,
          null);
    }

    /** Backwards-compatible constructor for company-scoped skills. */
    public Skill(
        String id,
        String slug,
        String name,
        String description,
        int version,
        String contentMd,
        String contentSha256,
        boolean autoAttach,
        String createdBy,
        String updatedBy,
        Instant createdAt,
        Instant updatedAt) {
      this(
          id,
          slug,
          name,
          description,
          SkillScope.COMPANY,
          null,
          version,
          contentMd,
          contentSha256,
          autoAttach,
          createdBy,
          updatedBy,
          createdAt,
          updatedAt,
          null);
    }
  }

  /** Immutable historical revision of a skill stored in {@code skill_versions}. */
  public record SkillVersion(
      String skillId,
      int version,
      String name,
      String description,
      String contentMd,
      String contentSha256,
      String createdBy,
      Instant createdAt,
      String createdByName) {

    /** Backwards-compatible constructor without resolved {@code createdByName}. */
    public SkillVersion(
        String skillId,
        int version,
        String name,
        String description,
        String contentMd,
        String contentSha256,
        String createdBy,
        Instant createdAt) {
      this(
          skillId,
          version,
          name,
          description,
          contentMd,
          contentSha256,
          createdBy,
          createdAt,
          null);
    }
  }

  /** Skill attached to a specific channel. */
  public record ChannelSkill(Skill skill, String attachedBy, Instant attachedAt) {}

  /**
   * Result of attaching a company skill to a channel, distinguishing new vs existing attachment.
   */
  public record AttachResult(ChannelSkill channelSkill, boolean created) {}

  /** Channel reference embedded on company skill responses. */
  public record AttachedChannelRef(String id, String name) {}

  /** Detailed channel attachment row returned by {@code GET /v1/skills/{id}/channels}. */
  public record AttachedChannel(String id, String name, String attachedBy, Instant attachedAt) {}

  /** Company skill paired with its visible attached channels from the same read snapshot. */
  public record SkillWithChannels(Skill skill, List<AttachedChannelRef> channels) {}

  /** Validated input for creating a company skill. */
  public record CreateSkill(
      String slug, String name, String description, String contentMd, boolean autoAttach) {}

  /** Validated input for updating an existing company or personal skill. */
  public record UpdateSkill(
      String name,
      String description,
      String contentMd,
      Boolean autoAttach,
      Integer expectedVersion,
      Instant expectedUpdatedAt) {

    public UpdateSkill(String name, String description, String contentMd, Boolean autoAttach) {
      this(name, description, contentMd, autoAttach, null, null);
    }
  }
}
