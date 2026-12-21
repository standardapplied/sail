/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Access;
import ai.singlr.sail.access.Action;
import ai.singlr.sail.access.Decision;
import ai.singlr.sail.access.Resources;
import ai.singlr.sail.capability.CapabilityTypes.ToolPolicy;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.connector.ConnectorRouter;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.OAuthTokenClient;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ArtifactKinds;
import ai.singlr.sail.store.ArtifactStore;
import ai.singlr.sail.store.MessagingRefusedException;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;

/**
 * Artifact cloud export ({@code POST /v1/artifacts/{id}:export}) and shared query/header parsing
 * helpers for {@link ArtifactsService}.
 */
final class ArtifactsExport {

  private ArtifactsExport() {}

  static ApiResponse exportArtifact(
      ArtifactStore artifacts,
      ConnectorRouter connectorRouter,
      String personId,
      HttpExchange exchange,
      Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = JsonBody.readMap(exchange);
    var connectorRef = MessagingRequest.requireString(body, "connector");
    var found = artifacts.requireVisible(personId, params.get("id"));
    var artifact = found.value();
    var record = connectorRouter.resolveVisible(personId, artifact.channelId(), true, connectorRef);
    var toolArgs = buildExportToolArgs(record.summary().provider(), artifact, body);
    var decision = connectorRouter.evaluateCall(record, "drive.upload", toolArgs, false, true);
    if (decision.policy() == ToolPolicy.DENY) {
      throw new MessagingRefusedException(
          "Export via connector '" + record.summary().qualifiedSlug() + "' is denied by policy.");
    }
    try (var stream = artifacts.blobs().open(artifact.contentHash())) {
      var upload =
          new ConnectorRouter.UploadSource(stream, artifact.sizeBytes(), artifact.mimeType());
      var result = connectorRouter.call(record, "drive.upload", toolArgs, upload);
      var updated = artifact;
      var seq = found.seq();
      if (result.output().get("web_url") instanceof String webUrl
          && !webUrl.isBlank()
          && (artifact.ownerId().equals(personId) || isAdmin())) {
        var saved = artifacts.updateSourceUrl(personId, artifact.id(), webUrl, isAdmin());
        updated = saved.value();
        seq = saved.seq();
      }
      var out = new LinkedHashMap<String, Object>();
      out.put("artifact", updated.toWire());
      out.put("export", result.output());
      return MessagingViews.positioned(out, seq);
    } catch (OAuthTokenClient.ReauthRequiredException reauth) {
      throw new ApiException(ErrorCode.CONFLICT, reauth.getMessage());
    }
  }

  static boolean isAdmin() {
    return Access.decide(Actor.current(), Action.MANAGE_PEOPLE, Resources.people())
        instanceof Decision.Allowed;
  }

  static ArtifactKinds.Kind parseKind(String raw) {
    return Strings.isBlank(raw) ? null : ArtifactKinds.Kind.parse(raw);
  }

  static ArtifactKinds.Scope parseScope(String raw) {
    return Strings.isBlank(raw) ? null : ArtifactKinds.Scope.parse(raw);
  }

  static ArtifactKinds.Scope parseScopeOrDefault(String raw) {
    var parsed = parseScope(raw);
    return parsed != null ? parsed : ArtifactKinds.Scope.THREAD;
  }

  static int parseLimit(String raw) {
    if (Strings.isBlank(raw)) {
      return ArtifactStore.DEFAULT_LIMIT;
    }
    try {
      var value = Integer.parseInt(raw.strip());
      if (value < 1 || value > ArtifactStore.MAX_LIMIT) {
        throw new IllegalArgumentException(
            "limit must be between 1 and " + ArtifactStore.MAX_LIMIT + ".");
      }
      return value;
    } catch (NumberFormatException bad) {
      throw new IllegalArgumentException("limit must be an integer.", bad);
    }
  }

  static String firstNonBlank(String a, String b) {
    return Strings.isBlank(a) ? b : a.strip();
  }

  static String blankToNull(String raw) {
    return Strings.isBlank(raw) ? null : raw.strip();
  }

  private static Map<String, Object> buildExportToolArgs(
      ConnectorProviderKind provider, ArtifactStore.Artifact artifact, Map<String, Object> body) {
    var args = new LinkedHashMap<String, Object>();
    if (provider == ConnectorProviderKind.GOOGLE_WORKSPACE) {
      args.put(
          "name",
          firstNonBlank(MessagingRequest.optionalString(body, "name"), artifact.filename()));
      var folderId = MessagingRequest.optionalString(body, "folder_id");
      if (folderId != null) {
        args.put("folder_id", folderId);
      }
      if (body.get("convert") != null) {
        args.put("convert", body.get("convert"));
      }
      return args;
    }
    if (provider == ConnectorProviderKind.MICROSOFT_365) {
      args.put(
          "path",
          firstNonBlank(MessagingRequest.optionalString(body, "path"), artifact.filename()));
      var siteId = MessagingRequest.optionalString(body, "site_id");
      if (siteId != null) {
        args.put("site_id", siteId);
      }
      return args;
    }
    throw new IllegalArgumentException(
        "Connector provider '"
            + provider.wire()
            + "' does not support artifact export (use google_workspace or microsoft_365).");
  }
}
