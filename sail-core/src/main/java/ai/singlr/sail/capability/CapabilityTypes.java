/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

import java.time.Instant;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import java.util.Optional;

/** Value types and enums for the company skills and MCP integrations registries. */
public final class CapabilityTypes {

  private CapabilityTypes() {}

  /** Supported MCP connector transport kinds. */
  public enum IntegrationKind {
    MCP_STDIO("mcp_stdio"),
    MCP_HTTP("mcp_http");

    private final String wire;

    IntegrationKind(String wire) {
      this.wire = wire;
    }

    public String wire() {
      return wire;
    }

    public static Optional<IntegrationKind> of(String wire) {
      return Arrays.stream(values()).filter(v -> v.wire.equals(wire)).findFirst();
    }
  }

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
      Instant createdAt) {}

  /** Stored MCP integration metadata. Never carries plaintext secret values; only key names. */
  public record Integration(
      String id,
      String slug,
      String name,
      IntegrationKind kind,
      boolean enabled,
      Map<String, Object> transport,
      List<String> secretKeys,
      Map<String, ToolPolicy> toolPolicies,
      boolean autoAttach,
      String createdBy,
      String updatedBy,
      Instant createdAt,
      Instant updatedAt) {

    public Integration {
      transport = transport == null ? Map.of() : Map.copyOf(transport);
      secretKeys = secretKeys == null ? List.of() : List.copyOf(secretKeys);
      toolPolicies = toolPolicies == null ? Map.of() : Map.copyOf(toolPolicies);
    }
  }

  /** Skill attached to a specific channel. */
  public record ChannelSkill(Skill skill, String attachedBy, Instant attachedAt) {}

  /** Integration attached to a specific channel, with optional tool policy overrides. */
  public record ChannelIntegration(
      Integration integration,
      Map<String, ToolPolicy> toolPoliciesOverride,
      String attachedBy,
      Instant attachedAt) {

    public ChannelIntegration {
      toolPoliciesOverride =
          toolPoliciesOverride == null ? Map.of() : Map.copyOf(toolPoliciesOverride);
    }
  }

  /**
   * Internal resolved integration for materialization inside a container or host MCP config,
   * carrying decrypted secrets and merged channel tool policies. Never serialized to HTTP views.
   */
  public record EffectiveIntegration(
      Integration integration,
      Map<String, String> decryptedSecrets,
      Map<String, ToolPolicy> effectivePolicies) {

    public EffectiveIntegration {
      decryptedSecrets = decryptedSecrets == null ? Map.of() : Map.copyOf(decryptedSecrets);
      effectivePolicies = effectivePolicies == null ? Map.of() : Map.copyOf(effectivePolicies);
    }

    @Override
    public String toString() {
      return "EffectiveIntegration[integration="
          + integration
          + ", secretKeys="
          + decryptedSecrets.keySet()
          + ", effectivePolicies="
          + effectivePolicies
          + "]";
    }
  }

  /** Validated input for creating a company skill. */
  public record CreateSkill(
      String slug, String name, String description, String contentMd, boolean autoAttach) {}

  /** Validated input for updating an existing company skill. */
  public record UpdateSkill(
      String name, String description, String contentMd, Boolean autoAttach) {}

  /** Validated input for creating an MCP integration. */
  public record CreateIntegration(
      String slug,
      String name,
      IntegrationKind kind,
      boolean enabled,
      Map<String, Object> transport,
      Map<String, String> secrets,
      Map<String, ToolPolicy> toolPolicies,
      boolean autoAttach) {}

  /** Validated input for updating an existing MCP integration. */
  public record UpdateIntegration(
      String name,
      IntegrationKind kind,
      Boolean enabled,
      Map<String, Object> transport,
      Map<String, String> secrets,
      Map<String, ToolPolicy> toolPolicies,
      Boolean autoAttach) {}
}
