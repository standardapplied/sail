/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.YamlUtil;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.Base64;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class MessagingLimitsTest {

  private Sqlite db;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void channelNameEnforcesPatternAndBounds() {
    assertEquals("a", MessagingLimits.requireChannelName("a"));
    assertEquals("0", MessagingLimits.requireChannelName("0"));
    var max = "a" + "b-".repeat(31) + "c";
    assertEquals(64, max.length());
    assertEquals(max, MessagingLimits.requireChannelName(max));

    var expected =
        "Channel name must be 1 to 64 lowercase letters, digits or hyphens starting with a letter"
            + " or digit.";
    for (var bad : List.of("", "-abc", "Abc", "a_b", "a b", "abc\n", "a".repeat(65))) {
      assertEquals(
          expected,
          assertThrows(
                  IllegalArgumentException.class, () -> MessagingLimits.requireChannelName(bad))
              .getMessage());
    }
    assertEquals(
        expected,
        assertThrows(IllegalArgumentException.class, () -> MessagingLimits.requireChannelName(null))
            .getMessage());
  }

  @Test
  void titleTextClientIdAndPageLimitEnforceBounds() {
    assertEquals("", MessagingLimits.requireTitle(null));
    assertEquals("", MessagingLimits.requireTitle(""));
    assertEquals("t".repeat(200), MessagingLimits.requireTitle("t".repeat(200)));
    assertEquals(
        "Thread title must be at most 200 characters.",
        assertThrows(
                IllegalArgumentException.class, () -> MessagingLimits.requireTitle("t".repeat(201)))
            .getMessage());

    assertEquals("x".repeat(16_000), MessagingLimits.requireText("x".repeat(16_000)));
    assertEquals(
        "Message text must not be blank.",
        assertThrows(IllegalArgumentException.class, () -> MessagingLimits.requireText(null))
            .getMessage());
    assertEquals(
        "Message text must not be blank.",
        assertThrows(IllegalArgumentException.class, () -> MessagingLimits.requireText(" \t\n "))
            .getMessage());
    assertEquals(
        "Message text must be at most 16000 characters.",
        assertThrows(
                IllegalArgumentException.class,
                () -> MessagingLimits.requireText("x".repeat(16_001)))
            .getMessage());

    var maxClient = "A".repeat(64);
    assertEquals(maxClient, MessagingLimits.requireClientId(maxClient));
    assertEquals("a.b_c-1", MessagingLimits.requireClientId("a.b_c-1"));
    var badClient = "Client id must be 1 to 64 letters, digits, dots, underscores or hyphens.";
    for (var bad : List.of("", "a b", "a/b", "a\n", "a".repeat(65))) {
      assertEquals(
          badClient,
          assertThrows(IllegalArgumentException.class, () -> MessagingLimits.requireClientId(bad))
              .getMessage());
    }
    assertEquals(
        badClient,
        assertThrows(IllegalArgumentException.class, () -> MessagingLimits.requireClientId(null))
            .getMessage());

    assertEquals("turn-1.a_b", MessagingLimits.requireTurnId("turn-1.a_b"));
    var badTurn = "Turn id must be 1 to 64 letters, digits, dots, underscores or hyphens.";
    for (var bad : List.of("", "a b", "a/b", "a\n", "a".repeat(65))) {
      assertEquals(
          badTurn,
          assertThrows(IllegalArgumentException.class, () -> MessagingLimits.requireTurnId(bad))
              .getMessage());
    }
    assertEquals(
        badTurn,
        assertThrows(IllegalArgumentException.class, () -> MessagingLimits.requireTurnId(null))
            .getMessage());

    assertEquals(50, MessagingLimits.requirePageLimit(null));
    assertEquals(1, MessagingLimits.requirePageLimit(1));
    assertEquals(100, MessagingLimits.requirePageLimit(100));
    var badLimit = "Page limit must be between 1 and 100.";
    for (var bad : List.of(0, -1, 101)) {
      assertEquals(
          badLimit,
          assertThrows(IllegalArgumentException.class, () -> MessagingLimits.requirePageLimit(bad))
              .getMessage());
    }
  }

  @Test
  void idsSeqsAndCapacitiesEnforceBounds() {
    var uuid = Ids.newId().toString();
    assertEquals(uuid, MessagingLimits.requireChannelId(uuid));
    assertEquals(uuid, MessagingLimits.requireThreadId(uuid));
    assertEquals(
        "Channel id must be a canonical UUID.",
        assertThrows(IllegalArgumentException.class, () -> MessagingLimits.requireChannelId("bad"))
            .getMessage());
    assertEquals(
        "Thread id must be a canonical UUID.",
        assertThrows(IllegalArgumentException.class, () -> MessagingLimits.requireThreadId(null))
            .getMessage());

    assertEquals("fde_abc123", MessagingLimits.requirePersonId("fde_abc123", "Person id"));
    assertEquals(uuid, MessagingLimits.requirePersonId(uuid, "Person id"));
    var badPerson =
        "Person id must be 1 to 64 letters, digits, underscores or hyphens starting with a letter"
            + " or digit.";
    for (var bad : List.of("", "_a", "-a", "a/b", "a".repeat(65))) {
      assertEquals(
          badPerson,
          assertThrows(
                  IllegalArgumentException.class,
                  () -> MessagingLimits.requirePersonId(bad, "Person id"))
              .getMessage());
    }
    assertEquals(
        badPerson,
        assertThrows(
                IllegalArgumentException.class,
                () -> MessagingLimits.requirePersonId(null, "Person id"))
            .getMessage());

    assertEquals(1L, MessagingLimits.requirePositiveSeq(1L, "seq"));
    assertEquals(
        "seq must be at least 1.",
        assertThrows(
                IllegalArgumentException.class, () -> MessagingLimits.requirePositiveSeq(0L, "seq"))
            .getMessage());

    MessagingLimits.requireMemberCapacity(999);
    assertEquals(
        "Channel members must not exceed 1000 active members.",
        assertThrows(
                IllegalArgumentException.class, () -> MessagingLimits.requireMemberCapacity(1_000))
            .getMessage());
  }

  @Test
  void previewClipsAt280CodePointsWithoutSplittingSurrogatePairs() {
    var emoji = "\uD83D\uDE00";
    var exact = "a".repeat(279) + emoji;
    assertEquals(exact, MessagingLimits.preview(exact));
    assertEquals(exact, MessagingLimits.preview(exact + "tail"));
    assertEquals(280, MessagingLimits.preview(emoji.repeat(300)).codePointCount(0, 560));
    assertEquals(emoji.repeat(280), MessagingLimits.preview(emoji.repeat(300)));
  }

  @Test
  void turnBoundsAndTruncateCharsRespectLimitsAndNeverSplitSurrogatePairs() {
    assertEquals(200_000, MessagingLimits.TURN_TEXT_MAX);
    assertEquals(200_000, MessagingLimits.AGENT_TEXT_MAX);
    assertEquals(500, MessagingLimits.TURN_WAITING_MAX);
    assertEquals(20_000, MessagingLimits.TURN_ITEMS_MAX);

    var emoji = "\uD83D\uDE00";
    assertEquals("abc", MessagingLimits.truncateChars("abc", 5));
    assertEquals("abc", MessagingLimits.truncateChars("abc", 3));
    assertEquals("ab", MessagingLimits.truncateChars("abc", 2));
    assertEquals("a", MessagingLimits.truncateChars("a" + emoji, 2));
    assertEquals("a" + emoji, MessagingLimits.truncateChars("a" + emoji + "z", 3));
    assertEquals("", MessagingLimits.truncateChars(emoji, 1));
  }

  @Test
  void messageIdRoundTripsAndRefusesAnythingNotCanonical() {
    var threadId = Ids.newId().toString();
    var id = new MessageId(threadId, 42L);
    var formatted = threadId + ".42";
    assertEquals(formatted, id.format());
    assertEquals(id, MessageId.parse(formatted));

    var invalid =
        "Message id must have the form <thread-id>.<seq> with a canonical UUID and positive"
            + " sequence number.";
    for (var bad :
        List.of(
            "",
            threadId,
            threadId + ".",
            threadId + ".0",
            threadId + ".01",
            threadId + ".-1",
            threadId + ".+1",
            threadId + ".1.2",
            threadId + ".9999999999999999999999999999",
            threadId.toUpperCase() + ".1",
            "not-a-uuid.1",
            "." + threadId)) {
      assertEquals(
          invalid,
          assertThrows(IllegalArgumentException.class, () -> MessageId.parse(bad)).getMessage());
    }
    assertEquals(
        invalid,
        assertThrows(IllegalArgumentException.class, () -> MessageId.parse(null)).getMessage());
    assertEquals(
        "Message seq must be at least 1.",
        assertThrows(IllegalArgumentException.class, () -> new MessageId(threadId, 0L))
            .getMessage());
    assertEquals(
        "Thread id must be a canonical UUID.",
        assertThrows(IllegalArgumentException.class, () -> new MessageId("bad", 1L)).getMessage());
  }

  @Test
  void pageTokenRoundTripsAndRefusesGarbageAndNonCanonicalEncoding() {
    for (var activity : List.of(1L, 42L, 9_876_543_210L, Long.MAX_VALUE)) {
      var token = PageToken.encode(activity);
      assertEquals(activity, PageToken.decode(token));
    }
    assertEquals(
        "Page token activity must be at least 1.",
        assertThrows(IllegalArgumentException.class, () -> PageToken.encode(0L)).getMessage());

    var padded = Base64.getUrlEncoder().encodeToString("1".getBytes(StandardCharsets.US_ASCII));
    var leadingZero =
        Base64.getUrlEncoder()
            .withoutPadding()
            .encodeToString("01".getBytes(StandardCharsets.US_ASCII));
    var overflow =
        Base64.getUrlEncoder()
            .withoutPadding()
            .encodeToString("999999999999999999999999999".getBytes(StandardCharsets.US_ASCII));
    var nonNumeric =
        Base64.getUrlEncoder()
            .withoutPadding()
            .encodeToString("abc".getBytes(StandardCharsets.US_ASCII));
    var invalid = "Page token must be a valid opaque cursor.";
    for (var bad : List.of("", "!!!", padded, leadingZero, overflow, nonNumeric)) {
      assertEquals(
          invalid,
          assertThrows(IllegalArgumentException.class, () -> PageToken.decode(bad)).getMessage());
    }
    assertEquals(
        invalid,
        assertThrows(IllegalArgumentException.class, () -> PageToken.decode(null)).getMessage());
  }

  @Test
  void streamLogPositionSurvivesLogTrimAndEnumsParseWireValues() {
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    assertEquals(0L, log.position());

    var at = Instant.parse("2026-12-08T01:02:03.456Z");
    var channelId = Ids.newId().toString();
    var first =
        log.append(
            StreamLog.Audience.person(channelId, null, "fde_a"),
            StreamLog.EventType.CHANNEL_ADDED,
            MessagingObjects.channelObject(
                new ChannelStore.Channel(channelId, "app", false, false, null)),
            at);
    var second =
        log.append(
            StreamLog.Audience.person(channelId, null, "fde_a"),
            StreamLog.EventType.CHANNEL_CHANGED,
            MessagingObjects.channelObject(
                new ChannelStore.Channel(channelId, "app", false, true, null)),
            at);
    assertEquals(1L, first);
    assertEquals(2L, second);
    assertEquals(2L, log.position());

    db.execute("DELETE FROM stream_events");
    assertEquals(2L, log.position(), "pruning stream_events never moves position backwards");

    var event =
        new StreamLog.Event(
            1L, channelId, null, "fde_a", StreamLog.EventType.CHANNEL_ADDED, "{}", at);
    assertEquals(StreamLog.EventType.CHANNEL_ADDED, event.type());
    assertEquals(
        Optional.of(StreamLog.EventType.MESSAGE_ADDED), StreamLog.EventType.of("message.added"));
    assertEquals(
        Optional.of(StreamLog.EventType.MESSAGE_CHANGED),
        StreamLog.EventType.of("message.changed"));
    assertEquals(Optional.empty(), StreamLog.EventType.of("bogus"));
    assertEquals(Optional.of(ChannelStore.MemberKind.AGENT), ChannelStore.MemberKind.of("agent"));
    assertEquals(
        Optional.of(ThreadStore.Visibility.RESTRICTED), ThreadStore.Visibility.of("restricted"));
    assertEquals(Optional.of(ThreadAgents.Direct.OWNER), ThreadAgents.Direct.of("owner"));
    assertEquals(
        Optional.of(ThreadAgents.Direct.PARTICIPANTS), ThreadAgents.Direct.of("participants"));
    assertEquals(Optional.empty(), ThreadAgents.Direct.of("bogus"));
    assertEquals(Optional.of(ThreadMessages.MessageKind.ASK), ThreadMessages.MessageKind.of("ask"));
    assertEquals(
        Optional.of(ThreadMessages.ReplyWhen.AFTER_THIS_STEP),
        ThreadMessages.ReplyWhen.of("after_this_step"));
    var msgNoText =
        new ThreadMessages.Message(
            new MessageId(Ids.newId().toString(), 1L),
            null,
            Ids.newId().toString(),
            1L,
            "fde_a",
            DateTimeUtils.ofMillis(1_000L),
            ThreadMessages.MessageKind.NOTE,
            null,
            null,
            null,
            null,
            null,
            null,
            null,
            0L);
    var encoded = YamlUtil.parseMap(YamlUtil.dumpJson(MessagingObjects.messageObject(msgNoText)));
    assertEquals(false, encoded.containsKey("client_id"));
    assertEquals(false, encoded.containsKey("text"));
    assertEquals(false, encoded.containsKey("mentions"));
    assertEquals(false, encoded.containsKey("turn_id"));
    assertEquals(false, encoded.containsKey("steps"));
    var msgWithMentions =
        new ThreadMessages.Message(
            new MessageId(Ids.newId().toString(), 2L),
            "c-1",
            Ids.newId().toString(),
            2L,
            "fde_a",
            DateTimeUtils.ofMillis(1_000L),
            ThreadMessages.MessageKind.TEXT,
            "hi",
            List.of("fde_b", "claude-code"),
            ThreadMessages.ReplyWhen.NOW,
            null,
            null,
            null,
            null,
            0L);
    var encodedWithMentions =
        YamlUtil.parseMap(YamlUtil.dumpJson(MessagingObjects.messageObject(msgWithMentions)));
    assertEquals(List.of("fde_b", "claude-code"), encodedWithMentions.get("mentions"));
    var stepsThreadId = Ids.newId().toString();
    var stepsMsg =
        new ThreadMessages.Message(
            new MessageId(stepsThreadId, 3L),
            null,
            stepsThreadId,
            3L,
            "claude-code",
            DateTimeUtils.ofMillis(2_000L),
            ThreadMessages.MessageKind.STEPS,
            "ignored",
            List.of(),
            null,
            4L,
            7L,
            19L,
            null,
            0L);
    var encodedSteps =
        YamlUtil.parseMap(YamlUtil.dumpJson(MessagingObjects.messageObject(stepsMsg)));
    assertEquals(stepsThreadId + ".4", encodedSteps.get("turn_id"));
    assertEquals(false, encodedSteps.containsKey("text"));
    assertEquals(Map.of("count", 7, "seconds", 19), encodedSteps.get("steps"));
    var clippedMsg =
        new ThreadMessages.Message(
            new MessageId(stepsThreadId, 4L),
            "c-clip",
            stepsThreadId,
            4L,
            "claude-code",
            DateTimeUtils.ofMillis(3_000L),
            ThreadMessages.MessageKind.TEXT,
            "cut",
            List.of(),
            null,
            4L,
            null,
            null,
            TurnItems.CLIPPED_DETAIL,
            0L);
    var encodedClipped =
        YamlUtil.parseMap(YamlUtil.dumpJson(MessagingObjects.messageObject(clippedMsg)));
    assertEquals(Boolean.TRUE, encodedClipped.get("clipped"));
    var threadNoClient =
        new ThreadStore.Thread(
            Ids.newId().toString(),
            null,
            channelId,
            "",
            ThreadStore.Visibility.CHANNEL,
            "fde_a",
            List.of("fde_a"),
            null,
            List.of(),
            ThreadAgents.Direct.PARTICIPANTS,
            0L,
            null,
            null,
            null,
            null,
            null,
            new ThreadStore.LastMessage(1L, "fde_a", "hi", at),
            0L,
            42L,
            at,
            false,
            null,
            0,
            null,
            null,
            false,
            null);
    var encodedThread =
        YamlUtil.parseMap(YamlUtil.dumpJson(MessagingObjects.threadObject(threadNoClient, false)));
    assertEquals(false, encodedThread.containsKey("client_id"));
    assertEquals(false, encodedThread.containsKey("last_read_seq"));
    assertEquals(false, encodedThread.containsKey("agent"));
    assertEquals(42, encodedThread.get("activity"));
    var threadKeys = List.copyOf(encodedThread.keySet());
    assertEquals(threadKeys.indexOf("last") + 1, threadKeys.indexOf("activity"));
    assertEquals(false, encodedThread.containsKey("turn"));
    assertEquals(false, encodedThread.containsKey("ask"));
    assertEquals(Map.of("kind", "none", "state", "none"), encodedThread.get("computer"));
    var codexThreadId = Ids.newId().toString();
    var threadWithCodex =
        new ThreadStore.Thread(
            codexThreadId,
            "tc-1",
            channelId,
            "Work",
            ThreadStore.Visibility.CHANNEL,
            "fde_a",
            List.of("fde_a"),
            "codex",
            List.of("codex"),
            ThreadAgents.Direct.PARTICIPANTS,
            2L,
            "codex",
            at,
            new ThreadStore.OpenAsk(new MessageId(codexThreadId, 3L), "fde_a", null, null),
            new ThreadStore.Computer(
                "acme",
                "t-00000009",
                ComputerStore.State.RUNNING,
                "v4",
                at,
                false,
                null,
                null,
                null,
                null,
                0,
                false),
            null,
            new ThreadStore.LastMessage(1L, "fde_a", "hi", at),
            1L,
            99L,
            at,
            false,
            null,
            0,
            null,
            null,
            false,
            null);
    var codexMap = MessagingObjects.threadObject(threadWithCodex, true);
    var codexKeys = List.copyOf(codexMap.keySet());
    assertEquals(
        codexKeys.indexOf("agent") + 1, codexKeys.indexOf("agents"), "agents follows agent");
    assertEquals(codexKeys.indexOf("agents") + 1, codexKeys.indexOf("turn"), "turn follows agents");
    assertEquals(codexKeys.indexOf("turn") + 1, codexKeys.indexOf("ask"), "ask follows turn");
    assertEquals(Map.of("message", codexThreadId + ".3", "to", "fde_a"), codexMap.get("ask"));
    var encodedCodexThread = YamlUtil.parseMap(YamlUtil.dumpJson(codexMap));
    assertEquals(99, encodedCodexThread.get("activity"));
    assertEquals(1, encodedCodexThread.get("last_read_seq"));
    assertEquals(codexKeys.indexOf("last") + 1, codexKeys.indexOf("activity"));
    assertEquals(codexKeys.indexOf("activity") + 1, codexKeys.indexOf("last_read_seq"));
    assertEquals(
        Map.of(
            "id",
            "codex",
            "for_person",
            "fde_a",
            "direct",
            "participants",
            "direct_effective",
            "owner"),
        encodedCodexThread.get("agent"));
    assertEquals(
        Map.of(
            "turn_id", codexThreadId + ".2", "agent", "codex", "since", DateTimeUtils.format(at)),
        encodedCodexThread.get("turn"));
    assertEquals(
        Map.of(
            "kind",
            "workspace",
            "state",
            "running",
            "template_version",
            "v4",
            "since",
            DateTimeUtils.format(at)),
        encodedCodexThread.get("computer"),
        "a thread with a computer says its state to everyone, naming no workspace");
    assertEquals(
        List.of(
            "kind",
            "state",
            "template_version",
            "since",
            "project",
            "workspace",
            "reason",
            "ended"),
        List.copyOf(
            MessagingObjects.ownComputerObject(
                    threadWithCodex.computer(),
                    "no pool",
                    new ComputerEnd(ComputerEnd.Verb.STOP, "busy"))
                .keySet()),
        "its owner is told which workspace it is, why it failed, and why an end left it unchanged");
    assertEquals(
        Map.of(
            "kind",
            "workspace",
            "state",
            "running",
            "template_version",
            "v4",
            "since",
            DateTimeUtils.format(at),
            "project",
            "acme",
            "workspace",
            "t-00000009"),
        MessagingObjects.ownComputerObject(threadWithCodex.computer(), null, null),
        "with no reason while it has none");
    var behind =
        new ThreadStore.Computer(
            "acme",
            "t-00000009",
            ComputerStore.State.STOPPED,
            "v4",
            at,
            false,
            "v5",
            null,
            null,
            null,
            0,
            false);
    assertEquals(
        List.of("kind", "state", "template_version", "template_current", "since"),
        List.copyOf(MessagingObjects.computerObject(behind).keySet()));
    assertEquals(
        Map.of(
            "kind",
            "workspace",
            "state",
            "stopped",
            "template_version",
            "v4",
            "template_current",
            "v5",
            "since",
            DateTimeUtils.format(at),
            "project",
            "acme",
            "workspace",
            "t-00000009"),
        MessagingObjects.ownComputerObject(behind, null, null),
        "one cloned from an older version than its channel's current one says both");
    var gone =
        new ThreadStore.Computer(
            "acme",
            "t-00000009",
            ComputerStore.State.GONE,
            "v4",
            at,
            false,
            "v5",
            null,
            null,
            null,
            0,
            false);
    assertEquals(
        Map.of("kind", "none", "state", "none"),
        MessagingObjects.computerObject(gone),
        "a computer that is gone is none");
    var shared =
        new ThreadStore.Computer(
            "acme",
            "try",
            ComputerStore.State.STOPPED,
            null,
            at,
            true,
            null,
            null,
            null,
            null,
            0,
            false);
    assertEquals(
        Map.of("kind", "workspace", "state", "stopped", "since", DateTimeUtils.format(at)),
        MessagingObjects.computerObject(shared),
        "one whose template version is not known says none");
    assertEquals(
        Map.of("kind", "none", "state", "none"),
        encodedThread.get("computer"),
        "a thread no turn ran in has no computer");
    var personMember =
        MessagingObjects.memberObject(
            ChannelMembership.basicMember(
                channelId, ChannelStore.MemberKind.PERSON, "fde_a", "Ada", "ada", false, null));
    assertEquals(false, personMember.containsKey("harness"));
    assertEquals(false, personMember.containsKey("asks_first"));
    assertEquals("ada", personMember.get("handle"));
    var agentMember =
        MessagingObjects.memberObject(
            ChannelMembership.basicMember(
                channelId,
                ChannelStore.MemberKind.AGENT,
                "claude-code",
                "Claude Code",
                "claude-code",
                false,
                "claude-code"));
    assertEquals("claude-code", agentMember.get("harness"));
    assertEquals("claude-code", agentMember.get("handle"));
    assertEquals(true, agentMember.get("asks_first"));
    var codexMember =
        MessagingObjects.memberObject(
            ChannelMembership.basicMember(
                channelId,
                ChannelStore.MemberKind.AGENT,
                "codex",
                "Codex CLI",
                "codex",
                false,
                "codex"));
    assertEquals(false, codexMember.get("asks_first"));

    var waitId = Ids.newId().toString();
    var withTask =
        threadWithCodex.withTask(
            new Task(
                Task.Stage.IN_PROGRESS,
                at.minusSeconds(60),
                "fde_a",
                null,
                "fde_b",
                at,
                List.of(waitId),
                new Task.Limit(1250L, 3600L)));
    var taskThreadMap = MessagingObjects.threadObject(withTask, true);
    var taskThreadKeys = List.copyOf(taskThreadMap.keySet());
    assertEquals(
        taskThreadKeys.indexOf("last_read_seq") + 1,
        taskThreadKeys.indexOf("task"),
        "task follows last_read_seq");
    assertEquals(
        taskThreadKeys.indexOf("task") + 1,
        taskThreadKeys.indexOf("computer"),
        "task precedes computer");
    assertEquals(
        Map.of(
            "stage",
            "in_progress",
            "stage_at",
            DateTimeUtils.format(at.minusSeconds(60)),
            "needs",
            "nobody",
            "accountable",
            "fde_a",
            "claimant",
            "fde_b",
            "claimed_at",
            DateTimeUtils.format(at),
            "waits_for",
            List.of(waitId),
            "limit",
            Map.of("usd", 12.5, "seconds", 3600L)),
        taskThreadMap.get("task"));
    assertEquals(false, encodedThread.containsKey("task"));

    var position = new PageToken.Position(2L, 1_765_000_000_123L, codexThreadId);
    var encodedPosition = PageToken.encodePosition(PageToken.Scope.BOARD, position);
    assertEquals(
        "2.1765000000123." + codexThreadId,
        new String(Base64.getUrlDecoder().decode(encodedPosition), StandardCharsets.US_ASCII));
    assertEquals(position, PageToken.decodePosition(PageToken.Scope.BOARD, encodedPosition));
    assertEquals(
        new PageToken.Position(0L, 0L, codexThreadId),
        PageToken.decodePosition(
            PageToken.Scope.BOARD,
            PageToken.encodePosition(
                PageToken.Scope.BOARD, new PageToken.Position(0L, 0L, codexThreadId))));
    var inboxPosition = new PageToken.Position(1L, 1_765_000_000_123L, codexThreadId);
    var inboxToken = PageToken.encodePosition(PageToken.Scope.INBOX, inboxPosition);
    assertEquals(
        "inbox.1.1765000000123." + codexThreadId,
        new String(Base64.getUrlDecoder().decode(inboxToken), StandardCharsets.US_ASCII));
    assertEquals(inboxPosition, PageToken.decodePosition(PageToken.Scope.INBOX, inboxToken));
    assertEquals(
        "Page token must be a valid opaque cursor.",
        assertThrows(
                IllegalArgumentException.class,
                () -> PageToken.decodePosition(PageToken.Scope.BOARD, inboxToken))
            .getMessage(),
        "a board refuses an inbox's cursor");
    assertThrows(
        IllegalArgumentException.class,
        () -> PageToken.decodePosition(PageToken.Scope.INBOX, encodedPosition),
        "an inbox refuses a board's cursor");
    assertThrows(
        IllegalArgumentException.class,
        () ->
            PageToken.encodePosition(
                PageToken.Scope.INBOX, new PageToken.Position(2L, 1L, codexThreadId)),
        "an inbox has no third order");
    for (var bad :
        List.of(
            "",
            "!!!",
            encodedPosition + "=",
            PageToken.encode(1L),
            board("4.1." + codexThreadId),
            board("02.1." + codexThreadId),
            board("2.01." + codexThreadId),
            board("2.-1." + codexThreadId),
            board("2.99999999999999999999." + codexThreadId),
            board("2.1.not-an-id"),
            board("2.1"))) {
      assertThrows(
          IllegalArgumentException.class,
          () -> PageToken.decodePosition(PageToken.Scope.BOARD, bad),
          bad);
    }
    assertThrows(
        IllegalArgumentException.class,
        () -> PageToken.decodePosition(PageToken.Scope.BOARD, null));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            PageToken.encodePosition(
                PageToken.Scope.BOARD, new PageToken.Position(-1L, 1L, codexThreadId)));
    assertThrows(
        IllegalArgumentException.class,
        () ->
            PageToken.encodePosition(
                PageToken.Scope.BOARD, new PageToken.Position(1L, -1L, codexThreadId)));
    assertThrows(IllegalArgumentException.class, () -> MessagingLimits.requireClaimToken("bad"));
    assertThrows(IllegalArgumentException.class, () -> MessagingLimits.requireLimitCents(0L));
    assertThrows(
        IllegalArgumentException.class,
        () -> MessagingLimits.requireLimitCents(MessagingLimits.TASK_LIMIT_CENTS_MAX + 1L));
    assertThrows(IllegalArgumentException.class, () -> MessagingLimits.requireLimitSeconds(0L));
    assertThrows(
        IllegalArgumentException.class,
        () -> MessagingLimits.requireLimitSeconds(MessagingLimits.TASK_LIMIT_SECONDS_MAX + 1L));
  }

  @Test
  void messagingAccessRequiresAnActiveTransactionOrReadSnapshot() {
    var access = new MessagingAccess(db);
    var expected =
        "Messaging access must be checked inside the read snapshot or write transaction it guards.";
    assertEquals(
        expected,
        assertThrows(
                IllegalStateException.class,
                () -> access.requireChannelMember("fde_a", Ids.newId().toString()))
            .getMessage());
    assertEquals(
        expected,
        assertThrows(
                IllegalStateException.class,
                () -> access.requireThreadAccess("fde_a", Ids.newId().toString()))
            .getMessage());
    assertEquals(
        expected,
        assertThrows(
                IllegalStateException.class,
                () -> access.requireThread("fde_a", Ids.newId().toString()))
            .getMessage());
    assertEquals(
        expected,
        assertThrows(
                IllegalStateException.class,
                () -> access.threadDirect("fde_a", Ids.newId().toString()))
            .getMessage());
  }

  private static String board(String text) {
    return Base64.getUrlEncoder()
        .withoutPadding()
        .encodeToString(text.getBytes(StandardCharsets.US_ASCII));
  }
}
