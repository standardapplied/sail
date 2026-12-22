/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.push;

import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.store.InboxItem;
import java.nio.charset.StandardCharsets;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * Deterministic APNs payload and header builder shared between live delivery ({@link
 * PushNotificationDispatcher}) and recorded {@code wire-next/} goldens. Carries only the words
 * already shown in an Inbox row or terminal attention banner plus routing IDs ({@code thread_id} /
 * {@code session_id}), unified server {@code badge_count}, and actionable notification category for
 * fixed-option asks, while strictly enforcing APNs' 64-byte {@code apns-collapse-id} and 4,096-byte
 * JSON payload limits.
 */
public final class PushPayloads {

  public static final String PUSH_TYPE_ALERT = "alert";
  public static final String PUSH_TYPE_BACKGROUND = "background";
  public static final int PRIORITY_ALERT = 10;
  public static final int PRIORITY_BACKGROUND = 5;

  public static final String CATEGORY_APPROVAL = "SAIL_APPROVAL";
  public static final String CATEGORY_ASK_CHOICES = "SAIL_ASK_CHOICES";

  private static final Set<String> APPROVAL_OPTIONS = Set.of("allow", "allow_always", "deny");
  private static final Set<String> ASK_CHOICES_OPTIONS = Set.of("allow", "deny");

  static final int MAX_APNS_PAYLOAD_BYTES = 4096;
  private static final int MAX_COLLAPSE_ID_BYTES = 64;
  private static final int MAX_TEXT_CODE_POINTS = 240;

  private PushPayloads() {}

  /**
   * Returns the actionable iOS notification category for {@code options}: {@value
   * #CATEGORY_APPROVAL} exclusively for {@code {allow, allow_always, deny}}, {@value
   * #CATEGORY_ASK_CHOICES} exclusively for {@code {allow, deny}}, and {@code null} for any other
   * option list (such as custom labels) so tapping opens the thread.
   */
  public static String categoryFor(List<String> options) {
    if (options == null || options.isEmpty()) {
      return null;
    }
    var set = new HashSet<String>(options.size());
    for (var option : options) {
      if (option == null || !set.add(option)) {
        return null;
      }
    }
    if (set.equals(APPROVAL_OPTIONS)) {
      return CATEGORY_APPROVAL;
    }
    if (set.equals(ASK_CHOICES_OPTIONS)) {
      return CATEGORY_ASK_CHOICES;
    }
    return null;
  }

  public static String inboxCollapseId(String inboxId) {
    return boundedCollapseId("inbox:" + inboxId);
  }

  /**
   * Deterministic collapse ID for a terminal attention alert, scoped by a 12-hex-char prefix of
   * {@code threadId}'s SHA-256 hash so identical session names across threads never collide.
   */
  public static String terminalCollapseId(String threadId, String sessionName) {
    var threadTag = Secrets.hash(Strings.isBlank(threadId) ? "" : threadId).substring(0, 12);
    var candidate = "term:" + threadTag + ":" + sessionName;
    if (isValidHeaderCollapseId(candidate)) {
      return candidate;
    }
    return "term:" + Secrets.hash(threadId + ":" + sessionName).substring(0, 32);
  }

  /** Builds a visible alert notification for a {@code needs_you} inbox item. */
  public static PushSender.Message inboxAlert(
      String id,
      InboxItem.Kind kind,
      String threadId,
      String channelId,
      String threadTitle,
      String text,
      String messageId,
      List<String> options,
      long badge) {
    var title = fallbackTitle(threadTitle, defaultInboxTitle(kind));
    var body =
        truncate(Strings.isBlank(text) ? defaultInboxTitle(kind) : text, MAX_TEXT_CODE_POINTS);

    var alert = new LinkedHashMap<String, Object>();
    alert.put("title", title);
    alert.put("body", body);

    var aps = new LinkedHashMap<String, Object>();
    aps.put("alert", alert);
    aps.put("badge", Math.max(0L, badge));
    aps.put("sound", "default");
    aps.put("thread-id", threadId);
    aps.put("interruption-level", "active");

    var cleanOptions = options == null ? List.<String>of() : List.copyOf(options);
    var category = categoryFor(cleanOptions);
    if (category != null) {
      aps.put("category", category);
    }

    var sail = new LinkedHashMap<String, Object>();
    sail.put("kind", kind.wire());
    sail.put("inbox_id", id);
    sail.put("thread_id", threadId);
    if (Strings.isNotBlank(channelId)) {
      sail.put("channel_id", channelId);
    }
    if (Strings.isNotBlank(messageId)) {
      sail.put("message", messageId);
    }
    if (!cleanOptions.isEmpty()) {
      sail.put("options", cleanOptions);
    }

    var payload = new LinkedHashMap<String, Object>();
    payload.put("aps", aps);
    payload.put("sail", sail);
    fitWithinApnsLimit(payload, aps, alert, sail);
    return new PushSender.Message(PUSH_TYPE_ALERT, PRIORITY_ALERT, inboxCollapseId(id), payload);
  }

