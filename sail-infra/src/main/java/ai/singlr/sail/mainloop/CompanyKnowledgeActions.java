/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.routine.RoutineGrantStore;
import ai.singlr.sail.store.KnowledgeAppendOps;
import ai.singlr.sail.store.KnowledgeGrepOps;
import ai.singlr.sail.store.KnowledgePath;
import ai.singlr.sail.store.KnowledgeTextOps;
import ai.singlr.sail.store.KnowledgeTypes;
import ai.singlr.sail.store.MessagingNotFoundException;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.Map;
import java.util.Set;

/**
 * Host-side {@code knowledge_*} actions for {@link SailCompanyActions}, shared identically by both
 * Personal Agents and Company Agents (across all harnesses and Helios) with strict scope isolation,
 * protected-instruction guards, CAS revision checks, and Inbox approval gating.
 */
final class CompanyKnowledgeActions {

  private static final int PREVIEW_MAX_CHARS = 1_000;

  private CompanyKnowledgeActions() {}

  static Map<String, Object> glob(
      CompanyStores stores, CompanyActionScope scope, Map<String, Object> args) {
    if (stores.knowledge() == null) {
      return CompanyReadActions.error("Knowledge storage is not enabled on this Sail host.");
    }
    var targetScope = optionalScope(args);
    if (targetScope == KnowledgePath.Scope.PERSON && isCompanyAgent(scope)) {
      return CompanyReadActions.error("Company agents cannot access personal memory.");
    }
    var channelId = resolveOptionalChannel(scope, targetScope, args);
    var filter =
        new KnowledgeTypes.ListFilter(
            targetScope,
            channelId,
            CompanyReadActions.stringArg(args, "prefix", ""),
            CompanyReadActions.stringArg(args, "pattern", ""),
            "",
            false,
            clampedInt(args, "limit", 50, 1, 200),
            CompanyReadActions.stringArg(args, "cursor", null));
    var page = stores.knowledge().list(accessOf(stores, scope), filter);
    var body = new LinkedHashMap<String, Object>();
    body.put("ok", true);
    body.put("files", page.files().stream().map(KnowledgeTypes.KnowledgeFile::toWire).toList());
    page.nextCursor().ifPresent(c -> body.put("next_cursor", c));
    return body;
  }

  static Map<String, Object> search(
      CompanyStores stores, CompanyActionScope scope, Map<String, Object> args) {
    if (stores.knowledge() == null) {
      return CompanyReadActions.error("Knowledge storage is not enabled on this Sail host.");
    }
    var query = CompanyReadActions.requireString(args, "query");
    var targetScope = optionalScope(args);
    if (targetScope == KnowledgePath.Scope.PERSON && isCompanyAgent(scope)) {
      return CompanyReadActions.error("Company agents cannot access personal memory.");
    }
    var channelId = resolveOptionalChannel(scope, targetScope, args);
    var filter =
        new KnowledgeTypes.ListFilter(
            targetScope,
            channelId,
            CompanyReadActions.stringArg(args, "prefix", ""),
            CompanyReadActions.stringArg(args, "glob", ""),
            query,
            false,
            clampedInt(args, "limit", 25, 1, 100),
            null);
    var page = stores.knowledge().list(accessOf(stores, scope), filter);
    return Map.of(
        "ok",
        true,
        "files",
        page.files().stream().map(KnowledgeTypes.KnowledgeFile::toWire).toList());
  }

  static Map<String, Object> grep(
      CompanyStores stores, CompanyActionScope scope, Map<String, Object> args) {
    if (stores.knowledge() == null) {
      return CompanyReadActions.error("Knowledge storage is not enabled on this Sail host.");
    }
    var pattern = CompanyReadActions.requireString(args, "pattern");
    var targetScope = optionalScope(args);
    if (targetScope == KnowledgePath.Scope.PERSON && isCompanyAgent(scope)) {
      return CompanyReadActions.error("Company agents cannot access personal memory.");
    }
    var channelId = resolveOptionalChannel(scope, targetScope, args);
    var regex = Boolean.TRUE.equals(args.get("regex"));
    var context = clampedInt(args, "context", 1, 0, KnowledgeGrepOps.MAX_GREP_CONTEXT);
    var limit =
        clampedInt(
            args, "limit", KnowledgeGrepOps.DEFAULT_GREP_LIMIT, 1, KnowledgeGrepOps.MAX_GREP_LIMIT);
    var res =
        stores
            .knowledge()
            .grep(
                accessOf(stores, scope),
                new KnowledgeTypes.GrepRequest(
                    pattern,
                    targetScope,
                    channelId,
                    CompanyReadActions.stringArg(args, "glob", ""),
                    regex,
                    context,
                    limit));
    var body = new LinkedHashMap<String, Object>();
    body.put("ok", true);
    body.put("matches", res.matches().stream().map(KnowledgeTypes.GrepMatch::toWire).toList());
    if (res.truncated()) {
      body.put("truncated", true);
    }
    return body;
  }

