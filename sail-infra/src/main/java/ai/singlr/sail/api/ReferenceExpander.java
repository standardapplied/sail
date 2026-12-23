/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.IncusDocumentBackend;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.runner.CompositeDocumentBackend;
import ai.singlr.sail.runner.RunnerRegistry;
import ai.singlr.sail.store.BlobStore;
import ai.singlr.sail.store.MessageRefs;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.TurnStore;
import java.io.IOException;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.TimeoutException;

/**
 * Permission-checked, zero-oracle, R3-confined, KV-cache-stable expander for R2 structured message
 * references ({@code @file}, {@code @artifact}, {@code @thread}, {@code @skill}). Runs strictly off
 * SQLite write locks at turn assembly time for both harness and Company Agent turns.
 */
final class ReferenceExpander {

  private static final long MAX_FILE_READ_BYTES = 512L * 1024;
  private static final long MAX_FILE_WALL_NANOS = 5_000_000_000L;
  private static final int MIN_USEFUL_BUDGET = 64;

  private static final class BatchBudget {
    private int remainingBytes = ReferenceText.MAX_TOTAL_BYTES;
    private final long fileDeadlineNanos = System.nanoTime() + MAX_FILE_WALL_NANOS;

    int nextBudget() {
      return remainingBytes < MIN_USEFUL_BUDGET
          ? 0
          : Math.min(ReferenceText.MAX_BYTES_PER_REF, remainingBytes);
    }

    void spend(int bytes) {
      remainingBytes = Math.max(0, remainingBytes - Math.max(0, bytes));
    }

    boolean fileBudgetRemaining() {
      return System.nanoTime() - fileDeadlineNanos <= 0L;
    }
  }

  private final ReferenceLoader loader;
  private final DocumentBackend documentBackend;

  ReferenceExpander(Sqlite db, BlobStore blobs, DocumentBackend documentBackend) {
    this.loader = new ReferenceLoader(db, blobs);
    this.documentBackend = documentBackend;
  }

  /**
   * One-shot formatter wired from {@link ChannelTurnPolicy} using the policy's existing database,
   * shell, and runner registry dependencies.
   */
  static String formatForPolicy(
      Sqlite db,
      ShellExec shell,
      RunnerStore runners,
      RunnerRegistry registry,
      TurnStore.Waiting waiting,
      List<TurnStore.WaitingMessage> messages,
      String container) {
    if (messages == null || messages.isEmpty()) {
      return "";
    }
    if (messages.stream().allMatch(m -> m.refs().isEmpty())) {
      return ThreadWorkspaces.batch(messages);
    }
    DocumentBackend backend = null;
    if (shell != null) {
      DocumentBackend local = new IncusDocumentBackend(shell);
      backend =
          runners != null && registry != null
              ? new CompositeDocumentBackend(local, runners, registry)
              : local;
    }
    return new ReferenceExpander(db, null, backend).formatBatch(waiting, messages, container);
  }

  /**
   * Formats {@code messages} into the turn prompt, expanding any attached R2 {@code refs} in a
   * deterministic {@code <references>} XML block strictly under the directing author + thread owner
   * intersection and R3 channel confinement. Zero extra SQL runs when no message has refs.
   */
  String formatBatch(
      TurnStore.Waiting waiting, List<TurnStore.WaitingMessage> messages, String container) {
    if (messages == null || messages.isEmpty()) {
      return "";
    }
    if (messages.stream().allMatch(m -> m.refs().isEmpty())) {
      return ThreadWorkspaces.batch(messages);
    }
    var ctx = loader.loadContext(waiting.threadId());
    if (ctx == null) {
      return ThreadWorkspaces.batch(messages);
    }
    var budget = new BatchBudget();
    var enriched = new ArrayList<TurnStore.WaitingMessage>(messages.size());
    for (var msg : messages) {
      if (msg.refs().isEmpty()) {
        enriched.add(msg);
        continue;
      }
      var block = expandMessageRefs(ctx, msg.authorId(), msg.refs(), container, budget);
      var combined = Strings.isBlank(msg.text()) ? block : msg.text() + "\n\n" + block;
      enriched.add(
          new TurnStore.WaitingMessage(
              msg.seq(), msg.authorId(), msg.handle(), msg.authorName(), combined, msg.refs()));
    }
    return ThreadWorkspaces.batch(enriched);
  }

