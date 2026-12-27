/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Ids;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.identity.Acting;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class ThreadStoreTest {

  private Sqlite db;
  private ChannelStore channels;
  private ThreadStore threads;
  private ThreadMessages threadMessages;
  private String ada;
  private String bob;
  private String admin;
  private String channelId;
  private Clock savedClock;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(Instant.parse("2026-12-08T12:00:00.000Z"), ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var fdes = new FdeStore(db);
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    threadMessages = new ThreadMessages(db, log);
    ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    admin = fdes.add("boss", "Boss", "boss@example.com", "admin").id();
    channelId = channels.createChannel(ada, "ch-1", "app").value().id();
    EnvironmentStoreTest.link(db, channelId, "app");
    channels.addMember(ada, channelId, bob);
    channels.addMember(ada, channelId, admin);
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  void createThreadCreatesThreadFirstMessageReadMarkAndBothEventsInOrder() {
    var longText = "a".repeat(279) + "\uD83D\uDE00" + "trailing";
    var createdResult = threads.createThread(ada, channelId, "tc-1", null, longText, null, null);
    assertTrue(createdResult.created());
    var created = createdResult.value();

    assertEquals("a".repeat(ThreadTitles.MAX_DERIVED_CHARS), created.title());
    assertEquals(ThreadStore.Visibility.CHANNEL, created.visibility());
    assertEquals(ada, created.ownerId());
    assertEquals(List.of(ada), created.participants());
    assertEquals(1L, created.last().seq());
    assertEquals(ada, created.last().authorId());
    assertEquals("a".repeat(279) + "\uD83D\uDE00", created.last().text());
    assertEquals(1L, created.lastReadSeq());

    var events = readEvents();
    var threadAdded = events.get(events.size() - 4);
    var messageAdded = events.get(events.size() - 3);
    assertEquals("counts.changed", events.get(events.size() - 2).get("type"));
    assertEquals("counts.changed", events.getLast().get("type"));
    assertEquals("thread.added", threadAdded.get("type"));
    assertNull(threadAdded.get("person_id"));
    assertEquals(created.id(), threadAdded.get("thread_id"));
    assertEquals("message.added", messageAdded.get("type"));
    assertNull(messageAdded.get("person_id"));
    assertEquals(created.id(), messageAdded.get("thread_id"));
    assertEquals(messageAdded.get("seq"), created.activity());

    var threadPayload = YamlUtil.parseMap((String) threadAdded.get("payload"));
    @SuppressWarnings("unchecked")
    var threadObj = (Map<String, Object>) threadPayload.get("object");
    assertFalse(
        threadObj.containsKey("last_read_seq"), "broadcast thread carries no last_read_seq");
    assertEquals(Map.of("kind", "none", "state", "none"), threadObj.get("computer"));

    var msgPayload = YamlUtil.parseMap((String) messageAdded.get("payload"));
    @SuppressWarnings("unchecked")
    var msgObj = (Map<String, Object>) msgPayload.get("object");
    assertEquals(created.id() + ".1", msgObj.get("id"));
    assertEquals(longText, msgObj.get("text"));
    assertEquals("tc-1", msgObj.get("client_id"));

    var eventsBeforeReplay = eventCount();
    var replayed =
        threads.createThread(
            ada, channelId, "tc-1", "", longText, ThreadStore.Visibility.CHANNEL, List.of());
    assertFalse(replayed.created());
    assertEquals(created, replayed.value());
    assertEquals(eventsBeforeReplay, eventCount());

    assertEquals(
        "Client id 'tc-1' was already used for another thread.",
        assertThrows(
                MessagingConflictException.class,
                () ->
                    threads.createThread(
                        ada,
                        channelId,
                        "tc-1",
                        "other",
                        longText,
                        ThreadStore.Visibility.CHANNEL,
                        List.of()))
            .getMessage());
    assertEquals(
        "Client id 'tc-1' was already used for another thread.",
        assertThrows(
                MessagingConflictException.class,
                () ->
                    threads.createThread(
                        ada,
                        channelId,
                        "tc-1",
                        "",
                        "a".repeat(279) + "\uD83D\uDE00" + "DIFFERENT",
                        ThreadStore.Visibility.CHANNEL,
                        List.of()))
            .getMessage());
    assertEquals(
        "Client id 'tc-1' was already used for another thread.",
        assertThrows(
                MessagingConflictException.class,
                () ->
                    threads.createThread(
                        ada,
                        channelId,
                        "tc-1",
                        "",
                        longText,
                        ThreadStore.Visibility.RESTRICTED,
                        List.of()))
            .getMessage());
    var bobs =
        threads.createThread(
            bob, channelId, "tc-1", "", longText, ThreadStore.Visibility.CHANNEL, List.of());
    assertTrue(
        bobs.created(), "a client id is its own person's: another's is no clash, and no hint");
    assertNotEquals(created.id(), bobs.value().id());
  }

  @Test
  void restrictedThreadIsInvisibleToAdminNonParticipantAndIndistinguishableFromUnknown() {
    var secret =
        threads
            .createThread(
                ada,
                channelId,
                "ts-1",
                "Private",
                "top secret",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    var unknown = Ids.newId().toString();

    assertEquals(List.of(), threads.threads(admin, channelId, null, null).value().threads());
    assertFalse(channels.me(admin).value().channels().getFirst().unread());

    var unknownMsg =
        assertThrows(
                MessagingNotFoundException.class,
                () -> threadMessages.messages(admin, unknown, null, null))
            .getMessage();
    assertEquals("Thread not found.", unknownMsg);
    assertEquals(
        unknownMsg,
        assertThrows(
                MessagingNotFoundException.class,
                () -> threadMessages.messages(admin, secret.id(), null, null))
            .getMessage());
    assertEquals(
        unknownMsg,
        assertThrows(
                MessagingNotFoundException.class,
                () ->
                    threadMessages.postMessage(
                        admin, secret.id(), "m1", "peek", ThreadMessages.ReplyWhen.NOW, List.of()))
            .getMessage());
    assertEquals(
        unknownMsg,
        assertThrows(
                MessagingNotFoundException.class,
                () -> threads.addParticipant(admin, secret.id(), admin))
            .getMessage());
    assertEquals(
        unknownMsg,
        assertThrows(
                MessagingNotFoundException.class,
                () -> threads.removeParticipant(admin, secret.id(), ada))
            .getMessage());
    assertEquals(
        unknownMsg,
        assertThrows(
                MessagingNotFoundException.class, () -> channels.readThread(admin, secret.id(), 1L))
            .getMessage());
    assertEquals(
        unknownMsg,
        assertThrows(
                MessagingNotFoundException.class,
                () -> channels.readThread(admin, secret.id(), 99L))
            .getMessage());
  }

  @Test
  void participantsCanBeAddedAndRemovedWithEventsOwnerGuardAndNonMemberRefusal() {
    var outsider = new FdeStore(db).add("outsider", "Out", null, "member").id();
    var secret =
        threads
            .createThread(
                ada,
                channelId,
                "ts-1",
                "Private",
                "secret",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();

    assertEquals(
        "Person '" + outsider + "' is not a current member of the channel.",
        assertThrows(
                IllegalArgumentException.class,
                () -> threads.addParticipant(ada, secret.id(), outsider))
            .getMessage());

    var eventsBeforeAdd = eventCount();
    var withBob = threads.addParticipant(ada, secret.id(), bob);
    var expectedParticipants = Stream.of(ada, bob).sorted().toList();
    assertEquals(expectedParticipants, withBob.value().participants());
    assertEquals(eventsBeforeAdd + 3, eventCount());

    var eventsAfterAdd = readEvents();
    var threadChanged = eventsAfterAdd.get(eventsAfterAdd.size() - 3);
    var threadAddedForBob = eventsAfterAdd.get(eventsAfterAdd.size() - 2);
    assertEquals("counts.changed", eventsAfterAdd.getLast().get("type"));
    assertEquals("thread.changed", threadChanged.get("type"));
    assertNull(threadChanged.get("person_id"));
    assertEquals("thread.added", threadAddedForBob.get("type"));
    assertEquals(bob, threadAddedForBob.get("person_id"));

    threads.addParticipant(ada, secret.id(), bob);
    assertEquals(
        eventsBeforeAdd + 3, eventCount(), "adding an existing participant writes nothing");

    assertEquals(
        "Cannot remove the owner of a thread.",
        assertThrows(
                MessagingConflictException.class,
                () -> threads.removeParticipant(bob, secret.id(), ada))
            .getMessage());

    var eventsBeforeRemove = eventCount();
    var withoutBob = threads.removeParticipant(ada, secret.id(), bob);
    assertEquals(List.of(ada), withoutBob.value().participants());
    assertEquals(eventsBeforeRemove + 3, eventCount());

    var eventsAfterRemove = readEvents();
    assertEquals("thread.changed", eventsAfterRemove.get(eventsAfterRemove.size() - 3).get("type"));
    assertEquals("thread.removed", eventsAfterRemove.get(eventsAfterRemove.size() - 2).get("type"));
    assertEquals(bob, eventsAfterRemove.get(eventsAfterRemove.size() - 2).get("person_id"));
    assertEquals("counts.changed", eventsAfterRemove.getLast().get("type"));
    assertEquals(bob, eventsAfterRemove.getLast().get("person_id"));

    threads.removeParticipant(ada, secret.id(), bob);
    assertEquals(
        eventsBeforeRemove + 3, eventCount(), "removing absent participant writes nothing");

    assertEquals(
        "Thread not found.",
        assertThrows(
                MessagingNotFoundException.class,
                () -> threadMessages.messages(bob, secret.id(), null, null))
            .getMessage());

    threads.addParticipant(ada, secret.id(), bob);
    channels.readThread(bob, secret.id(), 1L);
    threads.removeParticipant(ada, secret.id(), bob);
    threads.addParticipant(ada, secret.id(), bob);
    @SuppressWarnings("unchecked")
    var reAddedObj =
        (Map<String, Object>)
            YamlUtil.parseMap((String) readEvents().getLast().get("payload")).get("object");
    assertEquals(1, reAddedObj.get("last_read_seq"));

    var open =
        threads
            .createThread(
                ada, channelId, "to-1", "Open", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var eventsOpen = eventCount();
    threads.addParticipant(ada, open.id(), bob);
    assertEquals(eventsOpen + 1, eventCount(), "open thread emits thread.changed only");
    threads.removeParticipant(ada, open.id(), bob);
    assertEquals(eventsOpen + 2, eventCount(), "open thread removal emits thread.changed only");
  }

  @Test
  void threadsAndMessagesPaginateNewestFirstWithExactTokens() {
    var t1 =
        threads
            .createThread(
                ada, channelId, "t1", "One", "one", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var t2 =
        threads
            .createThread(
                ada, channelId, "t2", "Two", "two", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var t3 =
        threads
            .createThread(
                ada, channelId, "t3", "Three", "three", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    threadMessages.postMessage(
        bob, t1.id(), "bump", "bumped to top", ThreadMessages.ReplyWhen.NOW, List.of());

    var p1 = threads.threads(ada, channelId, null, 2);
    assertEquals(
        List.of(t1.id(), t3.id()),
        p1.value().threads().stream().map(ThreadStore.Thread::id).toList());
    assertTrue(p1.value().nextToken().isPresent());

    var p2 = threads.threads(ada, channelId, p1.value().nextToken().orElseThrow(), 2);
    assertEquals(
        List.of(t2.id()), p2.value().threads().stream().map(ThreadStore.Thread::id).toList());
    assertEquals(Optional.empty(), p2.value().nextToken());

    var exactFit = threads.threads(ada, channelId, null, 3);
    assertEquals(3, exactFit.value().threads().size());
    assertEquals(Optional.empty(), exactFit.value().nextToken());

    threadMessages.postMessage(
        ada, t1.id(), "m3", "three", ThreadMessages.ReplyWhen.NOW, List.of());
    threadMessages.postMessage(ada, t1.id(), "m4", "four", ThreadMessages.ReplyWhen.NOW, List.of());

    var mp1 = threadMessages.messages(ada, t1.id(), null, 2);
    assertEquals(
        List.of(4L, 3L), mp1.value().messages().stream().map(ThreadMessages.Message::seq).toList());

    var mp2 = threadMessages.messages(ada, t1.id(), 3L, 2);
    assertEquals(
        List.of(2L, 1L), mp2.value().messages().stream().map(ThreadMessages.Message::seq).toList());

    assertEquals(
        new ThreadMessages.MessagePage(List.of(), 4L),
        threadMessages.messages(ada, t1.id(), 1L, 10).value());
    assertEquals(
        "Page token must be a valid opaque cursor.",
        assertThrows(
                IllegalArgumentException.class,
                () -> threads.threads(ada, channelId, "not-valid-token", 10))
            .getMessage());
    assertEquals(
        "before_seq must be at least 1.",
        assertThrows(
                IllegalArgumentException.class, () -> threadMessages.messages(ada, t1.id(), 0L, 10))
            .getMessage());
  }

  @Test
  void unreadDerivationCoversOwnPostOtherPostThreadReadChannelReadAndRestrictedAdd() {
    var t1 =
        threads
            .createThread(
                ada, channelId, "t1", "One", "from ada", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    assertFalse(unreadFor(ada), "creator's own thread is already read");
    assertTrue(unreadFor(bob), "another member sees the new thread as unread");

    threadMessages.postMessage(
        ada, t1.id(), "m2", "second from ada", ThreadMessages.ReplyWhen.NOW, List.of());
    assertFalse(unreadFor(ada), "own post does not mark channel unread for author");
    assertTrue(unreadFor(bob));

    var t2 =
        threads
            .createThread(
                ada, channelId, "t2", "Two", "another", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    assertEquals(
        "Read seq must be between 1 and 2.",
        assertThrows(IllegalArgumentException.class, () -> channels.readThread(bob, t1.id(), 3L))
            .getMessage());

    var partial = channels.readThread(bob, t1.id(), 1L);
    assertEquals(1L, partial.value().thread().lastReadSeq());
    assertTrue(unreadFor(bob), "partial read keeps channel unread");

    var eventsBeforeBackwards = eventCount();
    var same = channels.readThread(bob, t1.id(), 1L);
    assertEquals(1L, same.value().thread().lastReadSeq());
    assertEquals(eventsBeforeBackwards, eventCount(), "re-reading same seq writes nothing");

    var fullT1 = channels.readThread(bob, t1.id(), 2L);
    assertEquals(2L, fullT1.value().thread().lastReadSeq());
    assertTrue(unreadFor(bob), "t2 is still unread");

    var eventsAfterFull = readEvents();
    var lastEvent = eventsAfterFull.get(eventsAfterFull.size() - 2);
    assertEquals("counts.changed", eventsAfterFull.getLast().get("type"));
    assertEquals("thread.read", lastEvent.get("type"));
    assertEquals(bob, lastEvent.get("person_id"));
    @SuppressWarnings("unchecked")
    var readObj =
        (Map<String, Object>) YamlUtil.parseMap((String) lastEvent.get("payload")).get("object");
    assertEquals(2, readObj.get("last_read_seq"));

    var eventsBeforeLower = eventCount();
    assertEquals(2L, channels.readThread(bob, t1.id(), 1L).value().thread().lastReadSeq());
    assertEquals(eventsBeforeLower, eventCount(), "readThread never moves backwards");

    channels.readThread(bob, t2.id(), 1L);
    assertFalse(unreadFor(bob), "reading the last unread thread clears channel unread");

    var secret =
        threads
            .createThread(
                ada,
                channelId,
                "t3",
                "Secret",
                "hidden",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    assertFalse(unreadFor(bob), "restricted thread bob cannot see does not mark channel unread");

    threads.addParticipant(ada, secret.id(), bob);
    assertTrue(unreadFor(bob), "a restricted thread bob is added to is unread for him");

    channels.readChannel(bob, channelId, ChannelStoreTest.position(db));
    assertFalse(unreadFor(bob), "readChannel clears unread including the restricted thread");
  }

  @Test
  void anOwnerWhoNoLongerSeesTheirRestrictedThreadIsNotHandedItByARetry() {
    var secret =
        threads
            .createThread(
                ada, channelId, "s1", "Plan", "open", ThreadStore.Visibility.RESTRICTED, List.of())
            .value();
    threads.addParticipant(ada, secret.id(), bob);
    channels.removeMember(ada, channelId, ada);
    threadMessages.postMessage(
        bob, secret.id(), "m2", "after ada left", ThreadMessages.ReplyWhen.NOW, List.of());
    channels.addMember(bob, channelId, ada);

    assertEquals(
        "Client id 's1' was already used for another thread.",
        assertThrows(
                MessagingConflictException.class,
                () ->
                    threads.createThread(
                        ada,
                        channelId,
                        "s1",
                        "Plan",
                        "open",
                        ThreadStore.Visibility.RESTRICTED,
                        List.of()))
            .getMessage());
  }

  @Test
  void aTextOrTitleWithANulIsRefusedBeforeItIsStoredCut() {
    assertEquals(
        "Message text must not hold a NUL character.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    threads.createThread(
                        ada,
                        channelId,
                        "n1",
                        "",
                        "hi\0there",
                        ThreadStore.Visibility.CHANNEL,
                        List.of()))
            .getMessage());
    assertEquals(
        "Thread title must not hold a NUL character.",
        assertThrows(
                IllegalArgumentException.class,
                () ->
                    threads.createThread(
                        ada,
                        channelId,
                        "n2",
                        "a\0b",
                        "hi",
                        ThreadStore.Visibility.CHANNEL,
                        List.of()))
            .getMessage());
  }

  @Test
  void aMemberWhoLeftNoLongerReadsOrWritesTheChannelsThreads() {
    var open =
        threads
            .createThread(
                ada, channelId, "t1", "Open", "hello", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    threadMessages.messages(bob, open.id(), null, null);
    channels.removeMember(ada, channelId, bob);

    assertEquals(
        "Thread not found.",
        assertThrows(
                MessagingNotFoundException.class,
                () -> threadMessages.messages(bob, open.id(), null, null))
            .getMessage());
    assertEquals(
        "Thread not found.",
        assertThrows(
                MessagingNotFoundException.class,
                () ->
                    threadMessages.postMessage(
                        bob, open.id(), "m", "still here", ThreadMessages.ReplyWhen.NOW, List.of()))
            .getMessage());
    assertEquals(
        "Thread not found.",
        assertThrows(MessagingNotFoundException.class, () -> channels.readThread(bob, open.id(), 1))
            .getMessage());
  }

  @Test
  void aRestrictedThreadSomeoneIsAddedToIsUnreadForThemWhateverTheyReadBefore() {
    var secret =
        threads
            .createThread(
                ada,
                channelId,
                "t1",
                "Secret",
                "hidden",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    var open =
        threads
            .createThread(
                ada, channelId, "t2", "Open", "hello", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    channels.readChannel(bob, channelId, ChannelStoreTest.position(db));
    channels.readThread(bob, open.id(), 1);
    assertFalse(unreadFor(bob));

    threads.addParticipant(ada, secret.id(), bob);

    assertTrue(unreadFor(bob), "the thread is older than everything bob has read, and unread");
    assertFalse(unreadFor(ada), "nothing became unread for one who was already in it");
    var seen =
        threads.threads(bob, channelId, null, null).value().threads().stream()
            .filter(thread -> thread.id().equals(secret.id()))
            .findFirst()
            .orElseThrow();
    assertEquals(0L, seen.lastReadSeq(), "reading the channel never marked what bob could not see");
  }

  @Test
  void whatAMarkCoveredOfARestrictedThreadIsKeptWhenTheParticipationEnds() {
    var secret =
        threads
            .createThread(
                ada, channelId, "t1", "Secret", "one", ThreadStore.Visibility.RESTRICTED, List.of())
            .value();
    threadMessages.postMessage(
        ada, secret.id(), "m2", "two", ThreadMessages.ReplyWhen.NOW, List.of());
    threads.addParticipant(ada, secret.id(), bob);
    threads.addParticipant(ada, secret.id(), admin);
    channels.readChannel(bob, channelId, ChannelStoreTest.position(db));
    channels.readChannel(admin, channelId, ChannelStoreTest.position(db));

    threads.removeParticipant(ada, secret.id(), bob);
    channels.removeMember(admin, channelId, admin);
    threadMessages.postMessage(
        ada, secret.id(), "m3", "three", ThreadMessages.ReplyWhen.NOW, List.of());
    channels.addMember(ada, channelId, admin);
    threads.addParticipant(ada, secret.id(), bob);
    threads.addParticipant(ada, secret.id(), admin);

    for (var person : List.of(bob, admin)) {
      var seen =
          threads.threads(person, channelId, null, null).value().threads().stream()
              .filter(thread -> thread.id().equals(secret.id()))
              .findFirst()
              .orElseThrow();
      assertEquals(2L, seen.lastReadSeq(), "the two they had read stay read; the third is new");
    }
  }

  @Test
  void addingSomeoneToARestrictedThreadLeavesItReadForOneWhoReadItThroughTheirMark() {
    var secret =
        threads
            .createThread(
                ada, channelId, "t1", "Secret", "one", ThreadStore.Visibility.RESTRICTED, List.of())
            .value();
    threads.addParticipant(ada, secret.id(), bob);
    channels.readChannel(bob, channelId, ChannelStoreTest.position(db));
    assertFalse(unreadFor(bob));

    threads.addParticipant(ada, secret.id(), admin);

    assertFalse(unreadFor(bob), "the thread rose in the list and holds nothing new for bob");
    assertTrue(unreadFor(admin));
  }

  @Test
  void someoneWhoOnlyPostsLeavesNothingForTheUnreadCheckToWalk() {
    for (var number = 1; number <= 3; number++) {
      threads.createThread(
          ada,
          channelId,
          "t" + number,
          "",
          "post " + number,
          ThreadStore.Visibility.CHANNEL,
          List.of());
    }
    var newest =
        db.queryOne("SELECT MAX(activity) FROM threads", row -> row.integer(0)).orElseThrow();

    assertEquals(
        newest,
        db.queryOne(
                "SELECT unread_above FROM channel_members WHERE member_id = ?",
                row -> row.integer(0),
                ada)
            .orElseThrow());
    assertTrue(
        db.queryOne(
                    "SELECT unread_above FROM channel_members WHERE member_id = ?",
                    row -> row.integer(0),
                    bob)
                .orElseThrow()
            < newest,
        "bob has read none of them: his mark is where he joined");
  }

  @Test
  void thePositionStaysWhereItWasWhenTheLogIsEmptied() {
    threads.createThread(
        ada, channelId, "t1", "", "hello", ThreadStore.Visibility.CHANNEL, List.of());
    var before = channels.me(ada).seq();

    db.execute("DELETE FROM stream_events");

    assertEquals(before, channels.me(ada).seq());
  }

  @Test
  void threadReadsSingleVisibleThreadWithCallerReadStateAndRefusesInaccessible() {
    var outsider = new FdeStore(db).add("outsider", "Outsider", null, "member").id();
    var open =
        threads
            .createThread(
                ada,
                channelId,
                "t-open",
                "Open",
                "first",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    threadMessages.postMessage(
        ada, open.id(), "m2", "second", ThreadMessages.ReplyWhen.NOW, List.of());
    channels.readThread(bob, open.id(), 1L);

    var pos = channels.me(ada).seq();
    var adaView = threads.thread(ada, open.id());
    assertEquals(pos, adaView.seq());
    assertEquals(open.id(), adaView.value().id());
    assertEquals(2L, adaView.value().last().seq());
    assertEquals(2L, adaView.value().lastReadSeq());

    var bobView = threads.thread(bob, open.id());
    assertEquals(pos, bobView.seq());
    assertEquals(open.id(), bobView.value().id());
    assertEquals(1L, bobView.value().lastReadSeq());

    var secret =
        threads
            .createThread(
                ada,
                channelId,
                "t-secret",
                "Secret",
                "shh",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    var unknown = Ids.newId().toString();
    assertEquals(
        "Thread not found.",
        assertThrows(MessagingNotFoundException.class, () -> threads.thread(ada, unknown))
            .getMessage());
    assertEquals(
        "Thread not found.",
        assertThrows(MessagingNotFoundException.class, () -> threads.thread(outsider, open.id()))
            .getMessage());
    assertEquals(
        "Thread not found.",
        assertThrows(MessagingNotFoundException.class, () -> threads.thread(admin, secret.id()))
            .getMessage());

    channels.removeMember(ada, channelId, bob);
    assertEquals(
        "Thread not found.",
        assertThrows(MessagingNotFoundException.class, () -> threads.thread(bob, open.id()))
            .getMessage());
  }

  @Test
  void activityEqualsEventIdThatLastMovedTheThread() {
    Acting.as(
        "ada",
        () ->
            new ProjectStore(db)
                .upsert(
                    TestDefinitions.yaml(
                        """
                        name: app
                        agent:
                          type: claude-code
                          install: [claude-code]
                        """)));
    var published = new ArrayList<StreamLog.Event>();
    var listeningLog = new StreamLog(db, (event, audience) -> published.add(event));
    var listeningThreads = new ThreadStore(db, listeningLog);
    var listeningMessages = new ThreadMessages(db, listeningLog);
    var listeningAgents = new ThreadAgents(db, listeningLog);

    published.clear();
    var open =
        listeningThreads
            .createThread(
                ada,
                channelId,
                "a-open",
                "Open",
                "first",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    assertEquals(4, published.size());
    var openAdded = published.get(0);
    var openFirstMsg = published.get(1);
    assertEquals(StreamLog.EventType.COUNTS_CHANGED, published.get(2).type());
    assertEquals(StreamLog.EventType.COUNTS_CHANGED, published.get(3).type());
    assertEquals(StreamLog.EventType.THREAD_ADDED, openAdded.type());
    assertEquals(StreamLog.EventType.MESSAGE_ADDED, openFirstMsg.type());
    assertEquals(openAdded.seq(), objectActivity(openAdded));
    assertTrue(openFirstMsg.seq() > openAdded.seq());
    var openCreateMsgSeq = openFirstMsg.seq();
    assertEquals(openCreateMsgSeq, open.activity());
    assertEquals(openCreateMsgSeq, listeningThreads.thread(ada, open.id()).value().activity());
    assertEquals(
        openCreateMsgSeq,
        listeningThreads
            .threads(ada, channelId, null, null)
            .value()
            .threads()
            .getFirst()
            .activity());

    published.clear();
    listeningMessages.postMessage(
        ada, open.id(), "a-m2", "second", ThreadMessages.ReplyWhen.NOW, List.of());
    assertEquals(1, published.size());
    assertEquals(StreamLog.EventType.MESSAGE_ADDED, published.getFirst().type());
    var openPostSeq = published.getFirst().seq();
    assertEquals(openPostSeq, listeningThreads.thread(ada, open.id()).value().activity());

    published.clear();
    var openWithBob = listeningThreads.addParticipant(ada, open.id(), bob);
    assertEquals(1, published.size());
    assertEquals(StreamLog.EventType.THREAD_CHANGED, published.getFirst().type());
    assertEquals(openPostSeq, openWithBob.value().activity());
    assertEquals(openPostSeq, objectActivity(published.getFirst()));
    assertEquals(
        openPostSeq,
        listeningThreads.thread(ada, open.id()).value().activity(),
        "addParticipant on a channel-visible thread does not move activity");

    published.clear();
    var openWithoutBob = listeningThreads.removeParticipant(ada, open.id(), bob);
    assertEquals(1, published.size());
    assertEquals(StreamLog.EventType.THREAD_CHANGED, published.getFirst().type());
    assertEquals(openPostSeq, openWithoutBob.value().activity());
    assertEquals(openPostSeq, objectActivity(published.getFirst()));
    assertEquals(
        openPostSeq,
        listeningThreads.thread(ada, open.id()).value().activity(),
        "removeParticipant on a channel-visible thread does not move activity");

    published.clear();
    var openWithAgent = listeningAgents.addAgent(ada, open.id(), "claude-code");
    assertEquals(1, published.size());
    assertEquals(StreamLog.EventType.THREAD_CHANGED, published.getFirst().type());
    assertEquals(openPostSeq, openWithAgent.value().activity());
    assertEquals(openPostSeq, objectActivity(published.getFirst()));
    assertEquals(openPostSeq, listeningThreads.thread(ada, open.id()).value().activity());

    published.clear();
    var openDirect = listeningAgents.setDirect(ada, open.id(), ThreadAgents.Direct.PARTICIPANTS);
    assertEquals(1, published.size());
    assertEquals(StreamLog.EventType.THREAD_CHANGED, published.getFirst().type());
    assertEquals(openPostSeq, openDirect.value().activity());
    assertEquals(openPostSeq, objectActivity(published.getFirst()));
    assertEquals(openPostSeq, listeningThreads.thread(ada, open.id()).value().activity());

    published.clear();
    var openWithoutAgent = listeningAgents.removeAgent(ada, open.id(), "claude-code");
    assertEquals(1, published.size());
    assertEquals(StreamLog.EventType.THREAD_CHANGED, published.getFirst().type());
    assertEquals(openPostSeq, openWithoutAgent.value().activity());
    assertEquals(openPostSeq, objectActivity(published.getFirst()));
    assertEquals(openPostSeq, listeningThreads.thread(ada, open.id()).value().activity());

    published.clear();
    var openRead = new ChannelStore(db, listeningLog).readThread(bob, open.id(), 2L);
    assertEquals(2, published.size());
    assertEquals(StreamLog.EventType.THREAD_READ, published.getFirst().type());
    assertEquals(StreamLog.EventType.COUNTS_CHANGED, published.get(1).type());
    assertEquals(openPostSeq, openRead.value().thread().activity());
    assertEquals(openPostSeq, objectActivity(published.getFirst()));
    assertEquals(openPostSeq, listeningThreads.thread(bob, open.id()).value().activity());

    published.clear();
    var secret =
        listeningThreads
            .createThread(
                ada,
                channelId,
                "a-sec",
                "Secret",
                "shh",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    assertEquals(2, published.size());
    assertEquals(StreamLog.EventType.THREAD_ADDED, published.get(0).type());
    assertEquals(StreamLog.EventType.MESSAGE_ADDED, published.get(1).type());
    assertEquals(published.get(0).seq(), objectActivity(published.get(0)));
    assertTrue(published.get(1).seq() > published.get(0).seq());
    assertEquals(published.get(1).seq(), secret.activity());
    assertEquals(
        published.get(1).seq(), listeningThreads.thread(ada, secret.id()).value().activity());

    published.clear();
    var secretWithBob = listeningThreads.addParticipant(ada, secret.id(), bob);
    assertEquals(3, published.size());
    var sharedChanged = published.get(0);
    var personalAdded = published.get(1);
    assertEquals(StreamLog.EventType.COUNTS_CHANGED, published.get(2).type());
    assertEquals(StreamLog.EventType.THREAD_CHANGED, sharedChanged.type());
    assertNull(sharedChanged.personId());
    assertEquals(StreamLog.EventType.THREAD_ADDED, personalAdded.type());
    assertEquals(bob, personalAdded.personId());
    assertEquals(sharedChanged.seq() + 1L, personalAdded.seq());
    assertEquals(sharedChanged.seq(), objectActivity(sharedChanged));
    assertEquals(sharedChanged.seq(), objectActivity(personalAdded));
    assertEquals(sharedChanged.seq(), secretWithBob.value().activity());
    assertEquals(sharedChanged.seq(), listeningThreads.thread(ada, secret.id()).value().activity());
    assertEquals(sharedChanged.seq(), listeningThreads.thread(bob, secret.id()).value().activity());
    assertEquals(
        sharedChanged.seq(),
        listeningThreads
            .threads(bob, channelId, null, null)
            .value()
            .threads()
            .getFirst()
            .activity());

    published.clear();
    var secretWithoutBob = listeningThreads.removeParticipant(ada, secret.id(), bob);
    assertEquals(3, published.size());
    assertEquals(StreamLog.EventType.THREAD_CHANGED, published.get(0).type());
    assertEquals(StreamLog.EventType.THREAD_REMOVED, published.get(1).type());
    assertEquals(StreamLog.EventType.COUNTS_CHANGED, published.get(2).type());
    assertEquals(sharedChanged.seq(), secretWithoutBob.value().activity());
    assertEquals(sharedChanged.seq(), objectActivity(published.get(0)));
    assertEquals(sharedChanged.seq(), objectActivity(published.get(1)));
    assertEquals(
        sharedChanged.seq(),
        listeningThreads.thread(ada, secret.id()).value().activity(),
        "removeParticipant on a restricted thread does not move activity");

    published.clear();
    listeningMessages.postMessage(
        ada, secret.id(), "a-sm2", "reply", ThreadMessages.ReplyWhen.NOW, List.of("claude-code"));
    assertEquals(2, published.size());
    assertEquals(StreamLog.EventType.MESSAGE_ADDED, published.get(0).type());
    assertEquals(StreamLog.EventType.THREAD_CHANGED, published.get(1).type());
    assertEquals(published.get(0).seq(), objectActivity(published.get(1)));
    assertEquals(
        published.get(0).seq(), listeningThreads.thread(ada, secret.id()).value().activity());

    var threadEvents = List.of("thread.added", "thread.changed", "thread.removed", "thread.read");
    var checked = 0;
    for (var event : readEvents()) {
      if (threadEvents.contains(event.get("type"))) {
        checked++;
        @SuppressWarnings("unchecked")
        var object =
            (Map<String, Object>) YamlUtil.parseMap((String) event.get("payload")).get("object");
        assertTrue(object.containsKey("activity"), "missing activity on " + event.get("type"));
        assertTrue(
            ((Number) object.get("activity")).longValue() > 0L,
            "activity must be positive on " + event.get("type"));
      }
    }
    assertTrue(checked > 0);
  }

  @Test
  void threadStateMatchesClientPrecedenceAndVocabulary() {
    var now = Instant.parse("2026-11-11T09:00:00Z");
    var last = new ThreadStore.LastMessage(1L, ada, "hi", now);
    var doneTask = new Task(Task.Stage.DONE, now, ada, null, null, null, List.of(), null);
    var inProgressTask =
        new Task(Task.Stage.IN_PROGRESS, now, ada, null, null, null, List.of(), null);
    var taskNeedsAda = new Task(Task.Stage.IN_REVIEW, now, ada, ada, null, null, List.of(), null);
    var taskNeedsBob = new Task(Task.Stage.READY, now, ada, bob, null, null, List.of(), null);
    var threadId = "00000000-0000-7000-8000-000000000001";
    var askAda = new ThreadStore.OpenAsk(new MessageId(threadId, 2L), ada, null, null);
    var askBob = new ThreadStore.OpenAsk(new MessageId(threadId, 2L), bob, null, null);

    java.util.function.Function<Object[], ThreadStore.Thread> make =
        args ->
            new ThreadStore.Thread(
                threadId,
                null,
                channelId,
                "T",
                ThreadStore.Visibility.CHANNEL,
                ada,
                List.of(ada),
                (String) args[0],
                args[0] == null ? List.of() : List.of((String) args[0]),
                ThreadAgents.Direct.OWNER,
                (long) args[1],
                (long) args[1] > 0L ? (String) args[0] : null,
                (long) args[1] > 0L ? now : null,
                (ThreadStore.OpenAsk) args[2],
                null,
                (Task) args[3],
                last,
                1L,
                1L,
                now,
                false,
                null,
                0,
                null,
                null,
                false,
                null);

    // Base states
    assertEquals(
        "quiet",
        MessagingObjects.threadState(make.apply(new Object[] {null, 0L, null, null}), ada, false));
    assertEquals(
        "quiet",
        MessagingObjects.threadState(
            make.apply(new Object[] {null, 0L, null, inProgressTask}), ada, false));
    assertEquals(
        "done",
        MessagingObjects.threadState(
            make.apply(new Object[] {null, 0L, null, doneTask}), ada, false));
    assertEquals(
        "working",
        MessagingObjects.threadState(
            make.apply(new Object[] {"claude-code", 1L, null, null}), ada, false));
    assertEquals(
        "paused",
        MessagingObjects.threadState(
            make.apply(new Object[] {"claude-code", 0L, null, null}), ada, true));
    assertEquals(
        "quiet",
        MessagingObjects.threadState(make.apply(new Object[] {null, 0L, null, null}), ada, true));
    assertEquals(
        "needs_you",
        MessagingObjects.threadState(
            make.apply(new Object[] {null, 0L, null, taskNeedsAda}), ada, false));
    assertEquals(
        "waiting",
        MessagingObjects.threadState(
            make.apply(new Object[] {null, 0L, null, taskNeedsBob}), ada, false));
    assertEquals(
        "needs_you",
        MessagingObjects.threadState(
            make.apply(new Object[] {"claude-code", 1L, askAda, null}), ada, false));
    assertEquals(
        "waiting",
        MessagingObjects.threadState(
            make.apply(new Object[] {"claude-code", 1L, askBob, null}), ada, false));

    // Precedence: ask > task.needs > paused (with agent) > working > done > quiet
    assertEquals(
        "working",
        MessagingObjects.threadState(
            make.apply(new Object[] {"claude-code", 1L, null, doneTask}), ada, false));
    assertEquals(
        "paused",
        MessagingObjects.threadState(
            make.apply(new Object[] {"claude-code", 1L, null, doneTask}), ada, true));
    assertEquals(
        "needs_you",
        MessagingObjects.threadState(
            make.apply(new Object[] {"claude-code", 1L, null, taskNeedsAda}), ada, true));
    assertEquals(
        "waiting",
        MessagingObjects.threadState(
            make.apply(new Object[] {"claude-code", 1L, askBob, taskNeedsAda}), ada, true));
    assertEquals(
        "needs_you",
        MessagingObjects.threadState(
            make.apply(new Object[] {"claude-code", 1L, askAda, taskNeedsBob}), ada, true));
  }

  @Test
  void runningActiveIncludesChannelAgentsPausedInOneQuery() {
    var pausedCh = channels.createChannel(ada, "paused-ch", "c-paused").value().id();
    channels.updateChannel(ada, pausedCh, false, null, Boolean.TRUE);
    var tNormal =
        threads
            .createThread(
                ada, channelId, "t-norm", "Normal", "Go", ThreadStore.Visibility.CHANNEL, List.of())
            .value()
            .id();
    var tPaused =
        threads
            .createThread(
                ada, pausedCh, "t-pau", "Paused", "Go", ThreadStore.Visibility.CHANNEL, List.of())
            .value()
            .id();
    db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
            + " VALUES (?1, 'app', 'ws-n', 'running', 0, 100)",
        tNormal);
    db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
            + " VALUES (?1, 'app', 'ws-p', 'running', 0, 200)",
        tPaused);

    var active = threads.runningActive(ada).value();
    var byId =
        active.stream()
            .collect(
                java.util.stream.Collectors.toMap(
                    a -> a.thread().id(), ThreadStore.ActiveThread::channelAgentsPaused));
    assertEquals(Map.of(tNormal, false, tPaused, true), byId);
  }

  @Test
  void createChildEnforcesMaxDepthInheritsVisibilityAndFiltersFromChannelRoots() {
    var root =
        threads
            .createThread(
                ada,
                channelId,
                "root-1",
                "Root thread",
                "Start",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    assertNull(root.parentThreadId());
    assertEquals(0, root.spawnDepth());
    assertNull(root.cloakOverride());

    var child = threads.createChild(channelId, root.id(), "Child task", ada);
    assertEquals(root.id(), child.parentThreadId());
    assertEquals(1, child.spawnDepth());
    assertNull(child.cloakOverride());
    assertEquals(ThreadStore.Visibility.CHANNEL, child.visibility());

    var grandchild = threads.createChild(channelId, child.id(), "Grandchild task", ada);
    assertEquals(child.id(), grandchild.parentThreadId());
    assertEquals(ThreadStore.MAX_SPAWN_DEPTH, grandchild.spawnDepth());

    // Depth > 2 refused with 422 IllegalArgumentException (not 500)
    assertThrows(
        IllegalArgumentException.class,
        () -> threads.createChild(channelId, grandchild.id(), "Too deep", ada));

    // Missing parent refused uniformly with 404 MessagingNotFoundException
    assertThrows(
        MessagingNotFoundException.class,
        () -> threads.createChild(channelId, Ids.newId().toString(), "Orphan", ada));

    // Cross-channel spawn succeeds when creator is an active member of both channels
    var otherChannel = channels.createChannel(ada, "ch-other", "other").value().id();
    var crossChild = threads.createChild(otherChannel, root.id(), "Cross-channel child", ada);
    assertEquals(otherChannel, crossChild.channelId());
    assertEquals(root.id(), crossChild.parentThreadId());
    assertEquals(1, crossChild.spawnDepth());

    // Cross-channel spawn into a channel creator is not a member of is refused (404)
    assertThrows(
        MessagingNotFoundException.class,
        () -> threads.createChild(otherChannel, root.id(), "Bob not in other", bob));

    // Channel listing shows root threads only; children remain directly readable
    var listed = threads.threads(ada, channelId, null, 50).value().threads();
    assertEquals(List.of(root.id()), listed.stream().map(ThreadStore.Thread::id).toList());
    var directRead = threads.thread(ada, child.id()).value();
    assertEquals(root.id(), directRead.parentThreadId());
    assertEquals(1, directRead.spawnDepth());

    // Restricted parent propagates visibility and active target-channel participants only
    var restrictedRoot =
        threads
            .createThread(
                ada,
                channelId,
                "restricted-root",
                "Private",
                "Secret",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    // Non-participant bob cannot spawn under restricted parent (404, never reveals existence)
    assertThrows(
        MessagingNotFoundException.class,
        () -> threads.createChild(channelId, restrictedRoot.id(), "Leak attempt", bob));
    threads.addParticipant(ada, restrictedRoot.id(), bob);
    var restrictedChild = threads.createChild(channelId, restrictedRoot.id(), "Private sub", ada);
    assertEquals(ThreadStore.Visibility.RESTRICTED, restrictedChild.visibility());
    assertEquals(Stream.of(ada, bob).sorted().toList(), restrictedChild.participants());
    // Cross-channel restricted child filters out bob (not a member of otherChannel)
    var restrictedCross =
        threads.createChild(otherChannel, restrictedRoot.id(), "Cross private", ada);
    assertEquals(List.of(ada), restrictedCross.participants());
    assertThrows(MessagingNotFoundException.class, () -> threads.thread(bob, restrictedCross.id()));

    // Archived target or parent channel refuses child creation (404)
    var archivable = channels.createChannel(ada, "ch-arch", "arch").value().id();
    var archRoot =
        threads
            .createThread(
                ada,
                archivable,
                "arch-root",
                "Arch",
                "Hi",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    channels.archiveChannel(admin, archivable);
    assertThrows(
        MessagingNotFoundException.class,
        () -> threads.createChild(archivable, archRoot.id(), "In archived", ada));
    assertThrows(
        MessagingNotFoundException.class,
        () -> threads.createChild(archivable, root.id(), "Into archived", ada));

    // Deleting parent refuses further spawns under it and sets existing child's parent_thread_id
    // NULL
    db.execute("DELETE FROM threads WHERE id = ?1", restrictedRoot.id());
    assertThrows(
        MessagingNotFoundException.class,
        () -> threads.createChild(channelId, restrictedRoot.id(), "After delete", ada));
    assertNull(threads.thread(ada, restrictedChild.id()).value().parentThreadId());
  }

  @Test
  void listChildrenAndChildCountsEnforceVisibilityAndBatchWithoutNPlusOne() {
    var base = Instant.parse("2026-12-10T10:00:00Z");
    DateTimeUtils.clock = Clock.fixed(base, ZoneOffset.UTC);
    var p1 =
        threads
            .createThread(
                ada, channelId, "p1", "Parent 1", "One", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var p2 =
        threads
            .createThread(
                ada, channelId, "p2", "Parent 2", "Two", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var p3 =
        threads
            .createThread(
                ada,
                channelId,
                "p3",
                "Parent 3",
                "Three",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    var privateChannel = channels.createChannel(ada, "ch-priv", "priv").value().id();

    // Two children at identical timestamp -> tie-broken by id DESC; third later -> first overall
    var c1 = threads.createChild(channelId, p1.id(), "First", ada);
    var c2 = threads.createChild(channelId, p1.id(), "Second same ms", ada);
    DateTimeUtils.clock = Clock.fixed(base.plusSeconds(5), ZoneOffset.UTC);
    var c3 = threads.createChild(channelId, p1.id(), "Third newer", ada);
    // Child spawned in privateChannel (bob is NOT a member)
    var cHiddenChannel = threads.createChild(privateChannel, p1.id(), "Hidden channel child", ada);
    // Restricted parent & child where only ada is a participant (bob cannot see or count)
    var p2Restricted =
        threads
            .createThread(
                ada,
                channelId,
                "p2-restr",
                "Private Parent",
                "Secret",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    threads.createChild(channelId, p2Restricted.id(), "Restricted child", ada);
    threads.createChild(channelId, p2.id(), "Only child", ada);

    var expectedAdaOrder =
        Stream.of(c1, c2, c3, cHiddenChannel)
            .sorted(
                java.util.Comparator.comparing(ThreadStore.Thread::createdAt)
                    .thenComparing(ThreadStore.Thread::id)
                    .reversed())
            .map(ThreadStore.Thread::id)
            .toList();
    assertEquals(
        expectedAdaOrder,
        threads.listChildren(ada, p1.id()).stream().map(ThreadStore.Thread::id).toList());
    // Bob sees only the 3 children in channelId, never cHiddenChannel
    var expectedBobOrder =
        Stream.of(c1, c2, c3)
            .sorted(
                java.util.Comparator.comparing(ThreadStore.Thread::createdAt)
                    .thenComparing(ThreadStore.Thread::id)
                    .reversed())
            .map(ThreadStore.Thread::id)
            .toList();
    assertEquals(
        expectedBobOrder,
        threads.listChildren(bob, p1.id()).stream().map(ThreadStore.Thread::id).toList());
    assertEquals(List.of(), threads.listChildren(ada, p3.id()));
    // Bob cannot list children of a restricted parent he does not participate in (404)
    assertThrows(
        MessagingNotFoundException.class, () -> threads.listChildren(bob, p2Restricted.id()));

    assertEquals(Map.of(), threads.childCounts(ada, List.of()));
    assertEquals(Map.of(), threads.childCounts(ada, null));
    var beforeStatements = db.statements();
    var adaCounts =
        threads.childCounts(ada, List.of(p1.id(), p2.id(), p3.id(), p2Restricted.id(), p1.id()));
    assertEquals(Map.of(p1.id(), 4, p2.id(), 1, p2Restricted.id(), 1), adaCounts);
    assertEquals(
        3L,
        db.statements() - beforeStatements,
        "childCounts runs in one batched query (BEGIN + SELECT + COMMIT)");

    // Bob's counts omit both cHiddenChannel (non-member channel) and p2Restricted's restricted
    // child
    var bobCounts = threads.childCounts(bob, List.of(p1.id(), p2.id(), p2Restricted.id()));
    assertEquals(Map.of(p1.id(), 3, p2.id(), 1), bobCounts);

    // K4d: visibleThreadIds runs in 1 batched query and enforces channel + restricted visibility.
    assertEquals(Set.of(), ThreadVisibility.visibleThreadIds(db, ada, List.of()));
    assertEquals(Set.of(), ThreadVisibility.visibleThreadIds(db, ada, null));
    var beforeVis = db.statements();
    var bobVisible =
        ThreadVisibility.visibleThreadIds(
            db,
            bob,
            List.of(
                p1.id(),
                p2.id(),
                p2Restricted.id(),
                cHiddenChannel.id(),
                "not-a-real-thread",
                p1.id()));
    assertEquals(Set.of(p1.id(), p2.id()), bobVisible);
    assertEquals(
        3L,
        db.statements() - beforeVis,
        "visibleThreadIds runs in one batched query (BEGIN + SELECT + COMMIT)");
  }

  @Test
  void cloakOverrideEnforcesAuthorizationEffectiveCloakAndWireSerialization() {
    // All 6 (companyDefault x threadOverride) combinations
    assertFalse(ThreadStore.effectiveCloak(false, null));
    assertTrue(ThreadStore.effectiveCloak(false, true));
    assertFalse(ThreadStore.effectiveCloak(false, false));
    assertTrue(ThreadStore.effectiveCloak(true, null));
    assertTrue(ThreadStore.effectiveCloak(true, true));
    assertFalse(ThreadStore.effectiveCloak(true, false));

    var root =
        threads
            .createThread(
                ada, channelId, "cloak-1", "Root", "Hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value();
    var rootWire = MessagingObjects.threadObject(root, true);
    assertFalse(rootWire.containsKey("parent_thread_id"));
    assertFalse(rootWire.containsKey("spawn_depth"));
    assertFalse(rootWire.containsKey("cloak_override"));

    // Non-owner regular member bob is refused (403)
    assertThrows(
        MessagingRefusedException.class, () -> threads.setCloakOverride(bob, root.id(), true));
    // Non-member admin is refused with 404 before any admin privilege applies
    var outsiderAdmin =
        new FdeStore(db).add("boss2", "Boss Two", "boss2@example.com", "admin").id();
    assertThrows(
        MessagingNotFoundException.class,
        () -> threads.setCloakOverride(outsiderAdmin, root.id(), true));

    // No-op clear when already null emits nothing
    var eventsBefore = eventCount();
    assertNull(threads.setCloakOverride(ada, root.id(), null).value().cloakOverride());
    assertEquals(eventsBefore, eventCount());

    // Owner sets override on
    var forcedOn = threads.setCloakOverride(ada, root.id(), true);
    assertEquals(Boolean.TRUE, forcedOn.value().cloakOverride());
    assertTrue(forcedOn.seq() > 0L);
    assertEquals(
        Boolean.TRUE, MessagingObjects.threadObject(forcedOn.value(), true).get("cloak_override"));
    assertEquals(eventsBefore + 1, eventCount());

    // Company admin who IS a member of the channel may also toggle Cloak override
    var forcedOff = threads.setCloakOverride(admin, root.id(), false);
    assertEquals(Boolean.FALSE, forcedOff.value().cloakOverride());
    assertEquals(
        Boolean.FALSE,
        MessagingObjects.threadObject(forcedOff.value(), true).get("cloak_override"));

    var cleared = threads.setCloakOverride(ada, root.id(), null);
    assertNull(cleared.value().cloakOverride());
    assertFalse(MessagingObjects.threadObject(cleared.value(), true).containsKey("cloak_override"));

    assertThrows(
        MessagingNotFoundException.class,
        () -> threads.setCloakOverride(ada, Ids.newId().toString(), true));

    // Archived channel refuses Cloak override mutation (404)
    var archCh = channels.createChannel(ada, "ch-cloak-arch", "cloak-arch").value().id();
    var archThread =
        threads
            .createThread(
                ada,
                archCh,
                "cloak-arch-t",
                "Arch",
                "Hi",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value();
    channels.archiveChannel(admin, archCh);
    assertThrows(
        MessagingNotFoundException.class,
        () -> threads.setCloakOverride(ada, archThread.id(), true));

    // Child wire representation emits parent_thread_id and spawn_depth (> 0)
    var child = threads.createChild(channelId, root.id(), "Sub", ada);
    var childWire = MessagingObjects.threadObject(child, true);
    assertEquals(root.id(), childWire.get("parent_thread_id"));
    assertEquals(1, childWire.get("spawn_depth"));
    assertFalse(childWire.containsKey("cloak_override"));
  }

  private static long objectActivity(StreamLog.Event event) {
    @SuppressWarnings("unchecked")
    var object = (Map<String, Object>) YamlUtil.parseMap(event.payload()).get("object");
    return ((Number) object.get("activity")).longValue();
  }

  private boolean unreadFor(String personId) {
    return channels.me(personId).value().channels().stream()
        .filter(ch -> ch.id().equals(channelId))
        .findFirst()
        .orElseThrow()
        .unread();
  }

  private long eventCount() {
    return ChannelStoreTest.eventCount(db);
  }

  private List<Map<String, Object>> readEvents() {
    return ChannelStoreTest.readEvents(db);
  }
}
