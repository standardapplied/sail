/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.routine.RoutineTypes;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/** Store-level verification for thread renaming ({@link ThreadRename}, P1). */
class ThreadRenameStoreTest {

  private static final Instant START = Instant.parse("2026-12-24T12:00:00Z");

  private Sqlite db;
  private StreamLog log;
  private ChannelStore channels;
  private ThreadStore threads;
  private TaskStore tasks;
  private InboxStore inbox;
  private Clock savedClock;
  private String admin;
  private String creator;
  private String owner;
  private String member;

  @BeforeEach
  void setUp() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(START, ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var fdes = new FdeStore(db);
    log = new StreamLog(db, StreamLog.Listener.NONE);
    channels = new ChannelStore(db, log);
    threads = new ThreadStore(db, log);
    tasks = new TaskStore(db, log, () -> START);
    inbox = new InboxStore(db, log, () -> START);
    admin = fdes.add("ada", "Ada Admin", "ada@example.com", "admin").id();
    creator = fdes.add("carl", "Carl Creator", "carl@example.com", "member").id();
    owner = fdes.add("owen", "Owen Owner", "owen@example.com", "member").id();
    member = fdes.add("mira", "Mira Member", "mira@example.com", "member").id();
  }

  @AfterEach
  void tearDown() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  @Test
  @SuppressWarnings("unchecked")
  void ownerCreatorAndVisibleAdminCanRenameUpdatesFtsAndInboxWithoutMarkingUnread() {
    var ch = channels.createChannel(creator, "c-p1", "ops").value();
    channels.addMember(creator, ch.id(), owner);
    channels.addMember(creator, ch.id(), member);
    channels.addMember(creator, ch.id(), admin);

    var created =
        threads
            .createThread(
                owner,
                ch.id(),
                "th-p1-1",
                "Initial title",
                "Body text.",
                ThreadStore.Visibility.CHANNEL,
                List.of(member))
            .value();
    // Put a task waiting on creator so we verify both mention and task inbox items refresh.
    tasks.put(owner, created.id(), new TaskStore.Change(null, null, creator, null, null, null));
    // Member reads the thread so we prove rename does NOT mark it unread or bump activity.
    channels.readThread(member, created.id(), 1L);
    var beforeActivity = created.activity();
    var beforePos = log.position();

    var renamed = ThreadRename.rename(threads, owner, created.id(), "Launch checklist v2");
    assertEquals("Launch checklist v2", renamed.value().thread().title());
    assertEquals(beforeActivity, renamed.value().thread().activity());
    assertEquals(1L, renamed.value().thread().last().seq());
    assertFalse(renamed.value().people().isEmpty(), "task thread detail carries resolved people");

    // Member still sees thread as read (lastReadSeq == last.seq).
    var asMember = threads.thread(member, created.id()).value();
    assertEquals("Launch checklist v2", asMember.title());
    assertEquals(1L, asMember.lastReadSeq());

    // FTS5 index updated automatically via threads_fts_au trigger (matches new, drops old).
    var hits =
        SearchStore.search(
                db, log, member, "checklist", SearchStore.Scope.THREADS, ch.id(), 10, null)
            .value()
            .threads();
    assertTrue(hits.stream().anyMatch(h -> created.id().equals(h.id())));
    var staleHits =
        SearchStore.search(db, log, member, "initial", SearchStore.Scope.THREADS, ch.id(), 10, null)
            .value()
            .threads();
    assertTrue(staleHits.isEmpty(), "old title must be removed from FTS5 index");

    // Broadcast events: shared thread.changed + personal inbox.changed for creator's wait item.
    var events = log.page(creator, beforePos, log.position());
    assertTrue(events.stream().anyMatch(e -> e.type() == StreamLog.EventType.THREAD_CHANGED));
    var inboxChanged =
        events.stream()
            .filter(e -> e.type() == StreamLog.EventType.INBOX_CHANGED)
            .findFirst()
            .orElseThrow();
    var inboxObj = (Map<String, Object>) YamlUtil.parseMap(inboxChanged.payload()).get("object");
    assertEquals("Launch checklist v2", inboxObj.get("thread_title"));
    assertEquals("Waits on you: Launch checklist v2", inboxObj.get("text"));

    // No-op rename writes nothing and emits zero events.
    var posBeforeNoop = log.position();
    var noop = ThreadRename.rename(threads, owner, created.id(), "Launch checklist v2");
    assertEquals(posBeforeNoop, noop.seq());
    assertEquals(posBeforeNoop, log.position());

    // Channel creator can rename; visible company admin can clear back to untitled (blank -> "").
    var byCreator = ThreadRename.rename(threads, creator, created.id(), "Creator renamed");
    assertEquals("Creator renamed", byCreator.value().thread().title());

    var cleared = ThreadRename.rename(threads, admin, created.id(), "   ");
    assertEquals("", cleared.value().thread().title());
    var creatorInbox = inbox.page(creator, null, 20).value().items();
    var waitItem =
        creatorInbox.stream()
            .filter(i -> created.id().equals(i.threadId()) && i.kind() == InboxItem.Kind.WAITS)
            .findFirst()
            .orElseThrow();
    assertEquals("", waitItem.threadTitle());
    assertEquals("A task waits on you.", waitItem.text());

    // Ordinary non-owner member is refused with 403.
    var refused =
        assertThrows(
            MessagingRefusedException.class,
            () -> ThreadRename.rename(threads, member, created.id(), "Hijacked"));
    assertEquals(
        "Only the thread's owner, channel creator, or an admin can rename this thread.",
        refused.getMessage());
  }

