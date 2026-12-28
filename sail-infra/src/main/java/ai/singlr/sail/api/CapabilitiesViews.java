/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.capability.CapabilityTypes.AttachResult;
import ai.singlr.sail.capability.CapabilityTypes.AttachedChannel;
import ai.singlr.sail.capability.CapabilityTypes.AttachedChannelRef;
import ai.singlr.sail.capability.CapabilityTypes.ChannelSkill;
import ai.singlr.sail.capability.CapabilityTypes.CreateSkill;
import ai.singlr.sail.capability.CapabilityTypes.Skill;
import ai.singlr.sail.capability.CapabilityTypes.SkillScope;
import ai.singlr.sail.capability.CapabilityTypes.SkillWithChannels;
import ai.singlr.sail.capability.CapabilityTypes.UpdateSkill;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.FieldsRefused;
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
      Set.of(
          "name",
          "description",
          "content_md",
          "auto_attach",
          "expected_version",
          "expected_updated_at");

  private CapabilitiesViews() {}

  static CreateSkill parseCreateSkill(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, CREATE_SKILL_FIELDS);
    return new CreateSkill(
        FieldsRefused.naming("slug", () -> MessagingRequest.requireString(body, "slug")),
        FieldsRefused.naming("name", () -> MessagingRequest.requireString(body, "name")),
        FieldsRefused.naming(
            "description", () -> MessagingRequest.optionalString(body, "description")),
        FieldsRefused.naming(
            "content_md", () -> MessagingRequest.requireString(body, "content_md")),
        FieldsRefused.naming("auto_attach", () -> optionalBool(body, "auto_attach", false)));
  }

  static UpdateSkill parseUpdateSkill(
      Map<String, Object> body, Preconditions.SkillPrecondition precondition) {
    MessagingRequest.rejectUnknown(body, UPDATE_SKILL_FIELDS);
    return new UpdateSkill(
        FieldsRefused.naming("name", () -> MessagingRequest.optionalString(body, "name")),
        FieldsRefused.naming(
            "description", () -> MessagingRequest.optionalString(body, "description")),
        FieldsRefused.naming(
            "content_md", () -> MessagingRequest.optionalString(body, "content_md")),
        FieldsRefused.naming("auto_attach", () -> nullableBool(body, "auto_attach")),
        precondition.expectedVersion(),
        precondition.expectedUpdatedAt());
  }

  static ApiResponse skillsResponse(List<Skill> skills) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("skills", skills.stream().map(CapabilitiesViews::skillMap).toList());
    return ApiResponse.ok(body);
  }

  static ApiResponse skillsWithChannelsResponse(List<SkillWithChannels> skills) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put(
        "skills", skills.stream().map(entry -> skillMap(entry.skill(), entry.channels())).toList());
    return ApiResponse.ok(body);
  }

  static ApiResponse skillResponse(int status, Skill skill) {
    var body = skillMap(skill);
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    return new ApiResponse(status, body);
  }

  static ApiResponse skillWithChannelsResponse(int status, SkillWithChannels entry) {
    var body = skillMap(entry.skill(), entry.channels());
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    return new ApiResponse(status, body);
  }

  static ApiResponse skillChannelsResponse(String skillId, List<AttachedChannel> channels) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("skill_id", skillId);
    body.put(
        "channels",
        channels.stream()
            .map(
                ch -> {
                  var m = new LinkedHashMap<String, Object>();
                  m.put("id", ch.id());
                  m.put("name", ch.name());
                  m.put("attached_by", ch.attachedBy());
                  m.put("attached_at", DateTimeUtils.format(ch.attachedAt()));
                  return (Map<String, Object>) m;
                })
            .toList());
    return ApiResponse.ok(body);
  }

  static ApiResponse channelSkillsResponse(List<ChannelSkill> items) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("skills", items.stream().map(CapabilitiesViews::channelSkillMap).toList());
    return ApiResponse.ok(body);
  }

  static ApiResponse channelSkillResponse(AttachResult attached) {
    var body = channelSkillMap(attached.channelSkill());
    body.put("created", attached.created());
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
    return skillMap(s, null);
  }

  static Map<String, Object> skillMap(Skill s, List<AttachedChannelRef> channels) {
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
    if (channels != null) {
      map.put(
          "channels",
          channels.stream()
              .map(
                  ch -> {
                    var ref = new LinkedHashMap<String, Object>();
                    ref.put("id", ch.id());
                    ref.put("name", ch.name());
                    return (Map<String, Object>) ref;
                  })
              .toList());
    }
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
