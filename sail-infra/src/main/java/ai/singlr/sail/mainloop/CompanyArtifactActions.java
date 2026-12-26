/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.connector.ConnectorRouter;
import ai.singlr.sail.connector.ConnectorTypes;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.store.ArtifactKinds;
import ai.singlr.sail.store.ArtifactStore;
import ai.singlr.sail.store.MessagingNotFoundException;
import ai.singlr.sail.store.WidgetStateStore;
import java.nio.charset.StandardCharsets;
import java.util.Map;

/**
 * Host-side {@code artifact_publish} action for {@link SailCompanyActions}. Streams a workspace
 * file (up to 50 MiB) from the active turn's container directly into {@link ArtifactStore} without
 * buffering the payload into the 64 KiB company socket JSON channel.
 */
final class CompanyArtifactActions {

  private CompanyArtifactActions() {}

  static Map<String, Object> publish(
      CompanyStores stores,
      CompanyActionScope scope,
      SailCompanyActions actions,
      String workspaceContainer,
      Map<String, Object> args) {
    if (stores.artifacts() == null) {
      return CompanyReadActions.error("Artifacts are not enabled on this Sail host.");
    }
    if (stores.documents() == null || Strings.isBlank(workspaceContainer)) {
      return CompanyReadActions.error(
          "No active workspace container is available to publish files from.");
    }
    var filePath = requireSafeWorkspacePath(CompanyReadActions.requireString(args, "file_path"));
    var title = CompanyReadActions.stringArg(args, "title", null);
    var kindRaw = CompanyReadActions.stringArg(args, "kind", null);
    var scopeRaw = CompanyReadActions.stringArg(args, "scope", null);
    var artifactId = CompanyReadActions.stringArg(args, "artifact_id", null);
    var stateFileRaw = CompanyReadActions.stringArg(args, "state_file", null);
    var stateFile = stateFileRaw == null ? null : requireSafeWorkspacePath(stateFileRaw);
    var resetStateObj = args.get("reset_state");
    if (resetStateObj != null && !(resetStateObj instanceof Boolean)) {
      return CompanyReadActions.error("reset_state must be a boolean.");
    }
    var resetState = Boolean.TRUE.equals(resetStateObj);
    var kind = kindRaw == null ? null : ArtifactKinds.Kind.parse(kindRaw);
    var requestedScope = scopeRaw == null ? null : ArtifactKinds.Scope.parse(scopeRaw);
    var isUpdate = artifactId != null;
    if (isUpdate && kind != null && kind != ArtifactKinds.Kind.WIDGET) {
      return CompanyReadActions.error("kind must be 'widget' when updating via artifact_id.");
    }
    if (!isUpdate && resetState) {
      return CompanyReadActions.error(
          "reset_state is only valid when updating an existing widget via artifact_id.");
    }
    var isWidget = isUpdate || kind == ArtifactKinds.Kind.WIDGET;
    if (!isWidget && stateFile != null) {
      return CompanyReadActions.error("state_file is only supported for widget artifacts.");
    }
    ArtifactKinds.Scope artifactScope;
    if (isUpdate) {
      ArtifactStore.Artifact existing;
      try {
        existing = requireAccessibleArtifact(stores, scope, artifactId);
      } catch (IllegalArgumentException denied) {
        return CompanyReadActions.error(denied.getMessage());
      }
      if (existing.kind() != ArtifactKinds.Kind.WIDGET) {
        return CompanyReadActions.error(
            "Only widget artifacts can be updated in place via artifact_id.");
      }
      if (!scope.crossChannelAllowed()
          && existing.scope() == ArtifactKinds.Scope.THREAD
          && !scope.threadId().equals(existing.threadId())) {
        return CompanyReadActions.error("Artifact not found or not accessible: " + artifactId);
      }
      if (requestedScope != null && requestedScope != existing.scope()) {
        return CompanyReadActions.error(
            "Cannot change artifact scope during in-place widget update.");
      }
      artifactScope = existing.scope();
    } else {
      artifactScope = requestedScope == null ? ArtifactKinds.Scope.THREAD : requestedScope;
    }
    var needsApproval =
        scope.approvalPolicy() == ApprovalPolicy.ASK_ALL
            || ((artifactScope == ArtifactKinds.Scope.CHANNEL
                    || artifactScope == ArtifactKinds.Scope.COMPANY)
                && scope.approvalPolicy() != ApprovalPolicy.AUTO);
    if (needsApproval) {
      var canonical = new java.util.LinkedHashMap<String, Object>();
      canonical.put("file_path", filePath);
      canonical.put("title", title);
      canonical.put("kind", kind == null ? null : kind.wire());
      canonical.put("scope", artifactScope.wire());
      canonical.put("channel_id", scope.channelId());
      canonical.put("thread_id", scope.threadId());
      if (artifactId != null) {
        canonical.put("artifact_id", artifactId);
      }
      if (stateFile != null) {
        canonical.put("state_file", stateFile);
      }
      if (resetState) {
        canonical.put("reset_state", true);
      }
      var approvalKey = SailCompanyActions.approvalKey("artifact_publish", canonical);
      if (!actions.consumeApprovedKey(approvalKey)) {
        var approval =
            CompanyApprovalPayloads.artifactPublish(
                scope,
                filePath,
                title,
                kind == null ? null : kind.wire(),
                artifactScope.wire(),
                artifactId,
                stateFile,
                resetState);
        var summary =
            isUpdate
                ? "Approve updating "
                    + artifactScope.wire()
                    + " widget '"
                    + artifactId
                    + "' from '"
                    + filePath
                    + "'"
                    + (resetState ? " (resetting state)" : "")
                    + "?"
                : "Approve publishing workspace file '"
                    + filePath
                    + "' as a "
                    + artifactScope.wire()
                    + " artifact?";
        return actions.gateWithInboxApproval(
            approvalKey, "artifact_publish", summary, canonical, approval);
      }
    }
    var filename = basename(filePath);
    var mimeType = ArtifactKinds.inferMimeType(filename);
    var maxBytes = isWidget ? ArtifactStore.MAX_WIDGET_BYTES : ArtifactStore.MAX_ARTIFACT_BYTES;
    try {
      var initialState =
          stateFile == null ? null : readWorkspaceJsonState(stores, workspaceContainer, stateFile);
      WidgetStateStore.validateState(initialState);
      var opened = stores.documents().openCurrentFile(workspaceContainer, filePath, maxBytes);
      return switch (opened) {
        case DocumentBackend.FileStream.Missing ignored ->
            CompanyReadActions.error("Workspace file not found: " + filePath);
        case DocumentBackend.FileStream.TooLarge(var size) ->
            CompanyReadActions.error(
                "Workspace file '"
                    + filePath
                    + "' ("
                    + size
                    + " bytes) exceeds the "
                    + (maxBytes / (1024 * 1024))
                    + " MiB limit.");
        case DocumentBackend.FileStream.Present present -> {
          try (present) {
            ArtifactStore.Artifact published;
            if (isUpdate) {
              published =
                  stores
                      .artifacts()
                      .updateWidgetContent(
                          scope.actingPersonId(),
                          artifactId,
                          title,
                          filename,
                          mimeType,
                          filePath,
                          present.stream(),
                          false,
                          initialState,
                          resetState)
                      .value();
            } else {
              var req =
                  new ArtifactStore.PublishRequest(
                      title,
                      kind,
                      mimeType,
                      filename,
                      artifactScope,
                      scope.channelId(),
                      scope.threadId(),
                      scope.actingPersonId(),
                      scope.actingPersonId(),
                      filePath,
                      null,
                      Map.of());
              published = stores.artifacts().publish(req, present.stream(), initialState).value();
            }
            actions.markSideEffect();
            yield CompanyReadActions.ok(Map.of("artifact", published.toWire()));
          }
        }
      };
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return CompanyReadActions.error("Interrupted while publishing workspace artifact.");
    } catch (Exception failed) {
      return CompanyReadActions.error(CompanyApprovals.safeErrorMessage(failed));
    }
  }