  /** Builds a visible alert notification for a terminal session raising host-side attention. */
  public static PushSender.Message terminalAttention(
      String threadId,
      String threadTitle,
      String sessionName,
      String sessionTitle,
      PtyMessage.Attention attention,
      long badge) {
    var title = firstNonBlank(attention.title(), sessionTitle, threadTitle, "Terminal needs you");
    var body =
        truncate(
            Strings.isNotBlank(attention.body())
                ? attention.body()
                : defaultAttentionBody(attention),
            MAX_TEXT_CODE_POINTS);

    var alert = new LinkedHashMap<String, Object>();
    alert.put("title", truncate(title, MAX_TEXT_CODE_POINTS));
    alert.put("body", body);

    var aps = new LinkedHashMap<String, Object>();
    aps.put("alert", alert);
    aps.put("badge", Math.max(0L, badge));
    aps.put("sound", "default");
    aps.put("thread-id", threadId);
    aps.put("interruption-level", "active");

    var sail = new LinkedHashMap<String, Object>();
    sail.put("kind", "terminal_attention");
    sail.put("thread_id", threadId);
    sail.put("session_id", sessionName);
    sail.put("attention_kind", attention.kind());
    if (Strings.isNotBlank(attention.why())) {
      sail.put("attention_why", attention.why());
    }

    var payload = new LinkedHashMap<String, Object>();
    payload.put("aps", aps);
    payload.put("sail", sail);
    fitWithinApnsLimit(payload, aps, alert, sail);
    return new PushSender.Message(
        PUSH_TYPE_ALERT, PRIORITY_ALERT, terminalCollapseId(threadId, sessionName), payload);
  }

  /**
   * Builds a silent background push that updates the app's unified server {@code badge_count} and
   * tells the iPhone app which delivered notification ({@code collapse_id}) to withdraw.
   */
  public static PushSender.Message withdraw(
      String collapseId, String threadId, String inboxId, String sessionId, long badge) {
    var safeCollapseId = boundedCollapseId(collapseId);
    var aps = new LinkedHashMap<String, Object>();
    aps.put("content-available", 1);
    aps.put("badge", Math.max(0L, badge));

    var sail = new LinkedHashMap<String, Object>();
    sail.put("kind", "withdraw");
    sail.put("collapse_id", safeCollapseId);
    if (Strings.isNotBlank(threadId)) {
      sail.put("thread_id", threadId);
    }
    if (Strings.isNotBlank(inboxId)) {
      sail.put("inbox_id", inboxId);
    }
    if (Strings.isNotBlank(sessionId)) {
      sail.put("session_id", sessionId);
    }

    var payload = new LinkedHashMap<String, Object>();
    payload.put("aps", aps);
    payload.put("sail", sail);
    return new PushSender.Message(
        PUSH_TYPE_BACKGROUND, PRIORITY_BACKGROUND, safeCollapseId, payload);
  }

  /** Serializes headers + payload as a wire-next golden document. */
  public static Map<String, Object> goldenDocument(PushSender.Message message) {
    var headers = new LinkedHashMap<String, Object>();
    headers.put("apns-push-type", message.pushType());
    headers.put("apns-priority", Integer.toString(message.priority()));
    headers.put("apns-collapse-id", message.collapseId());
    var doc = new LinkedHashMap<String, Object>();
    doc.put("headers", headers);
    doc.put("payload", message.payload());
    return doc;
  }

