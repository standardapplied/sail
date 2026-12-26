/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.connector.ConnectorRouter;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.store.ArtifactKinds;
import ai.singlr.sail.store.ArtifactStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.TimeoutException;

/**
 * Host-side Artifacts Library HTTP service: cross-workspace listing/search, metadata, hardened
 * ETag/Range content streaming, workspace &amp; raw binary publishing, deletion, and cloud export.
 */
final class ArtifactsService {

  private static final String NOT_OWNER =
      "Only this thread's owner may publish from its workspace.";
  private static final String NOT_RUNNING = "This thread's computer is not running.";
  private static final Set<String> LIST_QUERY =
      Set.of("type", "kind", "scope", "channel_id", "thread_id", "owner", "q", "limit", "cursor");
  private static final Set<String> CONTENT_QUERY = Set.of("download");
  private static final Set<String> RAW_UPLOAD_QUERY = Set.of("filename", "title", "kind", "scope");

  private final MessagingRouter.Stores stores;
  private final MessagingRouter.Turns turns;
  private final DocumentBackend backend;
  private final ArtifactStore artifacts;
  private final ConnectorRouter connectorRouter;
  private final WidgetEndpoints widgets;

  ArtifactsService(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      DocumentBackend backend,
      ArtifactStore artifacts,
      ConnectorRouter connectorRouter) {
    this.stores = Objects.requireNonNull(stores, "stores");
    this.turns = Objects.requireNonNull(turns, "turns");
    this.backend = Objects.requireNonNull(backend, "backend");
    this.artifacts = Objects.requireNonNull(artifacts, "artifacts");
    this.connectorRouter = Objects.requireNonNull(connectorRouter, "connectorRouter");
    this.widgets =
        new WidgetEndpoints(this.stores, this.turns, this.artifacts, this.artifacts.widgets());
  }

