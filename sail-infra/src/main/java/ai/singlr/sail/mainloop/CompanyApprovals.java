/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import ai.singlr.sail.store.AskStore;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingLimits;
import ai.singlr.sail.store.MessagingMentionException;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.MessagingRefusedException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Collections;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;

/**
 * Native Sail Inbox approval/question creation, pre-gate input validation, and safe error mapping
 * for {@link SailCompanyActions}.
 */
final class CompanyApprovals {

  private CompanyApprovals() {}

  static SailCompanyActions.PendingApproval askPermission(
      CompanyStores stores,
      CompanyActionScope scope,
      String approvalKey,
      String action,
      String summary,
      Map<String, Object> canonicalArgs) {
    return askPermission(stores, scope, approvalKey, action, summary, canonicalArgs, null);
  }

  static SailCompanyActions.PendingApproval askPermission(
      CompanyStores stores,
      CompanyActionScope scope,
      String approvalKey,
      String action,
      String summary,
      Map<String, Object> canonicalArgs,
      Map<String, Object> approval) {
    var sessionId = requireChatSessionId(scope);
    var requestId = AskStore.COMPANY_APPROVAL_PREFIX + approvalKey + "@" + Ids.newId();
    var detail = new ChatItem.Detail.Other(action, YamlUtil.dumpJson(canonicalArgs), false);
    var always =
        approval != null
                && approval.get("always_allow_scope") instanceof Map<?, ?> scopeMap
                && scopeMap.get("channel_id") instanceof String chId
                && !chId.isBlank()
            ? List.of(new ChatItem.Always(List.of("channel:" + chId)))
            : List.<ChatItem.Always>of();
    var permission =
        new ChatItem.Permission(
            requestId, "", "", ChatItem.ToolKind.OTHER, summary, "", detail, always, false);
    var prompt = ChatWire.prompt(permission);
    var msg =
        stores
            .asks()
            .asked(
                sessionId,
                requestId,
                prompt.question(),
                prompt.options(),
                ChatWire.requestObject(permission),
                approval,
                stores.clock().instant())
            .orElseThrow(() -> new IllegalStateException("No open turn for session " + sessionId));
    return new SailCompanyActions.PendingApproval(
        requestId, approvalKey, msg.seq(), action, summary, immutableCopy(canonicalArgs));
  }

  static SailCompanyActions.PendingApproval askQuestion(
      CompanyStores stores,
      CompanyActionScope scope,
      String question,
      List<String> options,
      Map<String, Object> canonicalArgs) {
    var sessionId = requireChatSessionId(scope);
    var requestId = "ask-" + Ids.newId();
    var choices = options.stream().map(label -> new ChatItem.Choice(label, "", false)).toList();
    var request =
        new ChatItem.Question(
            requestId, "", List.of(new ChatItem.Asked(question, "", choices, false, false)));
    var prompt = ChatWire.prompt(request);
    var msg =
        stores
            .asks()
            .asked(
                sessionId,
                requestId,
                prompt.question(),
                prompt.options(),
                ChatWire.requestObject(request),
                stores.clock().instant())
            .orElseThrow(() -> new IllegalStateException("No open turn for session " + sessionId));
    return new SailCompanyActions.PendingApproval(
        requestId, requestId, msg.seq(), "ask", question, immutableCopy(canonicalArgs));
  }

  static void validateMentions(List<String> mentions) {
    if (mentions.size() > MessagingLimits.MENTIONS_MAX) {
      throw new IllegalArgumentException(
          "At most " + MessagingLimits.MENTIONS_MAX + " mentions are allowed per message.");
    }
    for (var mention : mentions) {
      MessagingLimits.requirePersonId(mention, "Mention");
    }
  }

  static String safeErrorMessage(Exception e) {
    if (e instanceof IllegalArgumentException
        || e instanceof IllegalStateException
        || e instanceof MessagingNotFoundException
        || e instanceof MessagingRefusedException
        || e instanceof MessagingConflictException
        || e instanceof MessagingMentionException) {
      return e.getMessage() == null ? e.getClass().getSimpleName() : e.getMessage();
    }
    return "Internal company action error";
  }

  static String canonicalApprovalKey(String action, Map<String, Object> normalizedArgs) {
    var envelope = new LinkedHashMap<String, Object>();
    envelope.put("action", action);
    envelope.put("args", deepCanonicalize(normalizedArgs == null ? Map.of() : normalizedArgs));
    var canonical = YamlUtil.dumpJson(envelope);
    try {
      var digest = MessageDigest.getInstance("SHA-256");
      var hash = digest.digest(canonical.getBytes(StandardCharsets.UTF_8));
      return action + ":" + HexFormat.of().formatHex(hash);
    } catch (NoSuchAlgorithmException impossible) {
      throw new IllegalStateException("SHA-256 unavailable", impossible);
    }
  }

  private static Object deepCanonicalize(Object value) {
    if (value instanceof Map<?, ?> map) {
      var sorted = new TreeMap<String, Object>();
      map.forEach((k, v) -> sorted.put(String.valueOf(k), deepCanonicalize(v)));
      return sorted;
    }
    if (value instanceof List<?> list) {
      return list.stream().map(CompanyApprovals::deepCanonicalize).toList();
    }
    return value;
  }

  private static String requireChatSessionId(CompanyActionScope scope) {
    var sessionId = scope.chatSessionId();
    if (sessionId == null || sessionId.isBlank()) {
      throw new IllegalStateException("No chat session bound for approval/ask.");
    }
    return sessionId;
  }

  private static Map<String, Object> immutableCopy(Map<String, Object> args) {
    return Collections.unmodifiableMap(new LinkedHashMap<>(args));
  }
}
