/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.capability.CapabilityTypes.ChannelIntegration;
import ai.singlr.sail.capability.CapabilityTypes.ChannelSkill;
import ai.singlr.sail.capability.CapabilityTypes.CreateIntegration;
import ai.singlr.sail.capability.CapabilityTypes.CreateSkill;
import ai.singlr.sail.capability.CapabilityTypes.Integration;
import ai.singlr.sail.capability.CapabilityTypes.IntegrationKind;
import ai.singlr.sail.capability.CapabilityTypes.Skill;
import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.capability.CapabilityTypes.UpdateIntegration;
import ai.singlr.sail.capability.CapabilityTypes.UpdateSkill;
import ai.singlr.sail.capability.McpPolicyEvaluator;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.WireSchema;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** JSON request parsers and wire serializers for {@link CapabilitiesRouter}. */
final class CapabilitiesViews {

  private static final Set<String> CREATE_SKILL_FIELDS =
      Set.of("slug", "name", "description", "content_md", "auto_attach");
  private static final Set<String> UPDATE_SKILL_FIELDS =
      Set.of("name", "description", "content_md", "auto_attach");
  private static final Set<String> CREATE_INTEGRATION_FIELDS =
      Set.of(
          "slug",
          "name",
          "kind",
          "enabled",
          "transport",
          "secrets",
          "tool_policies",
          "auto_attach");
  private static final Set<String> UPDATE_INTEGRATION_FIELDS =
      Set.of("name", "kind", "enabled", "transport", "secrets", "tool_policies", "auto_attach");
  private static final Set<String> CHANNEL_INTEGRATION_FIELDS = Set.of("tool_policies_override");

  private CapabilitiesViews() {}