  static Map<String, Object> widgetState(
      CompanyStores stores, CompanyActionScope scope, Map<String, Object> args) {
    if (stores.artifacts() == null) {
      return CompanyReadActions.error("Artifacts are not enabled on this Sail host.");
    }
    var artifactId = CompanyReadActions.requireString(args, "artifact_id");
    var artifact = requireAccessibleArtifact(stores, scope, artifactId);
    var state = stores.artifacts().widgets().get(scope.actingPersonId(), artifact.id()).value();
    return CompanyReadActions.ok(state.toWire());
  }

  private static Map<String, Object> readWorkspaceJsonState(
      CompanyStores stores, String workspaceContainer, String stateFile) throws Exception {
    var opened =
        stores
            .documents()
            .openCurrentFile(workspaceContainer, stateFile, WidgetStateStore.MAX_STATE_BYTES);
    return switch (opened) {
      case DocumentBackend.FileStream.Missing ignored ->
          throw new IllegalArgumentException("Widget state file not found: " + stateFile);
      case DocumentBackend.FileStream.TooLarge ignored ->
          throw new WidgetStateStore.StateTooLargeException();
      case DocumentBackend.FileStream.Present present -> {
        try (present) {
          var raw = new String(present.stream().readAllBytes(), StandardCharsets.UTF_8).strip();
          if (!raw.startsWith("{") || !raw.endsWith("}")) {
            throw new IllegalArgumentException("Widget state file must contain a JSON object.");
          }
          yield YamlUtil.parseMap(raw);
        }
      }
    };
  }

