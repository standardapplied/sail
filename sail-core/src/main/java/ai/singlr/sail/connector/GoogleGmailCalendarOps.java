/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/** Gmail v1 and Google Calendar v3 operations for {@link GoogleWorkspaceProvider}. */
final class GoogleGmailCalendarOps {

  private static final String GMAIL_API = "https://gmail.googleapis.com/gmail/v1/users/me";
  private static final String CALENDAR_API = "https://www.googleapis.com/calendar/v3/calendars";
  private static final int MAX_RECIPIENTS = 50;

  private GoogleGmailCalendarOps() {}

  static void validateGmailSearch(Map<String, Object> args) {
    ConnectorArgs.optionalSingleLine(args, "query", 512);
    ConnectorArgs.optionalInt(args, "limit", 1, 20, 10);
  }

  static void validateGmailRead(Map<String, Object> args) {
    ConnectorArgs.requireId(args, "message_id");
  }

  static void validateGmailCompose(Map<String, Object> args) {
    ConnectorEmailArgs.requireEmailList(args, "to", MAX_RECIPIENTS);
    ConnectorEmailArgs.optionalEmailList(args, "cc", MAX_RECIPIENTS);
    ConnectorEmailArgs.optionalEmailList(args, "bcc", MAX_RECIPIENTS);
    ConnectorArgs.requireSingleLine(args, "subject", 512);
    ConnectorArgs.requireString(args, "body", ConnectorArgs.MAX_TEXT_BODY);
    ConnectorArgs.optionalId(args, "thread_id", null);
  }

  static void validateCalendarList(Map<String, Object> args) {
    ConnectorArgs.optionalId(args, "calendar_id", "primary");
    ConnectorArgs.optionalIsoTimestamp(args, "time_min");
    ConnectorArgs.optionalIsoTimestamp(args, "time_max");
    ConnectorArgs.optionalSingleLine(args, "query", 256);
    ConnectorArgs.optionalInt(args, "limit", 1, 50, 20);
  }

  static void validateCalendarCreate(Map<String, Object> args) {
    ConnectorArgs.optionalId(args, "calendar_id", "primary");
    ConnectorArgs.requireSingleLine(args, "summary", 256);
    var start = ConnectorArgs.requireIsoTimestamp(args, "start");
    var end = ConnectorArgs.requireIsoTimestamp(args, "end");
    if (!java.time.Instant.parse(end).isAfter(java.time.Instant.parse(start))) {
      throw new IllegalArgumentException("Calendar event 'end' must be after 'start'.");
    }
    ConnectorArgs.optionalString(args, "description", 8_000);
    ConnectorArgs.optionalSingleLine(args, "location", 512);
    ConnectorEmailArgs.optionalEmailList(args, "attendees", MAX_RECIPIENTS);
  }

  static Map<String, Object> gmailSearch(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var query = ConnectorArgs.optionalSingleLine(args, "query", 512);
    var limit = ConnectorArgs.optionalInt(args, "limit", 1, 20, 10);
    var url = new StringBuilder(GMAIL_API).append("/messages?maxResults=").append(limit);
    if (query != null) {
      url.append("&q=").append(ConnectorArgs.encodeQuery(query));
    }
    var listRes = api.jsonCall(connector, "GET", URI.create(url.toString()), Map.of(), null);
    var ids = new ArrayList<String>();
    if (listRes.get("messages") instanceof List<?> rawMessages) {
      for (var item : rawMessages) {
        if (ids.size() >= limit || !(item instanceof Map<?, ?> stub) || stub.get("id") == null) {
          continue;
        }
        ids.add(ConnectorArgs.validateId("message_id", String.valueOf(stub.get("id"))));
      }
    }
    return Map.of("messages", fetchGmailMetadataBounded(api, connector, ids));
  }