  static Map<String, Object> read(
      CompanyStores stores, CompanyActionScope scope, Map<String, Object> args) {
    if (stores.knowledge() == null) {
      return CompanyReadActions.error("Knowledge storage is not enabled on this Sail host.");
    }
    var targetScope = requireScope(args);
    if (targetScope == KnowledgePath.Scope.PERSON && isCompanyAgent(scope)) {
      return CompanyReadActions.error("Company agents cannot access personal memory.");
    }
    var path = KnowledgePath.validatePath(CompanyReadActions.requireString(args, "path"));
    var channelId = resolveTargetChannel(scope, targetScope, args);
    var startLine = clampedInt(args, "start_line", 1, 1, Integer.MAX_VALUE);
    var lineCount =
        clampedInt(
            args,
            "line_count",
            KnowledgeTextOps.DEFAULT_READ_LINES,
            1,
            KnowledgeTextOps.MAX_READ_LINES);
    var found =
        stores
            .knowledge()
            .readByPath(
                accessOf(stores, scope),
                targetScope,
                channelId,
                path,
                startLine,
                lineCount,
                KnowledgeTextOps.MAX_READ_CHARS);
    if (found.isEmpty()) {
      return CompanyReadActions.error("Knowledge file not found: " + path);
    }
    var body = new LinkedHashMap<String, Object>();
    body.put("ok", true);
    body.putAll(found.get().toWire());
    return body;
  }

  static Map<String, Object> writeOrEdit(
      CompanyStores stores,
      CompanyActionScope scope,
      SailCompanyActions actions,
      String actionName,
      Map<String, Object> args) {
    if (stores.knowledge() == null) {
      return CompanyReadActions.error("Knowledge storage is not enabled on this Sail host.");
    }
    var targetScope = requireScope(args);
    var path = KnowledgePath.validatePath(CompanyReadActions.requireString(args, "path"));
    var channelId = resolveTargetChannel(scope, targetScope, args);
    var summary = CompanyReadActions.stringArg(args, "summary", "");
    var expectedRev = requireExpectedRevision(args);
    var content = rawStringArg(args, "content");
    var oldText = rawStringArg(args, "old_text");
    var newText = rawStringArg(args, "new_text");
    var preview = buildWritePreview(content, oldText, newText);

    var gate =
        checkWriteAccessAndApproval(
            stores,
            scope,
            actions,
            actionName,
            targetScope,
            channelId,
            path,
            summary,
            preview,
            args);
    if (gate.errorOrApproval() != null) {
      return gate.errorOrApproval();
    }

    try {
      var written =
          stores
              .knowledge()
              .write(
                  new KnowledgeTypes.WriteRequest(
                      targetScope,
                      channelId,
                      targetScope == KnowledgePath.Scope.PERSON ? scope.actingPersonId() : "",
                      path,
                      expectedRev,
                      content,
                      oldText,
                      newText,
                      summary,
                      null,
                      actorIdOf(scope),
                      gate.mayModifyProtected(),
                      false));
      actions.markSideEffect();
      return Map.of("ok", true, "created", written.created(), "file", written.file().toWire());
    } catch (KnowledgeTypes.RevisionConflictException conflict) {
      return conflictPayload(conflict);
    }
  }

  static Map<String, Object> append(
      CompanyStores stores,
      CompanyActionScope scope,
      SailCompanyActions actions,
      Map<String, Object> args) {
    if (stores.knowledge() == null) {
      return CompanyReadActions.error("Knowledge storage is not enabled on this Sail host.");
    }
    var targetScope = requireScope(args);
    var path = KnowledgePath.validatePath(CompanyReadActions.requireString(args, "path"));
    var channelId = resolveTargetChannel(scope, targetScope, args);
    var summary = CompanyReadActions.stringArg(args, "summary", "");
    var text = rawStringArg(args, "text");
    var rows = KnowledgeAppendOps.parseRows(args.get("rows"));
    var preview = buildAppendPreview(text, rows);

    var gate =
        checkWriteAccessAndApproval(
            stores,
            scope,
            actions,
            "knowledge_append",
            targetScope,
            channelId,
            path,
            summary,
            preview,
            args);
    if (gate.errorOrApproval() != null) {
      return gate.errorOrApproval();
    }

    var idColumn = CompanyReadActions.stringArg(args, "id_column", null);
    var createIfMissing = Boolean.TRUE.equals(args.get("create_if_missing"));
    var out =
        stores
            .knowledge()
            .append(
                new KnowledgeTypes.AppendRequest(
                    targetScope,
                    channelId,
                    targetScope == KnowledgePath.Scope.PERSON ? scope.actingPersonId() : "",
                    path,
                    text,
                    rows,
                    idColumn,
                    createIfMissing,
                    summary,
                    actorIdOf(scope),
                    gate.mayModifyProtected()));
    actions.markSideEffect();
    var body = new LinkedHashMap<String, Object>();
    body.put("ok", true);
    body.put("created", out.created());
    body.put("appended_lines", out.appendedLines());
    if (out.skippedDuplicates() > 0) {
      body.put("skipped_duplicates", out.skippedDuplicates());
    }
    body.put("file", out.file().toWire());
    return body;
  }

