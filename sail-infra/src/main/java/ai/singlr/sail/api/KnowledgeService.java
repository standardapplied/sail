/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.LineDiff;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.store.KnowledgeAppendOps;
import ai.singlr.sail.store.KnowledgeGrepOps;
import ai.singlr.sail.store.KnowledgePath;
import ai.singlr.sail.store.KnowledgeStore;
import ai.singlr.sail.store.KnowledgeTextOps;
import ai.singlr.sail.store.KnowledgeTree;
import ai.singlr.sail.store.KnowledgeTypes;
import ai.singlr.sail.store.MessagingNotFoundException;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * Host-side HTTP service for Sail Knowledge &amp; Shared Memory ({@code /v1/knowledge}). Enforces
 * scope visibility, atomic admin-only mutations on protected policy/instruction files, optimistic
 * CAS revisions, atomic appends, revision diffs via {@link LineDiff}, and 30-day soft-delete trash.
 */
final class KnowledgeService {

  private static final Set<String> LIST_QUERY =
      Set.of(
          "scope",
          "channel_id",
          "prefix",
          "glob",
          "q",
          "include_deleted",
          "depth",
          "limit",
          "cursor");
  private static final Set<String> GREP_QUERY =
      Set.of("pattern", "scope", "channel_id", "glob", "regex", "context", "limit");
  private static final Set<String> FILE_READ_QUERY =
      Set.of("scope", "channel_id", "path", "start_line", "line_count", "raw");
  private static final Set<String> ID_READ_QUERY =
      Set.of("start_line", "line_count", "include_deleted", "raw");
  private static final Set<String> DIFF_QUERY = Set.of("from", "to");
  private static final Set<String> DELETE_QUERY = Set.of("expected_revision");
  private static final Set<String> WRITE_FIELDS =
      Set.of(
          "scope",
          "channel_id",
          "path",
          "expected_revision",
          "content",
          "old_text",
          "new_text",
          "summary",
          "protected",
          "merge");
  private static final Set<String> APPEND_FIELDS =
      Set.of(
          "scope",
          "channel_id",
          "path",
          "text",
          "rows",
          "id_column",
          "create_if_missing",
          "summary");
  private static final Set<String> APPEND_BY_ID_FIELDS =
      Set.of("text", "rows", "id_column", "summary");
  private static final Set<String> PATCH_FIELDS = Set.of("path", "protected", "expected_revision");
  private static final Set<String> RESTORE_FIELDS = Set.of("revision", "expected_revision");

  private final MessagingRouter.Stores stores;
  private final KnowledgeStore knowledge;
  private final KnowledgeTree tree;