  private static List<Map<String, Object>> fetchGmailMetadataBounded(
      OAuthApiClient api, ConnectorRecord connector, List<String> ids) {
    if (ids.isEmpty()) {
      return List.of();
    }
    var deadlineNanos = OAuthApiSupport.currentDeadlineNanos();
    var tokenSink = OAuthApiSupport.currentTokenSink();
    var slots = new java.util.concurrent.Semaphore(4);
    @SuppressWarnings("unchecked")
    Map<String, Object>[] results = new Map[ids.size()];
    var failure = new java.util.concurrent.atomic.AtomicReference<RuntimeException>();
    var threads = new ArrayList<Thread>(ids.size());
    for (var idx = 0; idx < ids.size(); idx++) {
      final var i = idx;
      final var id = ids.get(i);
      threads.add(
          Thread.ofVirtual()
              .start(
                  () -> {
                    try {
                      slots.acquire();
                      OAuthApiSupport.attachInheritedContext(deadlineNanos, tokenSink);
                      var metaUrl =
                          GMAIL_API
                              + "/messages/"
                              + ConnectorArgs.encodePathSegment(id)
                              + "?format=metadata&metadataHeaders=From&metadataHeaders=To"
                              + "&metadataHeaders=Subject&metadataHeaders=Date";
                      var msg = api.jsonCall(connector, "GET", URI.create(metaUrl), Map.of(), null);
                      results[i] = mapMessageSummary(msg, id);
                    } catch (InterruptedException interrupted) {
                      Thread.currentThread().interrupt();
                      failure.compareAndSet(
                          null, new IllegalStateException("Gmail search interrupted."));
                    } catch (RuntimeException ex) {
                      failure.compareAndSet(null, ex);
                    } finally {
                      OAuthApiSupport.endCallContext();
                      slots.release();
                    }
                  }));
    }
    for (var t : threads) {
      try {
        t.join();
      } catch (InterruptedException interrupted) {
        Thread.currentThread().interrupt();
        throw new IllegalStateException("Gmail search interrupted.", interrupted);
      }
    }
    if (failure.get() != null) {
      throw failure.get();
    }
    return List.of(results);
  }

  static Map<String, Object> gmailRead(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var msgId = ConnectorArgs.requireId(args, "message_id");
    var url = GMAIL_API + "/messages/" + ConnectorArgs.encodePathSegment(msgId) + "?format=full";
    var msg = api.jsonCall(connector, "GET", URI.create(url), Map.of(), null);
    var headers = extractHeaders(msg.get("payload"));
    var out = new LinkedHashMap<String, Object>();
    out.put("id", msg.getOrDefault("id", msgId));
    putIfPresent(out, "thread_id", msg.get("threadId"));
    putIfPresent(out, "from", headers.get("from"));
    putIfPresent(out, "to", headers.get("to"));
    putIfPresent(out, "cc", headers.get("cc"));
    putIfPresent(out, "subject", headers.get("subject"));
    putIfPresent(out, "date", headers.get("date"));
    putIfPresent(out, "snippet", msg.get("snippet"));
    if (msg.get("labelIds") instanceof List<?> labels) {
      out.put("label_ids", labels);
    }
    out.put("body_text", extractMimeText(msg.get("payload")));
    return out;
  }

  static Map<String, Object> gmailDraft(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var messagePayload = buildGmailMessagePayload(args);
    var res =
        api.jsonCall(
            connector,
            "POST",
            URI.create(GMAIL_API + "/drafts"),
            Map.of(),
            Map.of("message", messagePayload));
    var out = new LinkedHashMap<String, Object>();
    putIfPresent(out, "draft_id", res.get("id"));
    if (res.get("message") instanceof Map<?, ?> m) {
      putIfPresent(out, "message_id", m.get("id"));
      putIfPresent(out, "thread_id", m.get("threadId"));
    }
    return out;
  }