  private record GateOutcome(Map<String, Object> errorOrApproval, boolean mayModifyProtected) {}

  private static GateOutcome checkWriteAccessAndApproval(
      CompanyStores stores,
      CompanyActionScope scope,
      SailCompanyActions actions,
      String actionName,
      KnowledgePath.Scope targetScope,
      String channelId,
      String path,
      String summary,
      String preview,
      Map<String, Object> args) {
    if (targetScope == KnowledgePath.Scope.PERSON && isCompanyAgent(scope)) {
      return new GateOutcome(
          CompanyReadActions.error("Company agents cannot access personal memory."), false);
    }
    if (targetScope == KnowledgePath.Scope.CHANNEL) {
      if (isCompanyAgent(scope) && !channelId.equals(scope.channelId())) {
        return new GateOutcome(
            CompanyReadActions.error(
                "Company agents can only write knowledge inside their own channel."),
            false);
      }
      stores.channels().members(scope.actingPersonId(), channelId);
    }
    var existing =
        stores.knowledge().findByPath(accessOf(stores, scope), targetScope, channelId, path);
    var isProtected =
        KnowledgePath.isReservedProtected(path)
            || existing.map(KnowledgeTypes.KnowledgeFile::effectiveProtected).orElse(false);
    var actingAdmin = isActingAdmin(stores, scope);
    if (isProtected && !actingAdmin) {
      return new GateOutcome(
          CompanyReadActions.error(
              "Protected knowledge file '" + path + "' can only be modified by a company admin."),
          false);
    }
    var companyWriteByRoutine = isCompanyAgent(scope) && targetScope == KnowledgePath.Scope.COMPANY;
    var isOutbound =
        targetScope == KnowledgePath.Scope.COMPANY
            || (targetScope == KnowledgePath.Scope.CHANNEL && !channelId.equals(scope.channelId()));
    var needsApproval =
        isProtected
            || companyWriteByRoutine
            || scope.approvalPolicy() == ApprovalPolicy.ASK_ALL
            || (isOutbound && scope.approvalPolicy() != ApprovalPolicy.AUTO);
    if (!needsApproval) {
      // Non-protected write: pass mayModifyProtected=false so a concurrent admin protect
      // races cleanly to 403 inside the write transaction rather than sneaking past approval.
      return new GateOutcome(null, false);
    }
    var canonical = new LinkedHashMap<String, Object>();
    canonical.put("scope", targetScope.wire());
    canonical.put("channel_id", channelId);
    canonical.put("path", path);
    canonical.put("protected", isProtected);
    canonical.put("args_sha256", SailCompanyActions.approvalKey(actionName + ":args", args));
    var approvalKey = SailCompanyActions.approvalKey(actionName, canonical);
    if (actions.consumeApprovedKey(approvalKey)) {
      // Only allow mutating a protected file when this exact approval explicitly covered
      // protected=true AND the acting person is still an admin.
      return new GateOutcome(null, isProtected && actingAdmin);
    }
    var approval =
        CompanyApprovalPayloads.knowledgeMutation(
            scope, actionName, targetScope.wire(), channelId, path, summary, preview, isProtected);
    var label =
        isProtected
            ? "Approve modifying protected "
                + targetScope.wire()
                + " knowledge file '"
                + path
                + "'?"
            : "Approve writing " + targetScope.wire() + " knowledge file '" + path + "'?";
    return new GateOutcome(
        actions.gateWithInboxApproval(approvalKey, actionName, label, canonical, approval), false);
  }

