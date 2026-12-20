/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import java.net.URI;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Outlook Calendar Graph v1.0 operations for {@link Microsoft365Provider}. */
final class Ms365CalendarOps {

  private Ms365CalendarOps() {}

  static void validateList(Map<String, Object> args) {
    ConnectorArgs.optionalIsoTimestamp(args, "time_min");
    ConnectorArgs.optionalIsoTimestamp(args, "time_max");
    ConnectorArgs.optionalInt(args, "limit", 1, 50, 20);
  }

  static void validateCreate(Map<String, Object> args) {
    ConnectorArgs.requireSingleLine(args, "summary", 256);
    var start = ConnectorArgs.requireIsoTimestamp(args, "start");
    var end = ConnectorArgs.requireIsoTimestamp(args, "end");
    if (!java.time.Instant.parse(end).isAfter(java.time.Instant.parse(start))) {
      throw new IllegalArgumentException("Calendar event 'end' must be after 'start'.");
    }
    ConnectorArgs.optionalString(args, "description", 8_000);
    ConnectorArgs.optionalSingleLine(args, "location", 512);
    ConnectorEmailArgs.optionalEmailList(args, "attendees", Ms365MailOps.MAX_RECIPIENTS);
  }

  static Map<String, Object> list(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var timeMin = ConnectorArgs.optionalIsoTimestamp(args, "time_min");
    var timeMax = ConnectorArgs.optionalIsoTimestamp(args, "time_max");
    var limit = ConnectorArgs.optionalInt(args, "limit", 1, 50, 20);
    var select = "id,subject,start,end,location,webLink,attendees,isCancelled";
    String url;
    if (timeMin != null && timeMax != null) {
      url =
          Ms365MailOps.GRAPH_API
              + "/me/calendarView?startDateTime="
              + ConnectorArgs.encodeQuery(timeMin)
              + "&endDateTime="
              + ConnectorArgs.encodeQuery(timeMax)
              + "&$top="
              + limit
              + "&$orderby="
              + ConnectorArgs.encodeQuery("start/dateTime")
              + "&$select="
              + select;
    } else {
      var sb = new StringBuilder(Ms365MailOps.GRAPH_API).append("/me/events?$top=").append(limit);
      sb.append("&$select=").append(select);
      if (timeMin != null) {
        sb.append("&$filter=")
            .append(ConnectorArgs.encodeQuery("start/dateTime ge '" + stripZ(timeMin) + "'"));
      } else if (timeMax != null) {
        sb.append("&$filter=")
            .append(ConnectorArgs.encodeQuery("end/dateTime le '" + stripZ(timeMax) + "'"));
      }
      sb.append("&$orderby=").append(ConnectorArgs.encodeQuery("start/dateTime desc"));
      url = sb.toString();
    }
    var res =
        api.jsonCall(
            connector, "GET", URI.create(url), Map.of("Prefer", "outlook.timezone=\"UTC\""), null);
    var events = new ArrayList<Map<String, Object>>();
    if (res.get("value") instanceof List<?> rawEvents) {
      for (var item : rawEvents) {
        if (item instanceof Map<?, ?> ev) {
          events.add(mapEvent(ev));
        }
      }
    }
    return Map.of("events", events);
  }

  static Map<String, Object> create(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var summary = ConnectorArgs.requireSingleLine(args, "summary", 256);
    var start = ConnectorArgs.requireIsoTimestamp(args, "start");
    var end = ConnectorArgs.requireIsoTimestamp(args, "end");
    var description = ConnectorArgs.optionalString(args, "description", 8_000);
    var location = ConnectorArgs.optionalSingleLine(args, "location", 512);
    var attendees =
        ConnectorEmailArgs.optionalEmailList(args, "attendees", Ms365MailOps.MAX_RECIPIENTS);

    var payload = new LinkedHashMap<String, Object>();
    payload.put("subject", summary);
    payload.put("start", Map.of("dateTime", stripZ(start), "timeZone", "UTC"));
    payload.put("end", Map.of("dateTime", stripZ(end), "timeZone", "UTC"));
    if (description != null) {
      payload.put("body", Map.of("contentType", "Text", "content", description));
    }
    if (location != null) {
      payload.put("location", Map.of("displayName", location));
    }
    if (!attendees.isEmpty()) {
      payload.put(
          "attendees",
          attendees.stream()
              .map(e -> Map.of("emailAddress", Map.of("address", e), "type", "required"))
              .toList());
    }
    var created =
        api.jsonCall(
            connector,
            "POST",
            URI.create(Ms365MailOps.GRAPH_API + "/me/events"),
            Map.of(),
            payload);
    return mapEvent(created);
  }

  private static Map<String, Object> mapEvent(Map<?, ?> ev) {
    var out = new LinkedHashMap<String, Object>();
    Ms365MailOps.putIfPresent(out, "id", ev.get("id"));
    Ms365MailOps.putIfPresent(out, "subject", ev.get("subject"));
    Ms365MailOps.putIfPresent(out, "start", extractGraphTime(ev.get("start")));
    Ms365MailOps.putIfPresent(out, "end", extractGraphTime(ev.get("end")));
    if (ev.get("location") instanceof Map<?, ?> loc) {
      Ms365MailOps.putIfPresent(out, "location", loc.get("displayName"));
    }
    Ms365MailOps.putIfPresent(out, "web_link", ev.get("webLink"));
    Ms365MailOps.putIfPresent(out, "is_cancelled", ev.get("isCancelled"));
    var attendees = Ms365MailOps.extractRecipients(ev.get("attendees"));
    if (!attendees.isEmpty()) {
      out.put("attendees", attendees);
    }
    return out;
  }

  private static Object extractGraphTime(Object raw) {
    if (raw instanceof Map<?, ?> m && m.get("dateTime") instanceof String dt) {
      var tz = m.get("timeZone") instanceof String z ? z : "";
      if ("UTC".equalsIgnoreCase(tz) && !dt.endsWith("Z")) {
        return dt + "Z";
      }
      return dt;
    }
    return null;
  }

  private static String stripZ(String isoUtc) {
    return isoUtc.endsWith("Z") ? isoUtc.substring(0, isoUtc.length() - 1) : isoUtc;
  }
}
