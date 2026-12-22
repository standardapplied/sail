/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.pty.PtyMessage;
import ai.singlr.sail.push.PushPayloads;
import ai.singlr.sail.store.DatabaseCatalog;
import ai.singlr.sail.store.InboxItem;
import ai.singlr.sail.store.ThreadStore;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.Optional;

/**
 * Deterministic {@code wire-next/} golden recordings for M2 (APNs push notifications): device
 * registration ({@code PUT}/{@code DELETE /v1/me/devices/{device_id}}) and one APNs header + JSON
 * payload example per notification kind.
 */
final class PushWireGoldens {

  private static final Instant AT = Instant.parse("2026-11-27T09:00:00Z");
  private static final String SAMPLE_TOKEN =
      "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
  private static final String CHANNEL_ID = "00000000-0000-7000-8000-000000000091";
  private static final String THREAD_ID = "00000000-0000-7000-8000-000000000092";
  private static final String INBOX_ID = "00000000-0000-7000-8000-000000000093";

  private PushWireGoldens() {}

  static void record(WireGoldensTest.Recorder recorder, String adaId) throws Exception {
    try (var fixture =
        MessagingServerFixture.start(
            new RateLimitGate(), new StreamHub(StreamHub.Limits.DEFAULT), () -> AT)) {
      fixture.skipDefaultRoutineSeed();
      recorder.pinId(new DatabaseCatalog(fixture.db()).id(), "00000000000000000000000000000001");
      var ada = fixture.addPinnedPerson(adaId, "ada", "Ada Lovelace", "member");

      recorder.record(
          fixture::send,
          "me-device-registered",
          "PUT",
          "/v1/me/devices/iphone-15-pro",
          ada.token(),
          Map.of(
              "platform",
              "ios",
              "token",
              SAMPLE_TOKEN,
              "environment",
              "production",
              "app",
              "sh.standardapplied.sail"));

      recorder.record(
          fixture::send,
          "me-device-deleted",
          "DELETE",
          "/v1/me/devices/iphone-15-pro",
          ada.token(),
          null);
    }

    recorder.recordDocument(
        "push-payload-approval",
        PushPayloads.goldenDocument(
            PushPayloads.inboxAlert(
                INBOX_ID,
                InboxItem.Kind.APPROVAL,
                THREAD_ID,
                CHANNEL_ID,
                "Chief of Staff",
                "Approve outbound post to 'Northwind renewal': Heads up: legal redlines are ready.",
                THREAD_ID + ".2",
                List.of("allow", "allow_always", "deny"),
                2L)));

    recorder.recordDocument(
        "push-payload-ask-choices",
        PushPayloads.goldenDocument(
            PushPayloads.inboxAlert(
                INBOX_ID,
                InboxItem.Kind.APPROVAL,
                THREAD_ID,
                CHANNEL_ID,
                "Release gate",
                "Proceed with canary rollout to 10% of workspaces?",
                THREAD_ID + ".3",
                List.of("allow", "deny"),
                2L)));

    recorder.recordDocument(
        "push-payload-ask-custom-choices",
        PushPayloads.goldenDocument(
            PushPayloads.inboxAlert(
                INBOX_ID,
                InboxItem.Kind.APPROVAL,
                THREAD_ID,
                CHANNEL_ID,
                "Deploy target",
                "Which environment should receive this release?",
                THREAD_ID + ".8",
                List.of("Staging", "Production"),
                2L)));

    recorder.recordDocument(
        "push-payload-ask",
        PushPayloads.goldenDocument(
            PushPayloads.inboxAlert(
                INBOX_ID,
                InboxItem.Kind.ASK,
                THREAD_ID,
                CHANNEL_ID,
                "Migrate staging DB",
                "Should I run the backfill on staging before production?",
                THREAD_ID + ".4",
                List.of(),
                2L)));

    recorder.recordDocument(
        "push-payload-mention",
        PushPayloads.goldenDocument(
            PushPayloads.inboxAlert(
                INBOX_ID,
                InboxItem.Kind.MENTION,
                THREAD_ID,
                CHANNEL_ID,
                "Q4 launch checklist",
                "@ada can you double-check the App Store screenshots?",
                THREAD_ID + ".7",
                List.of(),
                3L)));

    recorder.recordDocument(
        "push-payload-waits",
        PushPayloads.goldenDocument(
            PushPayloads.inboxAlert(
                INBOX_ID,
                InboxItem.Kind.WAITS,
                THREAD_ID,
                CHANNEL_ID,
                "Cut release 0.85",
                "Waits on you: Cut release 0.85",
                null,
                List.of(),
                1L)));

    recorder.recordDocument(
        "push-payload-agent-paused",
        PushPayloads.goldenDocument(
            PushPayloads.inboxAlert(
                INBOX_ID,
                InboxItem.Kind.AGENT_PAUSED,
                THREAD_ID,
                CHANNEL_ID,
                "Daily Standup",
                "Routine 'Daily Standup' paused after 3 consecutive failures.",
                null,
                List.of(),
                1L)));

    recorder.recordDocument(
        "push-payload-terminal-attention",
        PushPayloads.goldenDocument(
            PushPayloads.terminalAttention(
                THREAD_ID,
                "Fix the flaky upload test",
                "app-claude",
                "API server",
                new PtyMessage.Attention(
                    "blocked", "permission", "", "trust this folder", AT.toEpochMilli()),
                2L)));

    recorder.recordDocument(
        "push-payload-withdraw",
        PushPayloads.goldenDocument(
            PushPayloads.withdraw(
                PushPayloads.inboxCollapseId(INBOX_ID), THREAD_ID, INBOX_ID, null, 1L)));

    // M4: unified server-owned badge_count on GET /v1/me + personal badge.changed SSE frame
    var badgeNetwork =
        new SailApiServer.PrivateNetwork(
            Optional.empty(), Optional.empty(), Optional.empty(), personId -> 1L);
    try (var fixture =
        MessagingServerFixture.start(
            () -> AT, badgeNetwork, stores -> Environments.withoutEngine(stores))) {
      fixture.skipDefaultRoutineSeed();
      recorder.pinId(new DatabaseCatalog(fixture.db()).id(), "00000000000000000000000000000001");
      var ada = fixture.addPinnedPerson(adaId, "ada", "Ada Lovelace", "member");
      var bob =
          fixture.addPinnedPerson(
              "00000000-0000-7000-8000-000000000012", "bob", "Bob Smith", "member");
      var channel = fixture.stores().channels().createChannel(ada.id(), "c-eng-badge", "eng");
      fixture.stores().channels().addMember(ada.id(), channel.value().id(), bob.id());
      var thread =
          fixture
              .stores()
              .threads()
              .createThread(
                  bob.id(),
                  channel.value().id(),
                  "c-thr-badge",
                  "Release checklist",
                  "@ada ready to ship?",
                  ThreadStore.Visibility.CHANNEL,
                  List.of(ada.id()));
      recorder.pinId(channel.value().id(), CHANNEL_ID);
      recorder.pinId(thread.value().id(), THREAD_ID);

      recorder.record(fixture::send, "me-badge-count", "GET", "/v1/me", ada.token(), null);

      try (var stream = fixture.openStream("/v1/stream", ada.token())) {
        stream.live(Duration.ofSeconds(5));
        fixture.stores().streamLog().appendBadgeChanged(ada.id(), 2L, 1L, 1L, AT);
        var frame = stream.nextFrame(Duration.ofSeconds(5));
        recorder.recordFrame("stream-badge-changed", frame);
      }
    }
  }
}
