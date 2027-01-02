/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.ChannelStore;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.RunnerStore;
import ai.singlr.sail.store.TemplateViews;
import ai.singlr.sail.store.ThreadCreation;
import ai.singlr.sail.store.ThreadStore;
import java.util.Objects;
import java.util.function.Supplier;

/**
 * Coordinates runner validation, pre-transaction template/readiness preflight, and atomic
 * in-transaction sandbox startup for {@code POST /v1/channels/{c}/threads} (AR1, AR2, AR4).
 */
final class ThreadSandboxStart {

  private ThreadSandboxStart() {}

  static ChannelStore.Flagged<Created<ThreadStore.Thread>> createThread(
      MessagingRouter.Stores stores,
      MessagingRouter.Turns turns,
      String personId,
      String channelId,
      MessagingRequest.CreateThread body) {
    ThreadCreation.validateCreate(
        personId,
        channelId,
        body.clientId(),
        body.title(),
        body.text(),
        body.visibility(),
        body.mentions(),
        body.agent(),
        body.crossChannelScope(),
        body.refs(),
        body.keepAlive());
    var needsStart = body.runnerId() != null || body.keepAlive();
    ChannelStore.Flagged<Created<ThreadStore.Thread>> started;
    for (var attempt = 0; ; attempt++) {
      TemplateViews.ResolvedTemplate preflighted = null;
      if (needsStart
          && !ThreadCreation.hasClientId(stores.db(), channelId, personId, body.clientId())) {
        preflighted =
            turns
                .computers()
                .preflightThreadStart(personId, channelId, body.runnerId(), body.template());
      }
      var targetTemplate = preflighted;
      try {
        started =
            stores
                .channels()
                .flagged(
                    personId,
                    () ->
                        turns
                            .computers()
                            .createThreadAndStartInTx(
                                personId,
                                channelId,
                                body.runnerId(),
                                body.keepAlive(),
                                targetTemplate,
                                () ->
                                    ThreadCreation.createThread(
                                        stores.threads(),
                                        personId,
                                        channelId,
                                        body.clientId(),
                                        body.title(),
                                        body.text(),
                                        body.visibility(),
                                        body.mentions(),
                                        body.agent(),
                                        body.crossChannelScope(),
                                        body.refs(),
                                        body.template(),
                                        body.keepAlive())),
                    made -> made.value().id());
        break;
      } catch (ComputerStore.Changed changed) {
        if (attempt >= 1) {
          throw changed;
        }
      }
    }
    var result = started.answer();
    if (needsStart && result.created()) {
      turns.computers().scheduleThreadStart(result.value().id());
    }
    if (!result.value().agents().isEmpty() && result.value().last().seq() > 0) {
      turns.posted(result.value().id(), personId, false);
    }
    return started;
  }

  static void requireUsableRunner(
      MessagingRouter.Stores stores, ComputerMaker maker, String personId, String runnerId) {
    if (runnerId == null) {
      return;
    }
    if (RunnerStore.LOCAL_RUNNER_ID.equals(runnerId)) {
      if (!maker.localAvailable()) {
        throw new MessagingConflictException(
            "Local Incus is not available on this server.",
            "runner_id",
            "Choose a connected runner or enable local Incus.");
      }
      return;
    }
    stores.runners().requireUsableBy(personId, runnerId);
  }

  /**
   * Validates runner, template visibility, workspace entry, and host readiness outside any write
   * transaction. Returns the preflighted project slug, or {@code null} when the caller is not yet
   * an active member of the channel (so {@link #createAndBeginInTx} never bypasses preflight).
   */
  static TemplateViews.ResolvedTemplate preflight(
      MessagingRouter.Stores stores,
      ComputerMaker maker,
      ComputerStarts starts,
      String personId,
      String channelId,
      String runnerId,
      String template) {
    var cleanTemplate = template == null || template.isBlank() ? null : template.trim();
    var resolvedOpt =
        TemplateViews.resolveChannelTemplate(stores.db(), personId, channelId, cleanTemplate);
    if (resolvedOpt.isEmpty()) {
      return null;
    }
    var resolved = resolvedOpt.get();
    requireUsableRunner(stores, maker, personId, runnerId);
    var project = resolved.project();
    if (project == null || !maker.hasProject(project)) {
      throw new ComputerRefusal.NoEnvironment().toOwner();
    }
    var synthetic =
        new ComputerStore.Owned(
            "preflight",
            project,
            resolved.templateCurrent(),
            personId,
            null,
            null,
            null,
            runnerId,
            resolved.fromChannel());
    var place = new ComputerMaker.Place(project, "t-preflight");
    ComputerRefusal.entering(Actor.current(), synthetic, place, false)
        .ifPresent(
            refusal -> {
              throw refusal.toOwner();
            });
    ComputerRefusal.forReadiness(
            maker.readiness(project, runnerId),
            project,
            resolved.templateCurrent(),
            starts.isDefaultTemplateWarming())
        .ifPresent(
            refusal -> {
              throw refusal.toOwner();
            });
    return resolved;
  }

  static Created<ThreadStore.Thread> createAndBeginInTx(
      MessagingRouter.Stores stores,
      ComputerMaker maker,
      ComputerStarts starts,
      String personId,
      String runnerId,
      boolean keepAlive,
      TemplateViews.ResolvedTemplate preflighted,
      Supplier<Created<ThreadStore.Thread>> creator) {
    var created = creator.get();
    if (!created.created() || (runnerId == null && !keepAlive)) {
      return created;
    }
    var threadId = created.value().id();
    var owned = stores.computers().owned(personId, threadId, ComputerStarts.NOT_OWNER).value();
    var project = owned.project();
    if (project == null || !maker.hasProject(project)) {
      throw new ComputerRefusal.NoEnvironment().toOwner();
    }
    if (preflighted == null
        || !Objects.equals(preflighted.project(), project)
        || !Objects.equals(preflighted.templateCurrent(), owned.templateCurrent())) {
      throw new ComputerStore.Changed();
    }
    var names = ComputerRules.namesOf(project, threadId);
    if (names.isEmpty()) {
      throw new ComputerRefusal.NameTooLong().toOwner();
    }
    ComputerRefusal.entering(
            Actor.current(), owned, new ComputerMaker.Place(project, names.getFirst()), false)
        .ifPresent(
            refusal -> {
              throw refusal.toOwner();
            });
    stores
        .computers()
        .begin(
            personId,
            threadId,
            names,
            starts.getRunningCap(),
            true,
            runnerId,
            keepAlive ? Boolean.TRUE : null);
    var refreshed = stores.threads().thread(personId, threadId);
    return new Created<>(refreshed.value(), true, refreshed.seq());
  }
}
