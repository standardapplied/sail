/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.capability.CapabilityTypes.SkillScope;
import ai.singlr.sail.capability.CapabilityTypes.SkillVersion;
import ai.singlr.sail.capability.SkillRegistryStore;
import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.WireSchema;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.MessagingNotFoundException;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * Endpoint handlers for company ({@code /v1/skills*}) and personal ({@code /v1/me/skills*}) skill
 * CRUD, version history, and rollback, delegated from {@link CapabilitiesRouter}.
 */
final class SkillsEndpoints {

  private final FdeStore fdes;
  private final SkillRegistryStore skills;

  SkillsEndpoints(FdeStore fdes, SkillRegistryStore skills) {
    this.fdes = fdes;
    this.skills = skills;
  }

  ApiResponse list(HttpExchange exchange, boolean personal) {
    var personId = MessagingEndpoints.personId(fdes);
    var positioned = personal ? skills.listPersonalPositioned(personId) : skills.listPositioned();
    return MessagingViews.at(
        CapabilitiesViews.skillsResponse(positioned.value()), positioned.seq());
  }

  ApiResponse get(HttpExchange exchange, Map<String, String> params, boolean personal) {
    var personId = MessagingEndpoints.personId(fdes);
    var found =
        (personal
                ? skills.findPersonalPositioned(personId, params.get("id"))
                : skills.findPositioned(params.get("id")))
            .orElseThrow(MessagingNotFoundException::skill);
    return MessagingViews.at(CapabilitiesViews.skillResponse(200, found.value()), found.seq());
  }

  ApiResponse create(HttpExchange exchange, boolean personal) throws IOException {
    var spec = CapabilitiesViews.parseCreateSkill(JsonBody.readMap(exchange));
    var created =
        personal
            ? skills.createPersonalPositioned(MessagingEndpoints.personId(fdes), spec)
            : skills.createPositioned(Actor.current().handle(), spec);
    return MessagingViews.at(CapabilitiesViews.skillResponse(201, created.value()), created.seq());
  }

  ApiResponse update(HttpExchange exchange, Map<String, String> params, boolean personal)
      throws IOException {
    var spec = CapabilitiesViews.parseUpdateSkill(JsonBody.readMap(exchange));
    var updated =
        personal
            ? skills.updatePersonalPositioned(
                MessagingEndpoints.personId(fdes), params.get("id"), spec)
            : skills.updatePositioned(Actor.current().handle(), params.get("id"), spec);
    return MessagingViews.at(CapabilitiesViews.skillResponse(200, updated.value()), updated.seq());
  }

  ApiResponse delete(HttpExchange exchange, Map<String, String> params, boolean personal) {
    var seq =
        personal
            ? skills.deletePersonalPositioned(MessagingEndpoints.personId(fdes), params.get("id"))
            : skills.deletePositioned(params.get("id"));
    return MessagingViews.at(ApiResponse.noContent(), seq);
  }

  ApiResponse versions(HttpExchange exchange, Map<String, String> params, boolean personal) {
    var personId = MessagingEndpoints.personId(fdes);
    var positioned =
        skills.listVersionsPositioned(
            personal ? SkillScope.PERSON : SkillScope.COMPANY,
            personal ? personId : null,
            params.get("id"));
    return MessagingViews.at(skillVersionsResponse(positioned.value()), positioned.seq());
  }

  ApiResponse rollback(HttpExchange exchange, Map<String, String> params, boolean personal) {
    var version = parseVersionParam(params.get("version"));
    var personId = personal ? MessagingEndpoints.personId(fdes) : null;
    var actorId = personal ? personId : Actor.current().handle();
    var rolled =
        skills.rollbackPositioned(
            actorId,
            personal ? SkillScope.PERSON : SkillScope.COMPANY,
            personId,
            params.get("id"),
            version);
    return MessagingViews.at(CapabilitiesViews.skillResponse(200, rolled.value()), rolled.seq());
  }

  private static ApiResponse skillVersionsResponse(List<SkillVersion> versions) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("versions", versions.stream().map(SkillsEndpoints::skillVersionMap).toList());
    return ApiResponse.ok(body);
  }

  private static Map<String, Object> skillVersionMap(SkillVersion v) {
    var map = new LinkedHashMap<String, Object>();
    map.put("skill_id", v.skillId());
    map.put("version", v.version());
    map.put("name", v.name());
    map.put("description", v.description());
    map.put("content_md", v.contentMd());
    map.put("content_sha256", v.contentSha256());
    map.put("created_by", v.createdBy());
    map.put("created_at", DateTimeUtils.format(v.createdAt()));
    return map;
  }

  private static int parseVersionParam(String raw) {
    try {
      var parsed = Integer.parseInt(raw);
      if (parsed < 1) {
        throw new IllegalArgumentException("Skill version must be a positive integer.");
      }
      return parsed;
    } catch (NumberFormatException bad) {
      throw new IllegalArgumentException("Skill version must be a positive integer.");
    }
  }
}