  @Test
  void enforcesVisibilityDeskConflictTerminalAllowanceAndTitleValidation() {
    var ch = channels.createChannel(creator, "c-p1-2", "eng").value();
    channels.addMember(creator, ch.id(), owner);
    channels.addMember(creator, ch.id(), admin);

    // Restricted thread owned by owner: company admin who is NOT a participant gets 404.
    var priv =
        threads
            .createThread(
                owner,
                ch.id(),
                "th-priv",
                "Private work",
                "Secret.",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();
    assertThrows(
        MessagingNotFoundException.class,
        () -> ThreadRename.rename(threads, admin, priv.id(), "Admin peek"));

    // Terminal thread (thread with a running workspace computer) MAY be renamed by its owner.
    db.execute(
        "INSERT INTO thread_computers"
            + " (thread_id, project, workspace, state, template_version, shared, since, attempt)"
            + " VALUES (?1, 'eng', 't-ws-1', 'running', 'v1', 0, ?2, 1)",
        priv.id(),
        START);
    var renamedTerm = ThreadRename.rename(threads, owner, priv.id(), "Build box");
    assertEquals("Build box", renamedTerm.value().thread().title());

    // Routine desk thread is refused with 409 Conflict even for its owner.
    var routines = new RoutineStore(db, () -> START);
    var deskRoutine =
        routines
            .create(
                admin,
                new RoutineTypes.CreateSpec(
                    "ops-chief",
                    "Ops Chief",
                    "Daily review",
                    true,
                    RoutineTypes.TriggerKind.SCHEDULE,
                    "0 8 * * 1-5",
                    "UTC",
                    ch.id(),
                    admin,
                    "claude-code",
                    "Review.",
                    RoutineTypes.ThreadMode.REUSE_THREAD,
                    500L,
                    RoutineTypes.ApprovalPolicy.ASK_OUTBOUND,
                    null,
                    true,
                    RoutineTypes.RuntimeKind.HARNESS,
                    null,
                    RoutineTypes.CloakMode.INHERIT,
                    null,
                    0L),
                true)
            .value()
            .routine();
    var deskConflict =
        assertThrows(
            MessagingConflictException.class,
            () -> ThreadRename.rename(threads, admin, deskRoutine.threadId(), "Renamed desk"));
    assertEquals(
        "This thread is a company agent's desk: rename the agent to change its title.",
        deskConflict.getMessage());

    // Validation: NUL chars and length > 200 rejected even when whitespace-only.
    assertThrows(
        IllegalArgumentException.class,
        () -> ThreadRename.rename(threads, owner, priv.id(), "bad\0title"));
    assertThrows(
        IllegalArgumentException.class,
        () -> ThreadRename.rename(threads, owner, priv.id(), " \0 "));
    assertThrows(
        IllegalArgumentException.class,
        () -> ThreadRename.rename(threads, owner, priv.id(), "a".repeat(201)));
    assertThrows(
        IllegalArgumentException.class,
        () -> ThreadRename.rename(threads, owner, priv.id(), " ".repeat(201)));
    assertEquals(
        "a".repeat(200),
        ThreadRename.rename(threads, owner, priv.id(), "a".repeat(200)).value().thread().title());
    assertEquals("", ThreadRename.rename(threads, owner, priv.id(), null).value().thread().title());
  }
}
