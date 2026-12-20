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

/** Outlook Mail Graph v1.0 operations for {@link Microsoft365Provider}. */
final class Ms365MailOps {

  static final String GRAPH_API = "https://graph.microsoft.com/v1.0";
  static final int MAX_RECIPIENTS = 50;

  private Ms365MailOps() {}

  static void validateSearch(Map<String, Object> args) {
    ConnectorArgs.optionalSingleLine(args, "query", 512);
    ConnectorArgs.optionalInt(args, "limit", 1, 20, 10);
  }

  static void validateRead(Map<String, Object> args) {
    ConnectorArgs.requireId(args, "message_id");
  }

  static void validateCompose(Map<String, Object> args) {
    ConnectorEmailArgs.requireEmailList(args, "to", MAX_RECIPIENTS);
    ConnectorEmailArgs.optionalEmailList(args, "cc", MAX_RECIPIENTS);
    ConnectorEmailArgs.optionalEmailList(args, "bcc", MAX_RECIPIENTS);
    ConnectorArgs.requireSingleLine(args, "subject", 512);
    ConnectorArgs.requireString(args, "body", ConnectorArgs.MAX_TEXT_BODY);
  }

  static Map<String, Object> search(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var query = ConnectorArgs.optionalSingleLine(args, "query", 512);
    var limit = ConnectorArgs.optionalInt(args, "limit", 1, 20, 10);
    var select = "id,conversationId,subject,from,toRecipients,receivedDateTime,bodyPreview,isRead";
    var url = new StringBuilder(GRAPH_API).append("/me/messages?$top=").append(limit);
    url.append("&$select=").append(select);
    var safeQuery = query == null ? "" : query.replace("\"", " ").trim();
    if (!safeQuery.isEmpty()) {
      url.append("&$search=").append(ConnectorArgs.encodeQuery("\"" + safeQuery + "\""));
    } else {
      url.append("&$orderby=").append(ConnectorArgs.encodeQuery("receivedDateTime desc"));
    }
    var res = api.jsonCall(connector, "GET", URI.create(url.toString()), Map.of(), null);
    var messages = new ArrayList<Map<String, Object>>();
    if (res.get("value") instanceof List<?> rawMessages) {
      for (var item : rawMessages) {
        if (item instanceof Map<?, ?> m) {
          messages.add(mapMailSummary(m));
        }
      }
    }
    return Map.of("messages", messages);
  }

  static Map<String, Object> read(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var msgId = ConnectorArgs.requireId(args, "message_id");
    var select =
        "id,conversationId,subject,from,toRecipients,ccRecipients,receivedDateTime,bodyPreview,body";
    var url =
        GRAPH_API + "/me/messages/" + ConnectorArgs.encodePathSegment(msgId) + "?$select=" + select;
    var msg =
        api.jsonCall(
            connector,
            "GET",
            URI.create(url),
            Map.of("Prefer", "outlook.body-content-type=\"text\""),
            null);
    var out = mapMailSummary(msg);
    var cc = extractRecipients(msg.get("ccRecipients"));
    if (!cc.isEmpty()) {
      out.put("cc", cc);
    }
    if (msg.get("body") instanceof Map<?, ?> body && body.get("content") instanceof String text) {
      out.put("body_text", text);
    }
    return out;
  }

  static Map<String, Object> draft(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var payload = buildGraphMessage(args);
    var created =
        api.jsonCall(connector, "POST", URI.create(GRAPH_API + "/me/messages"), Map.of(), payload);
    var out = new LinkedHashMap<String, Object>();
    putIfPresent(out, "id", created.get("id"));
    putIfPresent(out, "conversation_id", created.get("conversationId"));
    putIfPresent(out, "subject", created.get("subject"));
    putIfPresent(out, "web_link", created.get("webLink"));
    return out;
  }

  static Map<String, Object> send(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var to = ConnectorEmailArgs.requireEmailList(args, "to", MAX_RECIPIENTS);
    var subject = ConnectorArgs.requireSingleLine(args, "subject", 512);
    var payload = Map.of("message", buildGraphMessage(args), "saveToSentItems", true);
    api.jsonCall(connector, "POST", URI.create(GRAPH_API + "/me/sendMail"), Map.of(), payload);
    return Map.of("sent", true, "to", to, "subject", subject);
  }

  static List<String> extractRecipients(Object raw) {
    var out = new ArrayList<String>();
    if (raw instanceof List<?> list) {
      for (var item : list) {
        var addr = extractEmailAddress(item);
        if (addr != null) {
          out.add(addr);
        }
      }
    }
    return out;
  }

  static void putIfPresent(Map<String, Object> map, String key, Object val) {
    if (val != null) {
      map.put(key, val);
    }
  }

  private static Map<String, Object> buildGraphMessage(Map<String, Object> args) {
    var to = ConnectorEmailArgs.requireEmailList(args, "to", MAX_RECIPIENTS);
    var cc = ConnectorEmailArgs.optionalEmailList(args, "cc", MAX_RECIPIENTS);
    var bcc = ConnectorEmailArgs.optionalEmailList(args, "bcc", MAX_RECIPIENTS);
    var subject = ConnectorArgs.requireSingleLine(args, "subject", 512);
    var body = ConnectorArgs.requireString(args, "body", ConnectorArgs.MAX_TEXT_BODY);
    var msg = new LinkedHashMap<String, Object>();
    msg.put("subject", subject);
    msg.put("body", Map.of("contentType", "Text", "content", body));
    msg.put("toRecipients", toGraphRecipients(to));
    if (!cc.isEmpty()) {
      msg.put("ccRecipients", toGraphRecipients(cc));
    }
    if (!bcc.isEmpty()) {
      msg.put("bccRecipients", toGraphRecipients(bcc));
    }
    return msg;
  }

  private static List<Map<String, Object>> toGraphRecipients(List<String> emails) {
    return emails.stream()
        .<Map<String, Object>>map(e -> Map.of("emailAddress", Map.of("address", e)))
        .toList();
  }

  private static Map<String, Object> mapMailSummary(Map<?, ?> m) {
    var out = new LinkedHashMap<String, Object>();
    putIfPresent(out, "id", m.get("id"));
    putIfPresent(out, "conversation_id", m.get("conversationId"));
    putIfPresent(out, "subject", m.get("subject"));
    putIfPresent(out, "from", extractEmailAddress(m.get("from")));
    var to = extractRecipients(m.get("toRecipients"));
    if (!to.isEmpty()) {
      out.put("to", to);
    }
    putIfPresent(out, "received_at", m.get("receivedDateTime"));
    putIfPresent(out, "preview", m.get("bodyPreview"));
    putIfPresent(out, "is_read", m.get("isRead"));
    return out;
  }

  private static String extractEmailAddress(Object raw) {
    if (raw instanceof Map<?, ?> m
        && m.get("emailAddress") instanceof Map<?, ?> ea
        && ea.get("address") instanceof String addr) {
      return addr;
    }
    return null;
  }
}
