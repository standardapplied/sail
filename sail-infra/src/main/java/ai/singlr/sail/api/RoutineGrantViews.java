/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.WireSchema;
import ai.singlr.sail.routine.RoutineGrantStore;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** JSON request parsing and wire serialization for {@code /v1/routines/{id}/grants}. */
final class RoutineGrantViews {

  private static final Set<String> CREATE_FIELDS = Set.of("channel_id", "action");

  record CreateGrantSpec(String channelId, String action) {}

  private RoutineGrantViews() {}

  static CreateGrantSpec parseCreate(Map<String, Object> body) {
    MessagingRequest.rejectUnknown(body, CREATE_FIELDS);
    return new CreateGrantSpec(
        MessagingRequest.requireString(body, "channel_id"),
        MessagingRequest.requireString(body, "action"));
  }

  static ApiResponse listResponse(List<RoutineGrantStore.Grant> grants) {
    var body = new LinkedHashMap<String, Object>();
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    body.put("grants", grants.stream().map(RoutineGrantViews::grantMap).toList());
    return ApiResponse.ok(body);
  }

  static ApiResponse createdResponse(RoutineGrantStore.CreatedGrant created) {
    var body = grantMap(created.grant());
    body.put(WireSchema.FIELD, WireSchema.VERSION);
    return created.created() ? ApiResponse.created(body) : ApiResponse.ok(body);
  }

  private static Map<String, Object> grantMap(RoutineGrantStore.Grant grant) {
    var map = new LinkedHashMap<String, Object>();
    map.put("id", grant.id());
    map.put("routine_id", grant.routineId());
    map.put("channel_id", grant.channelId());
    map.put("channel_name", grant.channelName());
    map.put("action", grant.action());
    map.put("granted_by", grant.grantedBy());
    map.put("created_at", DateTimeUtils.format(grant.createdAt()));
    return map;
  }
}