  private String expandMessageRefs(
      ReferenceLoader.ThreadContext ctx,
      String authorId,
      List<MessageRefs.Ref> refs,
      String container,
      BatchBudget batchBudget) {
    var crossChannelAllowed =
        ctx.crossChannelScope() && ctx.privateOwnerOnly() && authorId.equals(ctx.ownerId());
    var personalAllowed = ctx.ownerOnlyDirect() && authorId.equals(ctx.ownerId());
    var sb = new StringBuilder(256);
    sb.append("<references>\n");
    var limit = Math.min(refs.size(), MessageRefs.MAX_REFS);
    for (var i = 0; i < limit; i++) {
      var ref = refs.get(i);
      var budget = batchBudget.nextBudget();
      var expanded =
          switch (ref.kind()) {
            case FILE -> expandFile(i + 1, ref, ctx, authorId, container, budget, batchBudget);
            case ARTIFACT ->
                expandArtifact(
                    i + 1, ref, ctx, authorId, crossChannelAllowed, personalAllowed, budget);
            case THREAD -> expandThread(i + 1, ref, ctx, authorId, crossChannelAllowed, budget);
            case SKILL -> expandSkill(i + 1, ref, ctx.ownerId(), personalAllowed, budget);
          };
      sb.append(expanded.xml()).append('\n');
      batchBudget.spend(expanded.spentBytes());
    }
    sb.append("</references>");
    return sb.toString();
  }

  private ReferenceXml.Emitted expandFile(
      int index,
      MessageRefs.Ref ref,
      ReferenceLoader.ThreadContext ctx,
      String authorId,
      String container,
      int budget,
      BatchBudget batchBudget) {
    if (documentBackend == null
        || container == null
        || !authorId.equals(ctx.ownerId())
        || !batchBudget.fileBudgetRemaining()) {
      return ReferenceXml.emitUnavailable(index, ref);
    }
    final String safePath;
    try {
      safePath = MessageRefs.requireSafeWorkspacePath(ref.id());
    } catch (IllegalArgumentException invalid) {
      return ReferenceXml.emitUnavailable(index, ref);
    }
    try {
      return readWorkspaceFile(index, ref, container, safePath, budget);
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return ReferenceXml.emitUnavailable(index, ref);
    } catch (IllegalArgumentException | IOException | TimeoutException unavailable) {
      return ReferenceXml.emitUnavailable(index, ref);
    }
  }

  private ReferenceXml.Emitted readWorkspaceFile(
      int index, MessageRefs.Ref ref, String container, String safePath, int budget)
      throws IOException, InterruptedException, TimeoutException {
    var stream = documentBackend.openCurrentFile(container, safePath, MAX_FILE_READ_BYTES);
    return switch (stream) {
      case DocumentBackend.FileStream.Missing ignored -> ReferenceXml.emitUnavailable(index, ref);
      case DocumentBackend.FileStream.TooLarge(var sizeBytes) -> {
        var note =
            budget == 0
                ? ""
                : "File exceeds inline expansion cap ("
                    + sizeBytes
                    + " bytes). Inspect '"
                    + safePath
                    + "' directly in the workspace.";
        yield ReferenceXml.emitAvailable(
            index, ref, null, safePath, null, sizeBytes, true, note, budget);
      }
      case DocumentBackend.FileStream.Present present -> {
        byte[] raw;
        try (present) {
          raw = present.stream().readNBytes((int) MAX_FILE_READ_BYTES);
        }
        var text = ReferenceBytes.decodeUtf8Text(raw);
        if (text == null) {
          var note =
              budget == 0
                  ? ""
                  : "Binary workspace file ("
                      + present.sizeBytes()
                      + " bytes). Inspect '"
                      + safePath
                      + "' directly in the workspace.";
          yield ReferenceXml.emitAvailable(
              index,
              ref,
              null,
              safePath,
              "application/octet-stream",
              present.sizeBytes(),
              budget == 0,
              note,
              budget);
        }
        var clipped = ReferenceText.clip(text, budget, ReferenceText.MAX_LINES_PER_REF);
        yield ReferenceXml.emitAvailable(
            index,
            ref,
            null,
            safePath,
            null,
            present.sizeBytes(),
            clipped.truncated(),
            clipped.text(),
            budget);
      }
    };
  }