  static CreateSkill parseCreateSkill(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, CREATE_SKILL_FIELDS);
    return new CreateSkill(
        MessagingRequest.requireString(body, "slug"),
        MessagingRequest.requireString(body, "name"),
        MessagingRequest.optionalString(body, "description"),
        MessagingRequest.requireString(body, "content_md"),
        optionalBool(body, "auto_attach", false));
  }

  static UpdateSkill parseUpdateSkill(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, UPDATE_SKILL_FIELDS);
    return new UpdateSkill(
        MessagingRequest.optionalString(body, "name"),
        MessagingRequest.optionalString(body, "description"),
        MessagingRequest.optionalString(body, "content_md"),
        nullableBool(body, "auto_attach"));
  }

  static CreateIntegration parseCreateIntegration(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, CREATE_INTEGRATION_FIELDS);
    return new CreateIntegration(
        MessagingRequest.requireString(body, "slug"),
        MessagingRequest.requireString(body, "name"),
        parseKind(MessagingRequest.requireString(body, "kind")),
        optionalBool(body, "enabled", true),
        requireObjectMap(body, "transport"),
        optionalStringMap(body, "secrets"),
        McpPolicyEvaluator.parsePolicyMap(body.get("tool_policies")),
        optionalBool(body, "auto_attach", false));
  }

  static UpdateIntegration parseUpdateIntegration(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, UPDATE_INTEGRATION_FIELDS);
    var rawKind = MessagingRequest.optionalString(body, "kind");
    return new UpdateIntegration(
        MessagingRequest.optionalString(body, "name"),
        rawKind == null ? null : parseKind(rawKind),
        nullableBool(body, "enabled"),
        body.containsKey("transport") ? requireObjectMap(body, "transport") : null,
        body.containsKey("secrets") ? optionalStringMap(body, "secrets") : null,
        body.containsKey("tool_policies")
            ? McpPolicyEvaluator.parsePolicyMap(body.get("tool_policies"))
            : null,
        nullableBool(body, "auto_attach"));
  }

  static Map<String, ToolPolicy> parseChannelIntegrationOverride(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, CHANNEL_INTEGRATION_FIELDS);
    return McpPolicyEvaluator.parsePolicyMap(body.get("tool_policies_override"));
  }

  static ApiResponse skillsResponse(List<Skill> skills) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("skills", skills.stream().map(CapabilitiesViews::skillMap).toList());
    return ApiResponse.ok(body);
  }

  static ApiResponse skillResponse(int status, Skill skill) {
    var body = skillMap(skill);
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    return new ApiResponse(status, body);
  }

  static ApiResponse channelSkillsResponse(List<ChannelSkill> items) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("skills", items.stream().map(CapabilitiesViews::channelSkillMap).toList());
    return ApiResponse.ok(body);
  }

  static ApiResponse channelSkillResponse(ChannelSkill item) {
    var body = channelSkillMap(item);
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    return ApiResponse.ok(body);
  }

  static ApiResponse integrationsResponse(List<Integration> items) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("integrations", items.stream().map(CapabilitiesViews::integrationMap).toList());
    return ApiResponse.ok(body);
  }

  static ApiResponse integrationResponse(int status, Integration integration) {
    var body = integrationMap(integration);
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    return new ApiResponse(status, body);
  }

  static ApiResponse channelIntegrationsResponse(List<ChannelIntegration> items) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("integrations", items.stream().map(CapabilitiesViews::channelIntegrationMap).toList());
    return ApiResponse.ok(body);
  }

  static ApiResponse channelIntegrationResponse(ChannelIntegration item) {
    var body = channelIntegrationMap(item);
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    return ApiResponse.ok(body);
  }

  static Map<String, Object> skillMap(Skill s) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", s.id());
    map.put("slug", s.slug());
    map.put("name", s.name());
    map.put("description", s.description());
    if (s.scope() == ai.singlr.sail.capability.CapabilityTypes.SkillScope.PERSON) {
      map.put("scope", s.scope().wire());
      map.put("person_id", s.personId());
    }
    map.put("version", s.version());
    map.put("content_md", s.contentMd());
    map.put("content_sha256", s.contentSha256());
    map.put("auto_attach", s.autoAttach());
    map.put("created_by", s.createdBy());
    map.put("updated_by", s.updatedBy());
    if (s.updatedByName() != null) {
      map.put("updated_by_name", s.updatedByName());
    }
    map.put("created_at", DateTimeUtils.format(s.createdAt()));
    map.put("updated_at", DateTimeUtils.format(s.updatedAt()));
    return map;
  }

  static Map<String, Object> channelSkillMap(ChannelSkill cs) {
    var map = skillMap(cs.skill());
    map.put("attached_by", cs.attachedBy());
    map.put("attached_at", DateTimeUtils.format(cs.attachedAt()));
    return map;
  }

  static Map<String, Object> integrationMap(Integration i) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", i.id());
    map.put("slug", i.slug());
    map.put("name", i.name());
    map.put("kind", i.kind().wire());
    map.put("enabled", i.enabled());
    map.put("transport", i.transport());
    map.put("secret_keys", i.secretKeys());
    map.put("tool_policies", policyMapWire(i.toolPolicies()));
    map.put("auto_attach", i.autoAttach());
    map.put("created_by", i.createdBy());
    map.put("updated_by", i.updatedBy());
    map.put("created_at", DateTimeUtils.format(i.createdAt()));
    map.put("updated_at", DateTimeUtils.format(i.updatedAt()));
    return map;
  }

  static Map<String, Object> channelIntegrationMap(ChannelIntegration ci) {
    var map = integrationMap(ci.integration());
    map.put("tool_policies_override", policyMapWire(ci.toolPoliciesOverride()));
    map.put("attached_by", ci.attachedBy());
    map.put("attached_at", DateTimeUtils.format(ci.attachedAt()));
    return map;
  }

  private static Map<String, String> policyMapWire(Map<String, ToolPolicy> policies) {
    var wire = new LinkedHashMap<String, String>();
    policies.forEach((k, v) -> wire.put(k, v.wire()));
    return wire;
  }

  private static IntegrationKind parseKind(String raw) {
    return IntegrationKind.of(raw)
        .orElseThrow(
            () -> new IllegalArgumentException("kind must be \"mcp_stdio\" or \"mcp_http\"."));
  }

  private static boolean optionalBool(Map<String, Object> body, String field, boolean fallback) {
    var parsed = nullableBool(body, field);
    return parsed != null ? parsed : fallback;
  }

  private static Boolean nullableBool(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw == null) {
      return null;
    }
    if (!(raw instanceof Boolean value)) {
      throw new IllegalArgumentException(field + " must be true or false.");
    }
    return value;
  }

  @SuppressWarnings("unchecked")
  private static Map<String, Object> requireObjectMap(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (!(raw instanceof Map<?, ?> map)) {
      throw new IllegalArgumentException(field + " must be a JSON object.");
    }
    return (Map<String, Object>) map;
  }

  private static Map<String, String> optionalStringMap(Map<String, Object> body, String field) {
    var raw = body.get(field);
    if (raw == null) {
      return Map.of();
    }
    if (!(raw instanceof Map<?, ?> map)) {
      throw new IllegalArgumentException(field + " must be a map of strings.");
    }
    var out = new LinkedHashMap<String, String>();
    map.forEach(
        (k, v) -> {
          if (!(k instanceof String key) || !(v instanceof String val)) {
            throw new IllegalArgumentException(field + " must map strings to strings.");
          }
          out.put(key, val);
        });
    return Map.copyOf(out);
  }
}