  private static void fitWithinApnsLimit(
      Map<String, Object> payload,
      Map<String, Object> aps,
      Map<String, Object> alert,
      Map<String, Object> sail) {
    if (jsonUtf8Bytes(payload) <= MAX_APNS_PAYLOAD_BYTES) {
      return;
    }
    shrinkField(payload, alert, "body");
    if (jsonUtf8Bytes(payload) <= MAX_APNS_PAYLOAD_BYTES) {
      return;
    }
    shrinkField(payload, alert, "title");
    if (jsonUtf8Bytes(payload) > MAX_APNS_PAYLOAD_BYTES) {
      sail.remove("options");
      aps.remove("category");
    }
  }

  private static void shrinkField(
      Map<String, Object> payload, Map<String, Object> alert, String key) {
    var current = alert.get(key) instanceof String s ? s : "";
    var cpCount = current.codePointCount(0, current.length());
    while (cpCount > 1 && jsonUtf8Bytes(payload) > MAX_APNS_PAYLOAD_BYTES) {
      cpCount = Math.max(1, cpCount / 2);
      alert.put(key, truncate(current, cpCount));
    }
  }

  private static int jsonUtf8Bytes(Map<String, Object> payload) {
    return YamlUtil.dumpJson(payload).getBytes(StandardCharsets.UTF_8).length;
  }

  private static String defaultInboxTitle(InboxItem.Kind kind) {
    return switch (kind) {
      case APPROVAL -> "Approval needed";
      case ASK -> "Question in Sail";
      case MENTION -> "Mentioned in Sail";
      case WAITS -> "Needs you";
      case AGENT_PAUSED -> "Agent paused";
      case REVIEW -> "Ready for review";
    };
  }

  private static String defaultAttentionBody(PtyMessage.Attention attention) {
    if ("permission".equalsIgnoreCase(attention.why())) {
      return "Permission requested in terminal.";
    }
    if ("auth".equalsIgnoreCase(attention.why())) {
      return "Sign-in required in terminal.";
    }
    if ("question".equalsIgnoreCase(attention.why())) {
      return "Terminal is waiting for your input.";
    }
    return switch (attention.kind()) {
      case "blocked" -> "Terminal is waiting for you.";
      case "notification" -> "Terminal sent a notification.";
      case "bell" -> "Terminal rang the bell.";
      default -> "Terminal needs your attention.";
    };
  }

  private static String fallbackTitle(String candidate, String fallback) {
    return truncate(Strings.isNotBlank(candidate) ? candidate : fallback, MAX_TEXT_CODE_POINTS);
  }

  private static String firstNonBlank(String... candidates) {
    for (var candidate : candidates) {
      if (Strings.isNotBlank(candidate)) {
        return candidate.strip();
      }
    }
    return "Sail";
  }

  /** Truncates {@code text} strictly on Unicode code-point boundaries (never splitting pairs). */
  static String truncate(String text, int maxCodePoints) {
    var trimmed = text.strip();
    if (trimmed.codePointCount(0, trimmed.length()) <= maxCodePoints) {
      return trimmed;
    }
    if (maxCodePoints <= 1) {
      return "…";
    }
    var endIndex = trimmed.offsetByCodePoints(0, maxCodePoints - 1);
    return trimmed.substring(0, endIndex) + "…";
  }

  private static String boundedCollapseId(String raw) {
    if (isValidHeaderCollapseId(raw)) {
      return raw;
    }
    return "c:" + Secrets.hash(raw == null ? "" : raw).substring(0, 32);
  }

  private static boolean isValidHeaderCollapseId(String raw) {
    if (Strings.isBlank(raw)
        || raw.getBytes(StandardCharsets.UTF_8).length > MAX_COLLAPSE_ID_BYTES) {
      return false;
    }
    for (var i = 0; i < raw.length(); i++) {
      var c = raw.charAt(i);
      if (c < 0x20 || c == 0x7F) {
        return false;
      }
    }
    return true;
  }
}