  ApiResponse list(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, LIST_QUERY);
    var filter =
        new ArtifactStore.Filter(
            ArtifactsExport.parseKind(
                ArtifactsExport.firstNonBlank(query.get("kind"), query.get("type"))),
            ArtifactsExport.parseScope(query.get("scope")),
            ArtifactsExport.blankToNull(query.get("channel_id")),
            ArtifactsExport.blankToNull(query.get("thread_id")),
            ArtifactsExport.blankToNull(query.get("owner")),
            ArtifactsExport.blankToNull(query.get("q")),
            ArtifactsExport.parseLimit(query.get("limit")),
            ArtifactsExport.blankToNull(query.get("cursor")));
    return pageResponse(artifacts.list(personId, filter));
  }

  ApiResponse get(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var found = artifacts.requireVisible(personId, params.get("id"));
    return MessagingViews.positioned(Map.of("artifact", found.value().toWire()), found.seq());
  }

  ApiResponse content(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, CONTENT_QUERY);
    var artifact = artifacts.requireVisible(personId, params.get("id")).value();
    var download =
        "1".equals(query.get("download")) || "true".equalsIgnoreCase(query.get("download"));
    return ArtifactsContent.artifactResponse(artifact, artifacts, exchange, download);
  }

  ApiResponse delete(String personId, HttpExchange exchange, Map<String, String> params) {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var deleted = artifacts.delete(personId, params.get("id"), ArtifactsExport.isAdmin());
    return MessagingViews.at(ApiResponse.noContent(), deleted.seq());
  }

  ApiResponse exportArtifact(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    return ArtifactsExport.exportArtifact(artifacts, connectorRouter, personId, exchange, params);
  }

  ApiResponse getWidgetState(String personId, HttpExchange exchange, Map<String, String> params) {
    return widgets.getState(personId, exchange, params);
  }

  ApiResponse putWidgetState(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    return widgets.putState(personId, exchange, params);
  }

  ApiResponse widgetAction(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    return widgets.action(personId, exchange, params);
  }

  ApiResponse listThreadArtifacts(
      String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, Set.of("limit", "cursor"));
    var threadId = params.get("thread");
    stores.threads().thread(personId, threadId);
    var page =
        artifacts.list(
            personId,
            new ArtifactStore.Filter(
                null,
                null,
                null,
                threadId,
                null,
                null,
                ArtifactsExport.parseLimit(query.get("limit")),
                ArtifactsExport.blankToNull(query.get("cursor"))));
    return pageResponse(page);
  }

  ApiResponse publishThreadArtifact(
      String personId, HttpExchange exchange, Map<String, String> params) throws IOException {
    var threadId = params.get("thread");
    var query = ApiExchange.query(exchange.getRequestURI());
    var contentType = exchange.getRequestHeaders().getFirst("Content-Type");
    var isRaw =
        query.containsKey("filename")
            || (!Strings.isBlank(contentType)
                && !contentType.toLowerCase(Locale.ROOT).startsWith("application/json"));
    return isRaw
        ? publishRawUpload(personId, exchange, threadId, contentType, query)
        : publishFromWorkspace(personId, exchange, threadId, query);
  }

  private ApiResponse publishFromWorkspace(
      String personId, HttpExchange exchange, String threadId, Map<String, String> query)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(query, Set.of());
    var body = JsonBody.readMap(exchange, WidgetEndpoints.MAX_STATE_BODY_BYTES);
    var workspacePath =
        ai.singlr.sail.engine.BoundedFileStream.requireSafeWorkspacePath(
            MessagingRequest.requireString(body, "workspace_path"));
    var running =
        PortalsAndDocs.requireRunning(stores, turns, personId, threadId, NOT_OWNER, NOT_RUNNING);
    var thread = stores.threads().thread(personId, threadId).value();
    var slash = workspacePath.lastIndexOf('/');
    var filename = slash >= 0 ? workspacePath.substring(slash + 1) : workspacePath;
    var opts = WidgetRequests.parseWorkspaceOptions(body);
    var maxBytes =
        opts.isWidget() ? ArtifactStore.MAX_WIDGET_BYTES : ArtifactStore.MAX_ARTIFACT_BYTES;
    var opened = openWorkspaceFile(running.container(), workspacePath, maxBytes);
    return switch (opened) {
      case DocumentBackend.FileStream.Missing ignored ->
          throw new ApiException(
              ErrorCode.NOT_FOUND, "Workspace file '" + workspacePath + "' not found.");
      case DocumentBackend.FileStream.TooLarge ignored ->
          throw new ApiException(
              ErrorCode.REQUEST_TOO_LARGE,
              opts.isWidget()
                  ? "Workspace widget exceeds the 2 MiB widget limit."
                  : "Workspace file exceeds the 50 MiB artifact limit.");
      case DocumentBackend.FileStream.Present present -> {
        try (present) {
          if (opts.isUpdate()) {
            var updated =
                artifacts.updateWidgetContent(
                    personId,
                    opts.artifactId(),
                    MessagingRequest.optionalString(body, "title"),
                    filename,
                    ArtifactKinds.inferMimeType(filename),
                    workspacePath,
                    present.stream(),
                    ArtifactsExport.isAdmin(),
                    opts.initialState(),
                    opts.resetState());
            yield MessagingViews.positioned(
                Map.of("artifact", updated.value().toWire()), updated.seq());
          }
          var req =
              new ArtifactStore.PublishRequest(
                  MessagingRequest.optionalString(body, "title"),
                  opts.kind(),
                  ArtifactKinds.inferMimeType(filename),
                  filename,
                  ArtifactsExport.parseScopeOrDefault(
                      MessagingRequest.optionalString(body, "scope")),
                  thread.channelId(),
                  threadId,
                  personId,
                  personId,
                  workspacePath,
                  null,
                  Map.of());
          var published = artifacts.publish(req, present.stream(), opts.initialState());
          yield createdPositioned(published);
        } catch (ArtifactStore.TooLargeException large) {
          throw new ApiException(ErrorCode.REQUEST_TOO_LARGE, large.getMessage());
        }
      }
    };
  }

  private ApiResponse publishRawUpload(
      String personId,
      HttpExchange exchange,
      String threadId,
      String contentType,
      Map<String, String> query)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(query, RAW_UPLOAD_QUERY);
    var filename = query.get("filename");
    if (Strings.isBlank(filename)) {
      throw new IllegalArgumentException("filename query parameter is required for raw uploads.");
    }
    var kind = ArtifactsExport.parseKind(query.get("kind"));
    var maxBytes =
        kind == ArtifactKinds.Kind.WIDGET
            ? ArtifactStore.MAX_WIDGET_BYTES
            : ArtifactStore.MAX_ARTIFACT_BYTES;
    var clHeader = exchange.getRequestHeaders().getFirst("Content-Length");
    if (!Strings.isBlank(clHeader)
        && clHeader.strip().matches("\\d{1,15}")
        && Long.parseLong(clHeader.strip()) > maxBytes) {
      throw new ApiException(
          ErrorCode.REQUEST_TOO_LARGE,
          "Artifact exceeds the " + (maxBytes / (1024 * 1024)) + " MiB limit.");
    }
    var thread = stores.threads().thread(personId, threadId).value();
    var req =
        new ArtifactStore.PublishRequest(
            ArtifactsExport.blankToNull(query.get("title")),
            kind,
            ArtifactKinds.sanitizeMimeType(contentType, filename),
            filename,
            ArtifactsExport.parseScopeOrDefault(query.get("scope")),
            thread.channelId(),
            threadId,
            personId,
            personId,
            null,
            null,
            Map.of());
    try (var bodyStream = exchange.getRequestBody()) {
      return createdPositioned(artifacts.publish(req, bodyStream));
    } catch (ArtifactStore.TooLargeException tooLarge) {
      throw new ApiException(ErrorCode.REQUEST_TOO_LARGE, tooLarge.getMessage());
    }
  }

  private DocumentBackend.FileStream openWorkspaceFile(
      String container, String workspacePath, long maxBytes) {
    try {
      return backend.openCurrentFile(container, workspacePath, maxBytes);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new ApiException(ErrorCode.CONTAINER_ERROR, "Interrupted reading workspace file.", e);
    } catch (IOException | TimeoutException e) {
      throw new ApiException(ErrorCode.CONTAINER_ERROR, "Failed to read workspace file.", e);
    }
  }

  private static ApiResponse pageResponse(
      ai.singlr.sail.store.Positioned<ArtifactStore.Page> page) {
    var body = new LinkedHashMap<String, Object>();
    body.put(
        "artifacts",
        page.value().artifacts().stream().map(ArtifactStore.Artifact::toWire).toList());
    page.value().nextCursor().ifPresent(cursor -> body.put("next_cursor", cursor));
    return MessagingViews.positioned(body, page.seq());
  }

  private static ApiResponse createdPositioned(
      ai.singlr.sail.store.Positioned<ArtifactStore.Artifact> published) {
    return MessagingViews.at(
        ApiResponse.created(Map.of("artifact", published.value().toWire())), published.seq());
  }
}