  static Map<String, Object> gmailSend(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var messagePayload = buildGmailMessagePayload(args);
    var res =
        api.jsonCall(
            connector, "POST", URI.create(GMAIL_API + "/messages/send"), Map.of(), messagePayload);
    var out = new LinkedHashMap<String, Object>();
    putIfPresent(out, "message_id", res.get("id"));
    putIfPresent(out, "thread_id", res.get("threadId"));
    if (res.get("labelIds") instanceof List<?> labels) {
      out.put("label_ids", labels);
    }
    out.put("sent", true);
    return out;
  }

  static Map<String, Object> calendarList(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var calendarId = ConnectorArgs.optionalId(args, "calendar_id", "primary");
    var timeMin = ConnectorArgs.optionalIsoTimestamp(args, "time_min");
    var timeMax = ConnectorArgs.optionalIsoTimestamp(args, "time_max");
    var query = ConnectorArgs.optionalSingleLine(args, "query", 256);
    var limit = ConnectorArgs.optionalInt(args, "limit", 1, 50, 20);
    var url =
        new StringBuilder(CALENDAR_API)
            .append('/')
            .append(ConnectorArgs.encodePathSegment(calendarId))
            .append("/events?singleEvents=true&orderBy=startTime&maxResults=")
            .append(limit);
    if (timeMin != null) {
      url.append("&timeMin=").append(ConnectorArgs.encodeQuery(timeMin));
    }
    if (timeMax != null) {
      url.append("&timeMax=").append(ConnectorArgs.encodeQuery(timeMax));
    }
    if (query != null) {
      url.append("&q=").append(ConnectorArgs.encodeQuery(query));
    }
    var res = api.jsonCall(connector, "GET", URI.create(url.toString()), Map.of(), null);
    var events = new ArrayList<Map<String, Object>>();
    if (res.get("items") instanceof List<?> items) {
      for (var item : items) {
        if (item instanceof Map<?, ?> ev) {
          events.add(mapCalendarEvent(ev));
        }
      }
    }
    return Map.of("calendar_id", calendarId, "events", events);
  }

  static Map<String, Object> calendarCreate(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var calendarId = ConnectorArgs.optionalId(args, "calendar_id", "primary");
    var summary = ConnectorArgs.requireSingleLine(args, "summary", 256);
    var start = ConnectorArgs.requireIsoTimestamp(args, "start");
    var end = ConnectorArgs.requireIsoTimestamp(args, "end");
    var description = ConnectorArgs.optionalString(args, "description", 8_000);
    var location = ConnectorArgs.optionalSingleLine(args, "location", 512);
    var attendees = ConnectorEmailArgs.optionalEmailList(args, "attendees", MAX_RECIPIENTS);

    var payload = new LinkedHashMap<String, Object>();
    payload.put("summary", summary);
    payload.put("start", Map.of("dateTime", start));
    payload.put("end", Map.of("dateTime", end));
    if (description != null) {
      payload.put("description", description);
    }
    if (location != null) {
      payload.put("location", location);
    }
    if (!attendees.isEmpty()) {
      payload.put("attendees", attendees.stream().map(e -> Map.of("email", e)).toList());
    }
    var url = CALENDAR_API + "/" + ConnectorArgs.encodePathSegment(calendarId) + "/events";
    var created = api.jsonCall(connector, "POST", URI.create(url), Map.of(), payload);
    return mapCalendarEvent(created);
  }

  private static Map<String, Object> buildGmailMessagePayload(Map<String, Object> args) {
    var to = ConnectorEmailArgs.requireEmailList(args, "to", MAX_RECIPIENTS);
    var cc = ConnectorEmailArgs.optionalEmailList(args, "cc", MAX_RECIPIENTS);
    var bcc = ConnectorEmailArgs.optionalEmailList(args, "bcc", MAX_RECIPIENTS);
    var subject = ConnectorArgs.requireSingleLine(args, "subject", 512);
    var body = ConnectorArgs.requireString(args, "body", ConnectorArgs.MAX_TEXT_BODY);
    var threadId = ConnectorArgs.optionalId(args, "thread_id", null);
    var raw = ConnectorEmailArgs.buildRfc2822Base64Url(to, cc, bcc, subject, body);
    var msg = new LinkedHashMap<String, Object>();
    msg.put("raw", raw);
    if (threadId != null) {
      msg.put("threadId", threadId);
    }
    return msg;
  }

