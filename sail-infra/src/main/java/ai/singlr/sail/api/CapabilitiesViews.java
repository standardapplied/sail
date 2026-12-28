/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.capability.CapabilityTypes.ChannelSkill;
import ai.singlr.sail.capability.CapabilityTypes.CreateSkill;
import ai.singlr.sail.capability.CapabilityTypes.Skill;
import ai.singlr.sail.capability.CapabilityTypes.SkillScope;
import ai.singlr.sail.capability.CapabilityTypes.UpdateSkill;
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

  static ApiResponse emptyIntegrationsResponse() {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("integrations", List.of());
    return ApiResponse.ok(body);
  }

  static Map<String, Object> skillMap(Skill s) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", s.id());
    map.put("slug", s.slug());
    map.put("name", s.name());
    map.put("description", s.description());
    if (s.scope() == SkillScope.PERSON) {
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
}