  KnowledgeService(MessagingRouter.Stores stores, KnowledgeStore knowledge, KnowledgeTree tree) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.knowledge = Objects.requireNonNull(knowledge, "knowledge");
    this.tree = Objects.requireNonNull(tree, "tree");
  }

  ApiResponse list(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, LIST_QUERY);
    var scopeRaw = query.get("scope");
    var scope = Strings.isBlank(scopeRaw) ? null : KnowledgePath.Scope.parse(scopeRaw);
    var depth = KnowledgeRequests.optionalDepth(query);
    var includeDeleted = KnowledgeRequests.optionalBool(query, "include_deleted");
    var limit = KnowledgeRequests.optionalPositiveInt(query, "limit", 50);
    var channelId = KnowledgeRequests.normalizeChannelId(query.get("channel_id"));
    if (depth != null) {
      return listOneLevel(personId, scope, channelId, query, includeDeleted, limit);
    }
    var filter =
        new KnowledgeTypes.ListFilter(
            scope,
            channelId,
            query.get("prefix"),
            query.get("glob"),
            query.get("q"),
            includeDeleted,
            limit,
            query.get("cursor"));
    var page = knowledge.list(KnowledgeTypes.AccessContext.forPerson(personId), filter);
    var body = new LinkedHashMap<String, Object>();
    body.put("files", page.files().stream().map(KnowledgeTypes.KnowledgeFile::toWire).toList());
    page.nextCursor().ifPresent(c -> body.put("next_cursor", c));
    return MessagingViews.positioned(body, stores.streamLog().position());
  }

  private ApiResponse listOneLevel(
      String personId,
      KnowledgePath.Scope scope,
      String channelId,
      Map<String, String> query,
      boolean includeDeleted,
      int limit) {
    if (scope == null) {
      throw new IllegalArgumentException("Query parameter 'scope' is required when 'depth=1'.");
    }
    if (!Strings.isBlank(query.get("q")) || !Strings.isBlank(query.get("glob")) || includeDeleted) {
      throw new IllegalArgumentException(
          "Query parameter 'depth=1' cannot be combined with 'q', 'glob', or 'include_deleted'.");
    }
    var listing =
        tree.listOneLevel(
            KnowledgeTypes.AccessContext.forPerson(personId),
            scope,
            channelId,
            query.get("prefix"),
            limit,
            query.get("cursor"));
    return MessagingViews.positioned(listing.toWire(), stores.streamLog().position());
  }

  ApiResponse counts(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var counts = tree.counts(KnowledgeTypes.AccessContext.forPerson(personId));
    return MessagingViews.positioned(counts.toWire(), stores.streamLog().position());
  }

  ApiResponse grep(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, GREP_QUERY);
    var pattern = query.get("pattern");
    var scopeRaw = query.get("scope");
    var scope = Strings.isBlank(scopeRaw) ? null : KnowledgePath.Scope.parse(scopeRaw);
    var req =
        new KnowledgeTypes.GrepRequest(
            pattern,
            scope,
            KnowledgeRequests.normalizeChannelId(query.get("channel_id")),
            query.get("glob"),
            KnowledgeRequests.optionalBool(query, "regex"),
            KnowledgeRequests.optionalNonNegativeInt(query, "context", 0),
            KnowledgeRequests.optionalPositiveInt(
                query, "limit", KnowledgeGrepOps.DEFAULT_GREP_LIMIT));
    var result = knowledge.grep(KnowledgeTypes.AccessContext.forPerson(personId), req);
    var body = new LinkedHashMap<String, Object>();
    body.put("matches", result.matches().stream().map(KnowledgeTypes.GrepMatch::toWire).toList());
    if (result.truncated()) {
      body.put("truncated", true);
    }
    return MessagingViews.positioned(body, stores.streamLog().position());
  }

  ApiResponse getByPath(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, FILE_READ_QUERY);
    var scope = KnowledgePath.Scope.parse(query.get("scope"));
    var channelId = KnowledgeRequests.normalizeChannelId(query.get("channel_id"));
    var path = query.get("path");
    var raw = KnowledgeRequests.parseRawFlag(query);
    var access = KnowledgeTypes.AccessContext.forPerson(personId);
    var read =
        (raw
                ? knowledge.readByPathRaw(access, scope, channelId, path)
                : knowledge.readByPath(
                    access,
                    scope,
                    channelId,
                    path,
                    KnowledgeRequests.optionalPositiveInt(query, "start_line", 1),
                    KnowledgeRequests.optionalPositiveInt(query, "line_count", Integer.MAX_VALUE),
                    KnowledgeTextOps.MAX_FILE_BYTES))
            .orElseThrow(MessagingNotFoundException::knowledgeFile);
    return MessagingViews.positioned(read.toWire(), stores.streamLog().position());
  }

  ApiResponse getById(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, ID_READ_QUERY);
    var includeDeleted = KnowledgeRequests.optionalBool(query, "include_deleted");
    var raw = KnowledgeRequests.parseRawFlag(query);
    var access = KnowledgeTypes.AccessContext.forPerson(personId);
    var read =
        (raw
                ? knowledge.readByIdRaw(access, params.get("id"), includeDeleted)
                : knowledge.readById(
                    access,
                    params.get("id"),
                    KnowledgeRequests.optionalPositiveInt(query, "start_line", 1),
                    KnowledgeRequests.optionalPositiveInt(query, "line_count", Integer.MAX_VALUE),
                    KnowledgeTextOps.MAX_FILE_BYTES,
                    includeDeleted))
            .orElseThrow(MessagingNotFoundException::knowledgeFile);
    return MessagingViews.positioned(read.toWire(), stores.streamLog().position());
  }

  ApiResponse writeFile(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange, KnowledgeRequests.MAX_WRITE_BODY_BYTES);
    MessagingRequest.rejectUnknown(body, WRITE_FIELDS);
    var scope = KnowledgePath.Scope.parse(MessagingRequest.requireString(body, "scope"));
    var channelId =
        KnowledgeRequests.normalizeChannelId(MessagingRequest.optionalString(body, "channel_id"));
    var path = KnowledgePath.validatePath(MessagingRequest.requireString(body, "path"));
    var expectedRev = KnowledgeRequests.resolveExpectedRevision(exchange, body);
    var protectedFlag = KnowledgeRequests.optionalBooleanField(body, "protected");
    var merge = Boolean.TRUE.equals(KnowledgeRequests.optionalBooleanField(body, "merge"));
    KnowledgeRequests.requireWritableScope(stores, personId, scope, channelId);
    var isAdmin = KnowledgeRequests.isAdmin(stores, personId);

    try {
      var written =
          knowledge.write(
              new KnowledgeTypes.WriteRequest(
                  scope,
                  channelId,
                  scope == KnowledgePath.Scope.PERSON ? personId : "",
                  path,
                  expectedRev,
                  MessagingRequest.optionalString(body, "content"),
                  MessagingRequest.optionalString(body, "old_text"),
                  MessagingRequest.optionalString(body, "new_text"),
                  MessagingRequest.optionalString(body, "summary"),
                  protectedFlag,
                  personId,
                  isAdmin,
                  merge));
      var payload = new LinkedHashMap<String, Object>();
      payload.put("file", written.file().toWire());
      if (written.merged()) {
        payload.put("merged", true);
      }
      var response = written.created() ? ApiResponse.created(payload) : ApiResponse.ok(payload);
      return MessagingViews.at(response, written.seq());
    } catch (KnowledgeTypes.RevisionConflictException conflict) {
      return KnowledgeRequests.conflictResponse(conflict, stores.streamLog().position());
    }
  }

  ApiResponse appendFile(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange, KnowledgeRequests.MAX_WRITE_BODY_BYTES);
    MessagingRequest.rejectUnknown(body, APPEND_FIELDS);
    var scope = KnowledgePath.Scope.parse(MessagingRequest.requireString(body, "scope"));
    var channelId =
        KnowledgeRequests.normalizeChannelId(MessagingRequest.optionalString(body, "channel_id"));
    var path = KnowledgePath.validatePath(MessagingRequest.requireString(body, "path"));
    KnowledgeRequests.requireWritableScope(stores, personId, scope, channelId);
    var isAdmin = KnowledgeRequests.isAdmin(stores, personId);

    var createIfMissing =
        Boolean.TRUE.equals(KnowledgeRequests.optionalBooleanField(body, "create_if_missing"));
    var out =
        knowledge.append(
            new KnowledgeTypes.AppendRequest(
                scope,
                channelId,
                scope == KnowledgePath.Scope.PERSON ? personId : "",
                path,
                MessagingRequest.optionalString(body, "text"),
                KnowledgeAppendOps.parseRows(body.get("rows")),
                MessagingRequest.optionalString(body, "id_column"),
                createIfMissing,
                MessagingRequest.optionalString(body, "summary"),
                personId,
                isAdmin));
    return appendResponse(out);
  }

  ApiResponse appendById(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange, KnowledgeRequests.MAX_WRITE_BODY_BYTES);
    MessagingRequest.rejectUnknown(body, APPEND_BY_ID_FIELDS);
    var cur =
        knowledge
            .findById(KnowledgeTypes.AccessContext.forPerson(personId), params.get("id"), false)
            .orElseThrow(MessagingNotFoundException::knowledgeFile);
    KnowledgeRequests.requireWritableScope(stores, personId, cur.scope(), cur.channelId());
    var isAdmin = KnowledgeRequests.isAdmin(stores, personId);
    var out =
        knowledge.append(
            KnowledgeTypes.AppendRequest.byId(
                cur.id(),
                MessagingRequest.optionalString(body, "text"),
                KnowledgeAppendOps.parseRows(body.get("rows")),
                MessagingRequest.optionalString(body, "id_column"),
                MessagingRequest.optionalString(body, "summary"),
                personId,
                isAdmin));
    return appendResponse(out);
  }

  private static ApiResponse appendResponse(KnowledgeTypes.AppendOutcome out) {
    var payload = new LinkedHashMap<String, Object>();
    payload.put("file", out.file().toWire());
    payload.put("appended_lines", out.appendedLines());
    if (out.skippedDuplicates() > 0) {
      payload.put("skipped_duplicates", out.skippedDuplicates());
    }
    var response = out.created() ? ApiResponse.created(payload) : ApiResponse.ok(payload);
    return MessagingViews.at(response, out.seq());
  }

  ApiResponse patchMeta(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, PATCH_FIELDS);
    var newPath = MessagingRequest.optionalString(body, "path");
    var protectedFlag = KnowledgeRequests.optionalBooleanField(body, "protected");
    var expectedRev = KnowledgeRequests.optionalIntField(body, "expected_revision");
    if (newPath == null && protectedFlag == null) {
      throw new IllegalArgumentException("At least one of 'path' or 'protected' is required.");
    }
    var cur =
        knowledge
            .findById(KnowledgeTypes.AccessContext.forPerson(personId), params.get("id"), false)
            .orElseThrow(MessagingNotFoundException::knowledgeFile);
    var isAdmin = KnowledgeRequests.isAdmin(stores, personId);
    try {
      var updated =
          knowledge.updateMeta(cur.id(), newPath, protectedFlag, expectedRev, personId, isAdmin);
      return MessagingViews.positioned(Map.of("file", updated.file().toWire()), updated.seq());
    } catch (KnowledgeTypes.RevisionConflictException conflict) {
      return KnowledgeRequests.conflictResponse(conflict, stores.streamLog().position());
    }
  }

  ApiResponse deleteFile(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, DELETE_QUERY);
    var expectedRev = KnowledgeRequests.optionalExpectedRevision(exchange, query);
    var cur =
        knowledge
            .findById(KnowledgeTypes.AccessContext.forPerson(personId), params.get("id"), false)
            .orElseThrow(MessagingNotFoundException::knowledgeFile);
    var isAdmin = KnowledgeRequests.isAdmin(stores, personId);
    try {
      var deleted = knowledge.softDelete(cur.id(), expectedRev, personId, isAdmin);
      return MessagingViews.positioned(
          Map.of(
              "id",
              deleted.file().id(),
              "deleted_at",
              DateTimeUtils.format(deleted.file().deletedAt())),
          deleted.seq());
    } catch (KnowledgeTypes.RevisionConflictException conflict) {
      return KnowledgeRequests.conflictResponse(conflict, stores.streamLog().position());
    }
  }

  ApiResponse restoreFile(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    MessagingRequest.rejectUnknown(body, RESTORE_FIELDS);
    var revision = KnowledgeRequests.optionalIntField(body, "revision");
    if (revision != null && revision < 1) {
      throw new IllegalArgumentException("Field 'revision' must be at least 1.");
    }
    var expectedRev = KnowledgeRequests.optionalIntField(body, "expected_revision");
    if (expectedRev != null && expectedRev < 1) {
      throw new IllegalArgumentException("Field 'expected_revision' must be at least 1.");
    }
    var cur =
        knowledge
            .findById(KnowledgeTypes.AccessContext.forPerson(personId), params.get("id"), true)
            .orElseThrow(MessagingNotFoundException::knowledgeFile);
    var isAdmin = KnowledgeRequests.isAdmin(stores, personId);
    try {
      var restored = knowledge.restore(cur.id(), revision, expectedRev, personId, isAdmin);
      return MessagingViews.positioned(Map.of("file", restored.file().toWire()), restored.seq());
    } catch (KnowledgeTypes.RevisionConflictException conflict) {
      return KnowledgeRequests.conflictResponse(conflict, stores.streamLog().position());
    }
  }

  ApiResponse revisions(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var cur =
        knowledge
            .findById(KnowledgeTypes.AccessContext.forPerson(personId), params.get("id"), true)
            .orElseThrow(MessagingNotFoundException::knowledgeFile);
    var revs = knowledge.revisions(cur.id()).stream().map(KnowledgeTypes.Revision::toWire).toList();
    return MessagingViews.positioned(
        Map.of("file_id", cur.id(), "revisions", revs), stores.streamLog().position());
  }

  ApiResponse diff(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, DIFF_QUERY);
    var fromRev = KnowledgeRequests.requireNonNegativeInt(query, "from");
    var toRev = KnowledgeRequests.requirePositiveInt(query, "to");
    var cur =
        knowledge
            .findById(KnowledgeTypes.AccessContext.forPerson(personId), params.get("id"), true)
            .orElseThrow(MessagingNotFoundException::knowledgeFile);
    var before =
        fromRev == 0
            ? null
            : knowledge
                .readRevisionContent(cur.id(), fromRev)
                .orElseThrow(MessagingNotFoundException::knowledgeRevision);
    var after =
        knowledge
            .readRevisionContent(cur.id(), toRev)
            .orElseThrow(MessagingNotFoundException::knowledgeRevision);
    var diff = LineDiff.diff(cur.path(), before, after);
    var body = new LinkedHashMap<String, Object>();
    body.put("file_id", cur.id());
    body.put("path", cur.path());
    body.put("from", fromRev);
    body.put("to", toRev);
    body.put("changed", diff.changed());
    body.put("additions", diff.additions());
    body.put("deletions", diff.deletions());
    body.put("hunks", diff.hunks().stream().map(DocumentDiffService::hunkToMap).toList());
    body.put("unified", diff.unified());
    return MessagingViews.positioned(body, stores.streamLog().position());
  }
}