  private static Map<String, Object> mapMessageSummary(Map<String, Object> msg, String id) {
    var headers = extractHeaders(msg.get("payload"));
    var out = new LinkedHashMap<String, Object>();
    out.put("id", msg.getOrDefault("id", id));
    putIfPresent(out, "thread_id", msg.get("threadId"));
    putIfPresent(out, "from", headers.get("from"));
    putIfPresent(out, "to", headers.get("to"));
    putIfPresent(out, "subject", headers.get("subject"));
    putIfPresent(out, "date", headers.get("date"));
    putIfPresent(out, "snippet", msg.get("snippet"));
    return out;
  }

  private static Map<String, String> extractHeaders(Object payloadObj) {
    var out = new LinkedHashMap<String, String>();
    if (!(payloadObj instanceof Map<?, ?> payload)
        || !(payload.get("headers") instanceof List<?> headers)) {
      return out;
    }
    for (var hObj : headers) {
      if (hObj instanceof Map<?, ?> h
          && h.get("name") instanceof String name
          && h.get("value") instanceof String val) {
        out.put(name.toLowerCase(Locale.ROOT), val);
      }
    }
    return out;
  }

  private static String extractMimeText(Object payloadObj) {
    var plain = new StringBuilder();
    var html = new StringBuilder();
    collectMimeText(payloadObj, plain, html);
    if (!plain.isEmpty()) {
      return plain.toString();
    }
    return html.toString().replaceAll("<[^>]+>", " ").replaceAll("\\s+", " ").trim();
  }

  private static void collectMimeText(Object partObj, StringBuilder plain, StringBuilder html) {
    if (!(partObj instanceof Map<?, ?> part)) {
      return;
    }
    var mime = part.get("mimeType") instanceof String m ? m.toLowerCase(Locale.ROOT) : "";
    if (part.get("body") instanceof Map<?, ?> body && body.get("data") instanceof String data) {
      var decoded = decodeBase64Url(data);
      if ("text/plain".equals(mime)) {
        plain.append(decoded);
      } else if ("text/html".equals(mime)) {
        html.append(decoded);
      }
    }
    if (part.get("parts") instanceof List<?> children) {
      for (var child : children) {
        collectMimeText(child, plain, html);
      }
    }
  }

  private static String decodeBase64Url(String raw) {
    try {
      return new String(Base64.getUrlDecoder().decode(raw), StandardCharsets.UTF_8);
    } catch (IllegalArgumentException ignored) {
      return "";
    }
  }

  private static Map<String, Object> mapCalendarEvent(Map<?, ?> ev) {
    var out = new LinkedHashMap<String, Object>();
    putIfPresent(out, "id", ev.get("id"));
    putIfPresent(out, "summary", ev.get("summary"));
    putIfPresent(out, "status", ev.get("status"));
    putIfPresent(out, "start", extractEventTime(ev.get("start")));
    putIfPresent(out, "end", extractEventTime(ev.get("end")));
    putIfPresent(out, "location", ev.get("location"));
    putIfPresent(out, "html_link", ev.get("htmlLink"));
    if (ev.get("attendees") instanceof List<?> rawAttendees) {
      var emails = new ArrayList<String>();
      for (var a : rawAttendees) {
        if (a instanceof Map<?, ?> am && am.get("email") instanceof String e) {
          emails.add(e);
        }
      }
      if (!emails.isEmpty()) {
        out.put("attendees", emails);
      }
    }
    return out;
  }

  private static Object extractEventTime(Object raw) {
    if (raw instanceof Map<?, ?> m) {
      return m.get("dateTime") != null ? m.get("dateTime") : m.get("date");
    }
    return null;
  }

  private static void putIfPresent(Map<String, Object> map, String key, Object val) {
    if (val != null) {
      map.put(key, val);
    }
  }
}