  private ReferenceXml.Emitted expandArtifact(
      int index,
      MessageRefs.Ref ref,
      ReferenceLoader.ThreadContext ctx,
      String authorId,
      boolean crossChannelAllowed,
      boolean personalAllowed,
      int budget) {
    var row =
        loader.loadVisibleArtifact(ref.id(), ctx, authorId, crossChannelAllowed, personalAllowed);
    if (row == null) {
      return ReferenceXml.emitUnavailable(index, ref);
    }
    var path = row.workspacePath() != null ? row.workspacePath() : row.filename();
    if (budget == 0) {
      return ReferenceXml.emitAvailable(
          index, ref, row.title(), path, row.mimeType(), row.sizeBytes(), true, "", 0);
    }
    if (ReferenceBytes.isBinaryOrOfficeArtifact(row.kind(), row.mimeType(), row.filename())) {
      return ReferenceXml.emitAvailable(
          index,
          ref,
          row.title(),
          path,
          row.mimeType(),
          row.sizeBytes(),
          false,
          ReferenceLoader.officeSummary(row),
          budget);
    }
    var content = loader.readBoundedBlobText(row, budget);
    if (content == null) {
      return ReferenceXml.emitUnavailable(index, ref);
    }
    return ReferenceXml.emitAvailable(
        index,
        ref,
        row.title(),
        path,
        row.mimeType(),
        row.sizeBytes(),
        content.truncated(),
        content.text(),
        budget);
  }

  private ReferenceXml.Emitted expandThread(
      int index,
      MessageRefs.Ref ref,
      ReferenceLoader.ThreadContext ctx,
      String authorId,
      boolean crossChannelAllowed,
      int budget) {
    var target = loader.loadVisibleThread(ref.id(), ctx, authorId, crossChannelAllowed, budget > 0);
    if (target == null) {
      return ReferenceXml.emitUnavailable(index, ref);
    }
    if (budget == 0) {
      return ReferenceXml.emitAvailable(index, ref, target.title(), null, null, null, true, "", 0);
    }
    var clipped =
        ReferenceText.clip(
            String.join("\n", target.lines()), budget, ReferenceText.MAX_LINES_PER_REF);
    return ReferenceXml.emitAvailable(
        index, ref, target.title(), null, null, null, clipped.truncated(), clipped.text(), budget);
  }

  private ReferenceXml.Emitted expandSkill(
      int index, MessageRefs.Ref ref, String ownerId, boolean personalAllowed, int budget) {
    var skill = loader.loadVisibleSkill(ref.id(), ownerId, personalAllowed);
    if (skill == null) {
      return ReferenceXml.emitUnavailable(index, ref);
    }
    if (budget == 0) {
      return ReferenceXml.emitAvailable(
          index, ref, skill.name(), skill.slug(), "text/markdown", null, true, "", 0);
    }
    var body =
        Strings.isBlank(skill.description())
            ? skill.bodyMd()
            : skill.description() + "\n\n" + skill.bodyMd();
    var clipped = ReferenceText.clip(body, budget, ReferenceText.MAX_LINES_PER_REF);
    return ReferenceXml.emitAvailable(
        index,
        ref,
        skill.name(),
        skill.slug(),
        "text/markdown",
        null,
        clipped.truncated(),
        clipped.text(),
        budget);
  }
}