  private static KnowledgeTypes.AccessContext accessOf(
      CompanyStores stores, CompanyActionScope scope) {
    if (!isCompanyAgent(scope)) {
      return KnowledgeTypes.AccessContext.forPerson(scope.actingPersonId());
    }
    var allowed = new LinkedHashSet<String>();
    if (!Strings.isBlank(scope.channelId())) {
      allowed.add(scope.channelId().trim());
    }
    if (stores.grants() != null && !Strings.isBlank(scope.routineId())) {
      try {
        for (var grant :
            stores.grants().listForPerson(scope.actingPersonId(), scope.routineId()).value()) {
          if (RoutineGrantStore.ACTION_KNOWLEDGE_READ.equals(grant.action())) {
            allowed.add(grant.channelId());
          }
        }
      } catch (MessagingNotFoundException ignored) {
        // Synthetic or removed routine: fall back fail-closed to own channel only.
      }
    }
    return KnowledgeTypes.AccessContext.forCompanyAgent(
        scope.actingPersonId(), Set.copyOf(allowed));
  }

  private static String buildWritePreview(String content, String oldText, String newText) {
    if (content != null) {
      return clipPreview(content);
    }
    if (oldText != null || newText != null) {
      return clipPreview(
          "- " + (oldText == null ? "" : oldText) + "\n+ " + (newText == null ? "" : newText));
    }
    return "";
  }

  private static String buildAppendPreview(
      String text, java.util.List<java.util.List<String>> rows) {
    if (text != null) {
      return clipPreview(text);
    }
    if (rows != null && !rows.isEmpty()) {
      return clipPreview(YamlUtil.dumpJson(rows));
    }
    return "";
  }

  private static String clipPreview(String raw) {
    if (raw.length() <= PREVIEW_MAX_CHARS) {
      return raw;
    }
    var cut = PREVIEW_MAX_CHARS;
    if (Character.isHighSurrogate(raw.charAt(cut - 1))) {
      cut--;
    }
    return raw.substring(0, cut) + "…";
  }

  private static String rawStringArg(Map<String, Object> args, String key) {
    var raw = args.get(key);
    if (raw == null) {
      return null;
    }
    if (raw instanceof String s) {
      return s;
    }
    throw new IllegalArgumentException(key + " must be a string.");
  }

  private static int clampedInt(
      Map<String, Object> args, String key, int fallback, int min, int max) {
    return Math.clamp(CompanyReadActions.intArg(args, key, fallback), min, max);
  }

  private static String actorIdOf(CompanyActionScope scope) {
    if (!Strings.isBlank(scope.routineId())) {
      return scope.routineId();
    }
    if (!Strings.isBlank(scope.agent())) {
      return scope.agent();
    }
    return scope.actingPersonId();
  }

  private static boolean isCompanyAgent(CompanyActionScope scope) {
    return scope.routineId() != null || !scope.personalConnectorsAllowed();
  }

  static boolean isActingAdmin(CompanyStores stores, CompanyActionScope scope) {
    if (stores.fdes() == null) {
      return false;
    }
    return stores
        .fdes()
        .byId(scope.actingPersonId())
        .map(f -> "admin".equals(f.role()))
        .orElse(false);
  }

  private static KnowledgePath.Scope optionalScope(Map<String, Object> args) {
    var raw = CompanyReadActions.stringArg(args, "scope", null);
    return Strings.isBlank(raw) ? null : KnowledgePath.Scope.parse(raw);
  }

  private static KnowledgePath.Scope requireScope(Map<String, Object> args) {
    return KnowledgePath.Scope.parse(CompanyReadActions.requireString(args, "scope"));
  }

  private static String resolveOptionalChannel(
      CompanyActionScope scope, KnowledgePath.Scope targetScope, Map<String, Object> args) {
    var raw = CompanyReadActions.stringArg(args, "channel_id", "").trim();
    if (!raw.isEmpty()) {
      return raw;
    }
    return targetScope == KnowledgePath.Scope.CHANNEL ? scope.channelId().trim() : "";
  }

  private static String resolveTargetChannel(
      CompanyActionScope scope, KnowledgePath.Scope targetScope, Map<String, Object> args) {
    if (targetScope != KnowledgePath.Scope.CHANNEL) {
      return "";
    }
    return CompanyReadActions.stringArg(args, "channel_id", scope.channelId()).trim();
  }

  private static int requireExpectedRevision(Map<String, Object> args) {
    if (args.get("expected_revision") instanceof Integer i) {
      return i;
    }
    throw new IllegalArgumentException("expected_revision integer is required (0 to create).");
  }

  private static Map<String, Object> conflictPayload(
      KnowledgeTypes.RevisionConflictException conflict) {
    var map = new LinkedHashMap<String, Object>();
    map.put("ok", false);
    map.put("conflict", true);
    map.put("error", conflict.getMessage());
    map.put("current_revision", conflict.currentRevision());
    map.put("updated_by", conflict.updatedBy());
    if (!Strings.isBlank(conflict.updatedByName())) {
      map.put("updated_by_name", conflict.updatedByName());
    }
    map.put("updated_at", DateTimeUtils.format(conflict.updatedAt()));
    return map;
  }
}