  static ConnectorTypes.CallResult executeWithOptionalUpload(
      CompanyStores stores,
      CompanyActionScope scope,
      String workspaceContainer,
      ConnectorTypes.ConnectorRecord record,
      String tool,
      Map<String, Object> toolArgs,
      String filePath,
      String artifactId) {
    if (filePath != null) {
      return callWithWorkspaceFile(stores, workspaceContainer, record, tool, toolArgs, filePath);
    }
    if (artifactId != null) {
      return callWithArtifact(stores, scope, record, tool, toolArgs, artifactId);
    }
    return stores.connectors().call(record, tool, toolArgs);
  }

  private static ConnectorTypes.CallResult callWithWorkspaceFile(
      CompanyStores stores,
      String workspaceContainer,
      ConnectorTypes.ConnectorRecord record,
      String tool,
      Map<String, Object> toolArgs,
      String filePath) {
    if (stores.documents() == null || Strings.isBlank(workspaceContainer)) {
      throw new IllegalStateException(
          "No active workspace container is available to stream file '" + filePath + "'.");
    }
    try {
      var opened =
          stores
              .documents()
              .openCurrentFile(workspaceContainer, filePath, ConnectorRouter.MAX_UPLOAD_BYTES);
      return switch (opened) {
        case DocumentBackend.FileStream.Missing ignored ->
            throw new IllegalArgumentException("Workspace file not found: " + filePath);
        case DocumentBackend.FileStream.TooLarge(var size) ->
            throw new IllegalArgumentException(
                "Workspace file '"
                    + filePath
                    + "' ("
                    + size
                    + " bytes) exceeds the 50 MiB upload limit.");
        case DocumentBackend.FileStream.Present present -> {
          try (present) {
            var source =
                new ConnectorRouter.UploadSource(
                    present.stream(), present.sizeBytes(), ArtifactKinds.inferMimeType(filePath));
            yield stores.connectors().call(record, tool, toolArgs, source);
          }
        }
      };
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      throw new IllegalStateException("Interrupted while streaming workspace file.");
    } catch (RuntimeException e) {
      throw e;
    } catch (Exception e) {
      throw new IllegalStateException(
          "Failed to stream workspace file '" + filePath + "': " + e.getMessage(), e);
    }
  }

  static ArtifactStore.Artifact requireAccessibleArtifact(
      CompanyStores stores, CompanyActionScope scope, String artifactId) {
    if (stores.artifacts() == null) {
      throw new IllegalStateException("Artifacts are not enabled on this Sail host.");
    }
    ArtifactStore.Artifact artifact;
    try {
      artifact = stores.artifacts().requireVisible(scope.actingPersonId(), artifactId).value();
    } catch (MessagingNotFoundException denied) {
      throw new IllegalArgumentException(
          "Artifact not found or not accessible: " + artifactId, denied);
    }
    if (!scope.crossChannelAllowed()
        && artifact.scope() != ArtifactKinds.Scope.COMPANY
        && !scope.channelId().equals(artifact.channelId())) {
      throw new IllegalArgumentException("Artifact not found or not accessible: " + artifactId);
    }
    return artifact;
  }

  private static ConnectorTypes.CallResult callWithArtifact(
      CompanyStores stores,
      CompanyActionScope scope,
      ConnectorTypes.ConnectorRecord record,
      String tool,
      Map<String, Object> toolArgs,
      String artifactId) {
    var artifact = requireAccessibleArtifact(stores, scope, artifactId);
    try (var content = stores.artifacts().blobs().open(artifact.contentHash())) {
      var source =
          new ConnectorRouter.UploadSource(content, artifact.sizeBytes(), artifact.mimeType());
      var result = stores.connectors().call(record, tool, toolArgs, source);
      if (result.output().get("web_url") instanceof String webUrl
          && !webUrl.isBlank()
          && artifact.ownerId().equals(scope.actingPersonId())) {
        stores.artifacts().updateSourceUrl(scope.actingPersonId(), artifact.id(), webUrl, false);
      }
      return result;
    } catch (RuntimeException e) {
      throw e;
    } catch (Exception e) {
      throw new IllegalStateException(
          "Failed to stream artifact '" + artifactId + "': " + e.getMessage(), e);
    }
  }

  static String requireSafeWorkspacePath(String raw) {
    return ai.singlr.sail.engine.BoundedFileStream.requireSafeWorkspacePath(raw);
  }

  private static String basename(String path) {
    var slash = path.lastIndexOf('/');
    return slash >= 0 ? path.substring(slash + 1) : path;
  }
}
