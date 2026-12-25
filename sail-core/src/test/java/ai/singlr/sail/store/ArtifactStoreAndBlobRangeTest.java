/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayInputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Random;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class ArtifactStoreAndBlobRangeTest {

  @TempDir Path tempDir;

  private Sqlite db;
  private BlobStore blobs;
  private StreamLog streamLog;
  private ArtifactStore artifacts;
  private FdeStore fdes;
  private ChannelStore channels;
  private ThreadStore threads;
  private List<StreamLog.Event> events;

  @BeforeEach
  void setUp() {
    db = Sqlite.open(tempDir.resolve("sail.db"));
    new SchemaManager(db).migrate();
    blobs = new BlobStore(db);
    events = new ArrayList<>();
    streamLog = new StreamLog(db, (ev, aud) -> events.add(ev));
    var clock = java.time.InstantSource.fixed(Instant.parse("2026-12-21T08:00:00Z"));
    artifacts = new ArtifactStore(db, blobs, streamLog, clock);
    fdes = new FdeStore(db);
    channels = new ChannelStore(db, streamLog);
    threads = new ThreadStore(db, streamLog);
  }

  @AfterEach
  void tearDown() {
    if (db != null) {
      db.close();
    }
  }

  @Test
  void blobOpenRangeSeeksMultiChunkBlobsAndGcProtectsArtifacts() throws Exception {
    // 2.5 MiB pseudo-random data guarantees multiple FastCDC chunks (64 KiB - 1 MiB)
    var data = new byte[2_500_000];
    new Random(42).nextBytes(data);
    var hash = blobs.put(new ByteArrayInputStream(data));
    assertTrue(blobs.manifest(hash).chunkHashes().size() >= 3);

    // Slice spanning across multiple chunks (middle of chunk 1 -> middle of chunk 3)
    var offset = 700_000;
    var length = 1_100_000;
    var expected = new byte[length];
    System.arraycopy(data, offset, expected, 0, length);
    try (var range = blobs.openRange(hash, offset, length)) {
      assertArrayEquals(expected, range.readAllBytes());
    }
    try (var empty = blobs.openRange(hash, 100, 0)) {
      assertEquals(0, empty.readAllBytes().length);
    }
    assertThrows(IllegalArgumentException.class, () -> blobs.openRange(hash, -1, 10));
    assertThrows(IllegalArgumentException.class, () -> blobs.openRange(hash, data.length - 5, 10));

    // GC must NOT collect a blob referenced by an artifact!
    var ada = fdes.add("ada", "Ada", "ada@acme.dev", "member");
    var pub =
        artifacts.publish(
            new ArtifactStore.PublishRequest(
                "Q4 Financial Model",
                null,
                null,
                "q4-model.xlsx",
                ArtifactKinds.Scope.COMPANY,
                null,
                null,
                ada.id(),
                ada.id(),
                "reports/q4-model.xlsx",
                null,
                Map.of("sheets", 3)),
            new ByteArrayInputStream("sheet-bytes".getBytes(StandardCharsets.UTF_8)));
    assertEquals(ArtifactKinds.Kind.SHEET, pub.value().kind());
    assertTrue(blobs.references().contains(pub.value().contentHash()));

    // Unreferenced 2.5 MiB blob IS collected; artifact blob survives GC!
    var freed = blobs.collectUnreferenced();
    assertTrue(freed >= data.length);
    assertFalse(blobs.has(hash));
    assertTrue(blobs.has(pub.value().contentHash()));
    assertEquals("sheet-bytes", blobs.text(pub.value().contentHash()));
  }

  @Test
  void artifactStoreEnforcesVisibilityFts5SearchEventsAndDeletion() {
    var ada = fdes.add("ada", "Ada", "ada@acme.dev", "member");
    var bob = fdes.add("bob", "Bob", "bob@acme.dev", "member");
    var admin = fdes.add("ceo", "Ceo", "ceo@acme.dev", "admin");

    var ch = channels.createChannel(ada.id(), "ch-1", "finance").value();
    var thRestricted =
        threads
            .createThread(
                ada.id(),
                ch.id(),
                "th-priv",
                "Board Deck",
                "Hi",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value();

    // Thread-scoped artifact in restricted thread -> visible to Ada, NOT Bob
    var deck =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Board Pitch Deck",
                    null,
                    null,
                    "board-deck.pptx",
                    ArtifactKinds.Scope.THREAD,
                    null,
                    thRestricted.id(),
                    ada.id(),
                    ada.id(),
                    "deck.pptx",
                    null,
                    Map.of()),
                new ByteArrayInputStream("pptx".getBytes(StandardCharsets.UTF_8)))
            .value();
    assertEquals(ArtifactKinds.Kind.SLIDES, deck.kind());
    assertTrue(events.stream().anyMatch(e -> e.type() == StreamLog.EventType.ARTIFACT_PUBLISHED));

    // Person-scoped artifact -> visible ONLY to Ada (not even admin!)
    var priv =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Private Notes",
                    null,
                    null,
                    "notes.md",
                    ArtifactKinds.Scope.PERSON,
                    null,
                    null,
                    ada.id(),
                    ada.id(),
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("# notes".getBytes(StandardCharsets.UTF_8)))
            .value();

    // Company-scoped artifact -> visible to everyone
    var handbook =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Company Handbook",
                    null,
                    null,
                    "handbook.pdf",
                    ArtifactKinds.Scope.COMPANY,
                    null,
                    null,
                    ada.id(),
                    ada.id(),
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("%PDF-1.7".getBytes(StandardCharsets.UTF_8)))
            .value();

    var allFilter = new ArtifactStore.Filter(null, null, null, null, null, null, 50, null);
    assertEquals(3, artifacts.list(ada.id(), allFilter).value().artifacts().size());
    assertEquals(1, artifacts.list(bob.id(), allFilter).value().artifacts().size());
    assertEquals(
        handbook.id(), artifacts.list(bob.id(), allFilter).value().artifacts().getFirst().id());

    // FTS5 search matches title & filename
    var ftsFilter = new ArtifactStore.Filter(null, null, null, null, null, "Pitch", 50, null);
    var hits = artifacts.list(ada.id(), ftsFilter).value().artifacts();
    assertEquals(1, hits.size());
    assertEquals(deck.id(), hits.getFirst().id());
    assertEquals(0, artifacts.list(bob.id(), ftsFilter).value().artifacts().size());

    // Bob cannot delete Ada's company artifact; admin CAN delete company artifact, CANNOT see
    // person artifact
    assertThrows(
        MessagingRefusedException.class, () -> artifacts.delete(bob.id(), handbook.id(), false));
    assertThrows(
        MessagingNotFoundException.class, () -> artifacts.delete(admin.id(), priv.id(), true));
    events.clear();
    var deletedHandbook = artifacts.delete(admin.id(), handbook.id(), true);
    assertTrue(deletedHandbook.value());
    assertTrue(artifacts.findVisible(ada.id(), handbook.id()).value().isEmpty());
    var deletedEvent =
        events.stream()
            .filter(e -> e.type() == StreamLog.EventType.ARTIFACT_DELETED)
            .findFirst()
            .orElseThrow();
    assertEquals(deletedHandbook.seq(), deletedEvent.seq());
    @SuppressWarnings("unchecked")
    var deletedPayload =
        (Map<String, Object>)
            ai.singlr.sail.config.YamlUtil.parseMap(deletedEvent.payload()).get("object");
    assertEquals(handbook.id(), deletedPayload.get("id"));
    assertEquals("company", deletedPayload.get("scope"));

    // R1: publishing deck into thRestricted wrote an artifact_published thread note with
    // restricted audience (never leaked to Bob, who is not in thRestricted)
    var messages = new ThreadMessages(db, streamLog);
    var restrictedMsgs =
        messages.messages(ada.id(), thRestricted.id(), null, 50).value().messages();
    var publishedNote =
        restrictedMsgs.stream()
            .filter(m -> m.kind() == ThreadMessages.MessageKind.NOTE)
            .findFirst()
            .orElseThrow();
    assertEquals("Published artifact: Board Pitch Deck", publishedNote.text());
    var noteWire = MessagingObjects.messageObject(publishedNote);
    assertEquals("note", noteWire.get("kind"), "detail must never overwrite kind=note");
    assertEquals("artifact_published", noteWire.get("reason"));
    assertEquals(deck.id(), noteWire.get("artifact_id"));
    assertEquals("Board Pitch Deck", noteWire.get("artifact_title"));
    assertEquals("slides", noteWire.get("artifact_kind"));
    assertEquals(4, ((Number) noteWire.get("artifact_size_bytes")).intValue());

    // R1: person-scoped artifact with threadId does NOT post a thread note (no private leak)
    var beforePersonCount =
        messages.messages(ada.id(), thRestricted.id(), null, 50).value().messages().size();
    var personInThread =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Personal Scratch",
                    ArtifactKinds.Kind.DOC,
                    "text/plain",
                    "scratch.txt",
                    ArtifactKinds.Scope.PERSON,
                    ch.id(),
                    thRestricted.id(),
                    ada.id(),
                    ada.id(),
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("secret".getBytes(StandardCharsets.UTF_8)))
            .value();
    assertEquals(
        beforePersonCount,
        messages.messages(ada.id(), thRestricted.id(), null, 50).value().messages().size(),
        "person-scoped artifact must never post a note into a thread");

    // R1: channel-scoped artifact with a mismatched channel's threadId does NOT leak note
    var otherCh = channels.createChannel(ada.id(), "cl-other", "other").value();
    artifacts.publish(
        new ArtifactStore.PublishRequest(
            "Other Channel Doc",
            ArtifactKinds.Kind.DOC,
            "text/plain",
            "other.txt",
            ArtifactKinds.Scope.CHANNEL,
            otherCh.id(),
            thRestricted.id(),
            ada.id(),
            ada.id(),
            null,
            null,
            Map.of()),
        new ByteArrayInputStream("other".getBytes(StandardCharsets.UTF_8)));
    assertEquals(
        beforePersonCount,
        messages.messages(ada.id(), thRestricted.id(), null, 50).value().messages().size(),
        "cross-channel artifact must not post a note into another channel's thread");

    // R3: deleting restricted thread artifact and person artifact emit artifact.deleted to their
    // own exact audiences and never leak on replay to non-participants or admins
    events.clear();
    var beforeThreadDel = streamLog.position();
    artifacts.delete(ada.id(), deck.id(), false);
    var threadDel =
        events.stream()
            .filter(e -> e.type() == StreamLog.EventType.ARTIFACT_DELETED)
            .findFirst()
            .orElseThrow();
    assertEquals(ch.id(), threadDel.channelId());
    assertEquals(thRestricted.id(), threadDel.threadId());
    assertTrue(
        streamLog.page(ada.id(), beforeThreadDel, streamLog.position()).stream()
            .anyMatch(e -> e.seq() == threadDel.seq()),
        "restricted thread participant Ada must see artifact.deleted");
    assertTrue(
        streamLog.page(bob.id(), beforeThreadDel, streamLog.position()).stream()
            .noneMatch(e -> e.seq() == threadDel.seq()),
        "non-participant Bob must not see restricted thread artifact.deleted");

    events.clear();
    var beforePersonDel = streamLog.position();
    artifacts.delete(ada.id(), personInThread.id(), false);
    var personDel =
        events.stream()
            .filter(e -> e.type() == StreamLog.EventType.ARTIFACT_DELETED)
            .findFirst()
            .orElseThrow();
    assertEquals(ada.id(), personDel.personId());
    assertTrue(
        streamLog.page(admin.id(), beforePersonDel, streamLog.position()).stream()
            .noneMatch(e -> e.seq() == personDel.seq()),
        "admin must not see person-scoped artifact.deleted");

    // R3 metadata scoping: deleting CHANNEL/COMPANY artifacts created in a restricted thread
    // must NOT leak restricted thread_id (or private channel_id for COMPANY) to wider audiences
    var channelFromRestricted =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Channel Report",
                    ArtifactKinds.Kind.DOC,
                    "text/plain",
                    "report.txt",
                    ArtifactKinds.Scope.CHANNEL,
                    ch.id(),
                    thRestricted.id(),
                    ada.id(),
                    ada.id(),
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("rep".getBytes(StandardCharsets.UTF_8)))
            .value();
    events.clear();
    artifacts.delete(ada.id(), channelFromRestricted.id(), false);
    var chDelEvent =
        events.stream()
            .filter(e -> e.type() == StreamLog.EventType.ARTIFACT_DELETED)
            .findFirst()
            .orElseThrow();
    @SuppressWarnings("unchecked")
    var chDelObj =
        (Map<String, Object>)
            ai.singlr.sail.config.YamlUtil.parseMap(chDelEvent.payload()).get("object");
    assertEquals(ch.id(), chDelObj.get("channel_id"));
    assertEquals(null, chDelObj.get("thread_id"), "channel-scoped delete must omit thread_id");

    var companyFromRestricted =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Company Memo",
                    ArtifactKinds.Kind.DOC,
                    "text/plain",
                    "memo.txt",
                    ArtifactKinds.Scope.COMPANY,
                    ch.id(),
                    thRestricted.id(),
                    ada.id(),
                    ada.id(),
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("memo".getBytes(StandardCharsets.UTF_8)))
            .value();
    events.clear();
    artifacts.delete(ada.id(), companyFromRestricted.id(), false);
    var coDelEvent =
        events.stream()
            .filter(e -> e.type() == StreamLog.EventType.ARTIFACT_DELETED)
            .findFirst()
            .orElseThrow();
    @SuppressWarnings("unchecked")
    var coDelObj =
        (Map<String, Object>)
            ai.singlr.sail.config.YamlUtil.parseMap(coDelEvent.payload()).get("object");
    assertEquals(null, coDelObj.get("channel_id"), "company-scoped delete must omit channel_id");
    assertEquals(null, coDelObj.get("thread_id"), "company-scoped delete must omit thread_id");
  }

  @Test
  @SuppressWarnings("unchecked")
  void artifactStoreEnforcesStrictVisibilityRedactionAndOriginOracleImmunity() {
    var ada = fdes.add("ada", "Ada", "ada@acme.dev", "admin").id();
    var bob = fdes.add("bob", "Bob", "bob@acme.dev", "member").id();
    var carol = fdes.add("carol", "Carol", "carol@acme.dev", "member").id();

    var ch = channels.createChannel(ada, "ch-sec", "sec-ops").value().id();
    channels.addMember(ada, ch, bob);
    var privateCh = channels.createChannel(ada, "ch-priv", "exec-only").value().id();
    var archivedCh = channels.createChannel(ada, "ch-arc", "old-proj").value().id();
    channels.addMember(ada, archivedCh, bob);

    var pubThread =
        threads
            .createThread(
                ada, ch, "th-pub", "Public", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value()
            .id();
    var resThread =
        threads
            .createThread(
                ada,
                ch,
                "th-res",
                "Restricted",
                "shh",
                ThreadStore.Visibility.RESTRICTED,
                List.of())
            .value()
            .id();
    var arcThread =
        threads
            .createThread(
                ada,
                archivedCh,
                "th-arc",
                "Archived",
                "old",
                ThreadStore.Visibility.CHANNEL,
                List.of())
            .value()
            .id();

    // 1. Company artifact published from privateCh + resThread: visible to Bob, NEVER leaks
    // channel_id/thread_id in publish return value, findVisible, list, toWire(), or
    // artifact.published SSE; immune to channel_id and thread_id origin-probing by Bob!
    events.clear();
    var companyArt =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Quartz Company Policy",
                    ArtifactKinds.Kind.DOC,
                    "text/markdown",
                    "quartz-policy.md",
                    ArtifactKinds.Scope.COMPANY,
                    privateCh,
                    resThread,
                    ada,
                    ada,
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("policy".getBytes(StandardCharsets.UTF_8)))
            .value();
    assertEquals(null, companyArt.channelId());
    assertEquals(null, companyArt.threadId());
    assertEquals(null, companyArt.toWire().get("channel_id"));
    assertEquals(null, companyArt.toWire().get("thread_id"));
    var companyPubEvent =
        events.stream()
            .filter(e -> e.type() == StreamLog.EventType.ARTIFACT_PUBLISHED)
            .findFirst()
            .orElseThrow();
    var companyPubObj =
        (Map<String, Object>)
            ai.singlr.sail.config.YamlUtil.parseMap(companyPubEvent.payload()).get("object");
    assertEquals(null, companyPubObj.get("channel_id"));
    assertEquals(null, companyPubObj.get("thread_id"));
    var bobFoundCompany = artifacts.requireVisible(bob, companyArt.id()).value();
    assertEquals(null, bobFoundCompany.channelId());
    assertEquals(null, bobFoundCompany.threadId());

    // Bob cannot probe whether companyArt originated from privateCh or resThread!
    assertTrue(
        artifacts
            .list(bob, new ArtifactStore.Filter(null, null, privateCh, null, null, null, 50, null))
            .value()
            .artifacts()
            .isEmpty(),
        "channel_id filter on unjoined channel must never leak company artifact origin");
    assertTrue(
        artifacts
            .list(bob, new ArtifactStore.Filter(null, null, null, resThread, null, null, 50, null))
            .value()
            .artifacts()
            .isEmpty(),
        "thread_id filter on restricted thread must never leak company artifact origin");

    // 2. Channel artifact published from resThread: omits thread_id in findVisible, list, toWire(),
    // and artifact.published SSE; hidden from Bob once Bob leaves ch!
    events.clear();
    var chArt =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Quartz Channel Summary",
                    ArtifactKinds.Kind.DOC,
                    "text/markdown",
                    "quartz-channel.md",
                    ArtifactKinds.Scope.CHANNEL,
                    ch,
                    resThread,
                    ada,
                    ada,
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("summary".getBytes(StandardCharsets.UTF_8)))
            .value();
    assertEquals(ch, chArt.toWire().get("channel_id"));
    assertEquals(null, chArt.toWire().get("thread_id"));
    var chPubObj =
        (Map<String, Object>)
            ai.singlr.sail.config.YamlUtil.parseMap(
                    events.stream()
                        .filter(e -> e.type() == StreamLog.EventType.ARTIFACT_PUBLISHED)
                        .findFirst()
                        .orElseThrow()
                        .payload())
                .get("object");
    assertEquals(ch, chPubObj.get("channel_id"));
    assertEquals(null, chPubObj.get("thread_id"));
    assertTrue(
        artifacts
            .list(bob, new ArtifactStore.Filter(null, null, null, resThread, null, null, 50, null))
            .value()
            .artifacts()
            .isEmpty(),
        "thread_id filter on restricted thread must not leak channel artifact origin to non-participant");
    // Ada IS in resThread so Ada's thread artifact list DOES include chArt (with thread_id
    // redacted)
    var adaResList =
        artifacts
            .list(ada, new ArtifactStore.Filter(null, null, null, resThread, null, null, 50, null))
            .value()
            .artifacts();
    assertTrue(adaResList.stream().anyMatch(a -> a.id().equals(chArt.id())));

    // 3. Thread artifact in pubThread & restricted thread:
    var pubArt =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Quartz Public Deliverable",
                    ArtifactKinds.Kind.DOC,
                    "text/markdown",
                    "quartz-pub.md",
                    ArtifactKinds.Scope.THREAD,
                    ch,
                    pubThread,
                    ada,
                    ada,
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("pub".getBytes(StandardCharsets.UTF_8)))
            .value();
    var resArt =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Quartz Restricted Deliverable",
                    ArtifactKinds.Kind.DOC,
                    "text/markdown",
                    "quartz-res.md",
                    ArtifactKinds.Scope.THREAD,
                    ch,
                    resThread,
                    ada,
                    ada,
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("res".getBytes(StandardCharsets.UTF_8)))
            .value();

    // 4. Personal artifact for Bob pointing to privateCh + resThread (unjoined) AND ch + pubThread
    events.clear();
    var bobUnjoinedPersonal =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Quartz Bob Unjoined Personal",
                    ArtifactKinds.Kind.DOC,
                    "text/markdown",
                    "bob-unjoined.md",
                    ArtifactKinds.Scope.PERSON,
                    privateCh,
                    resThread,
                    bob,
                    bob,
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("p1".getBytes(StandardCharsets.UTF_8)))
            .value();
    assertEquals(null, bobUnjoinedPersonal.channelId());
    assertEquals(null, bobUnjoinedPersonal.threadId());
    assertEquals(null, bobUnjoinedPersonal.toWire().get("channel_id"));
    assertEquals(null, bobUnjoinedPersonal.toWire().get("thread_id"));
    var bobUnjoinedPubObj =
        (Map<String, Object>)
            ai.singlr.sail.config.YamlUtil.parseMap(
                    events.stream()
                        .filter(e -> e.type() == StreamLog.EventType.ARTIFACT_PUBLISHED)
                        .findFirst()
                        .orElseThrow()
                        .payload())
                .get("object");
    assertEquals(null, bobUnjoinedPubObj.get("channel_id"));
    assertEquals(null, bobUnjoinedPubObj.get("thread_id"));
    var bobLoadedUnjoined = artifacts.requireVisible(bob, bobUnjoinedPersonal.id()).value();
    assertEquals(null, bobLoadedUnjoined.channelId());
    assertEquals(null, bobLoadedUnjoined.threadId());

    var bobJoinedPersonal =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Quartz Bob Joined Personal",
                    ArtifactKinds.Kind.DOC,
                    "text/markdown",
                    "bob-joined.md",
                    ArtifactKinds.Scope.PERSON,
                    ch,
                    pubThread,
                    bob,
                    bob,
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("p2".getBytes(StandardCharsets.UTF_8)))
            .value();
    assertEquals(ch, artifacts.requireVisible(bob, bobJoinedPersonal.id()).value().channelId());
    assertEquals(
        pubThread, artifacts.requireVisible(bob, bobJoinedPersonal.id()).value().threadId());

    // 5. Bob leaves ch -> loses access to chArt & pubArt, and bobJoinedPersonal redacts
    // channel_id & thread_id (including after updateSourceUrl!).
    channels.removeMember(ada, ch, bob);
    assertTrue(artifacts.findVisible(bob, chArt.id()).value().isEmpty());
    assertTrue(artifacts.findVisible(bob, pubArt.id()).value().isEmpty());
    assertTrue(
        artifacts
            .list(bob, new ArtifactStore.Filter(null, null, null, null, null, "Quartz", 50, null))
            .value()
            .artifacts()
            .stream()
            .noneMatch(a -> a.id().equals(chArt.id()) || a.id().equals(pubArt.id())));
    var bobAfterLeavePersonal = artifacts.requireVisible(bob, bobJoinedPersonal.id()).value();
    assertEquals(null, bobAfterLeavePersonal.channelId());
    assertEquals(null, bobAfterLeavePersonal.threadId());
    var updatedPersonal =
        artifacts
            .updateSourceUrl(
                bob, bobJoinedPersonal.id(), "https://drive.google.com/file/d/p2", false)
            .value();
    assertEquals(null, updatedPersonal.channelId());
    assertEquals(null, updatedPersonal.threadId());

    // 6. Archived channel hides channel/thread artifacts AND rejects new channel/thread publishes!
    var arcChArt =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Quartz Archived Channel Doc",
                    ArtifactKinds.Kind.DOC,
                    "text/markdown",
                    "arc-ch.md",
                    ArtifactKinds.Scope.CHANNEL,
                    archivedCh,
                    null,
                    ada,
                    ada,
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("arc1".getBytes(StandardCharsets.UTF_8)))
            .value();
    var arcThArt =
        artifacts
            .publish(
                new ArtifactStore.PublishRequest(
                    "Quartz Archived Thread Doc",
                    ArtifactKinds.Kind.DOC,
                    "text/markdown",
                    "arc-th.md",
                    ArtifactKinds.Scope.THREAD,
                    archivedCh,
                    arcThread,
                    ada,
                    ada,
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("arc2".getBytes(StandardCharsets.UTF_8)))
            .value();
    channels.archiveChannel(ada, archivedCh);
    assertTrue(artifacts.findVisible(ada, arcChArt.id()).value().isEmpty());
    assertTrue(artifacts.findVisible(ada, arcThArt.id()).value().isEmpty());
    assertTrue(artifacts.findVisible(bob, arcChArt.id()).value().isEmpty());
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            artifacts.publish(
                new ArtifactStore.PublishRequest(
                    "Late Archived",
                    ArtifactKinds.Kind.DOC,
                    "text/markdown",
                    "late.md",
                    ArtifactKinds.Scope.CHANNEL,
                    archivedCh,
                    null,
                    ada,
                    ada,
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("x".getBytes(StandardCharsets.UTF_8))));
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            artifacts.publish(
                new ArtifactStore.PublishRequest(
                    "Late Archived Thread",
                    ArtifactKinds.Kind.DOC,
                    "text/markdown",
                    "late-th.md",
                    ArtifactKinds.Scope.THREAD,
                    archivedCh,
                    arcThread,
                    ada,
                    ada,
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("x".getBytes(StandardCharsets.UTF_8))));

    // 7. Restricted thread owner who leaves the channel and later rejoins loses restricted-thread
    // participation and must NOT bypass MessagingAccess.visible via t.owner_id!
    channels.addMember(ada, ch, carol);
    threads.addParticipant(ada, resThread, carol);
    channels.removeMember(ada, ch, ada);
    channels.addMember(carol, ch, ada);
    assertTrue(
        artifacts.findVisible(ada, resArt.id()).value().isEmpty(),
        "owner who left and rejoined channel must not bypass MessagingAccess.visible");
    assertThrows(
        MessagingNotFoundException.class,
        () -> artifacts.delete(ada, resArt.id(), true),
        "owner/admin who lost restricted-thread participation cannot delete restricted artifact");
    assertTrue(artifacts.findVisible(carol, resArt.id()).value().isPresent());

    // 7b. MAJOR-2 regressions: TOCTOU publish refusal for non-members/non-participants, archived
    // channel admin delete refusal, archived thread note guard on COMPANY publish, and PERSON
    // artifact delete after leaving channel omits old channel_id/thread_id on artifact.deleted SSE!
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            artifacts.publish(
                new ArtifactStore.PublishRequest(
                    "Unauthorized Channel Upload",
                    ArtifactKinds.Kind.DOC,
                    "text/markdown",
                    "unauth-ch.md",
                    ArtifactKinds.Scope.CHANNEL,
                    privateCh,
                    null,
                    bob,
                    bob,
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("x".getBytes(StandardCharsets.UTF_8))));
    assertThrows(
        MessagingNotFoundException.class,
        () ->
            artifacts.publish(
                new ArtifactStore.PublishRequest(
                    "Unauthorized Restricted Thread Upload",
                    ArtifactKinds.Kind.DOC,
                    "text/markdown",
                    "unauth-th.md",
                    ArtifactKinds.Scope.THREAD,
                    ch,
                    resThread,
                    ada,
                    ada,
                    null,
                    null,
                    Map.of()),
                new ByteArrayInputStream("x".getBytes(StandardCharsets.UTF_8))));
    assertThrows(
        MessagingNotFoundException.class,
        () -> artifacts.delete(ada, arcChArt.id(), true),
        "admin cannot delete archived channel artifact through visible delete");
    assertThrows(
        MessagingNotFoundException.class,
        () -> artifacts.delete(ada, arcThArt.id(), true),
        "admin cannot delete archived thread artifact through visible delete");

    var archivedMsgsBefore =
        db.queryOne(
                "SELECT COUNT(*) FROM messages WHERE thread_id = ?1", r -> r.integer(0), arcThread)
            .orElse(0L);
    artifacts.publish(
        new ArtifactStore.PublishRequest(
            "Company From Archived Thread",
            ArtifactKinds.Kind.DOC,
            "text/markdown",
            "co-arc.md",
            ArtifactKinds.Scope.COMPANY,
            null,
            arcThread,
            ada,
            ada,
            null,
            null,
            Map.of()),
        new ByteArrayInputStream("co-arc".getBytes(StandardCharsets.UTF_8)));
    var archivedMsgsAfter =
        db.queryOne(
                "SELECT COUNT(*) FROM messages WHERE thread_id = ?1", r -> r.integer(0), arcThread)
            .orElse(0L);
    assertEquals(
        archivedMsgsBefore,
        archivedMsgsAfter,
        "company publish targeting an archived thread must never append a note to it");

    events.clear();
    artifacts.delete(bob, bobJoinedPersonal.id(), false);
    var bobPersDelObj =
        (Map<String, Object>)
            ai.singlr.sail.config.YamlUtil.parseMap(
                    events.stream()
                        .filter(e -> e.type() == StreamLog.EventType.ARTIFACT_DELETED)
                        .findFirst()
                        .orElseThrow()
                        .payload())
                .get("object");
    assertEquals(null, bobPersDelObj.get("channel_id"));
    assertEquals(null, bobPersDelObj.get("thread_id"));

    // 7c. MAJOR-1 regressions: ThreadQueue.latestArtifacts enforces ArtifactVisibility.clause +
    // excludes company scope across restricted threads, left channels, and archived channels!
    var queue = new ThreadQueue(db, streamLog);
    assertEquals(
        Map.of(resThread, "quartz-res.md"),
        queue.latestArtifacts(carol, List.of(resThread, arcThread)),
        "carol sees restricted thread deliverable, never archived thread");
    assertEquals(
        Map.of(),
        queue.latestArtifacts(ada, List.of(resThread, arcThread)),
        "ada who left/rejoined channel must not see restricted or archived latest_artifact");
    assertEquals(
        Map.of(),
        queue.latestArtifacts(bob, List.of(pubThread, resThread, arcThread)),
        "bob who left ch must not see pubThread, resThread, or arcThread latest_artifact");
    // Company artifact published into a clean thread does NOT populate latest_artifact (no origin
    // correlation).
    var cleanThread =
        threads
            .createThread(
                carol, ch, "th-clean", "Clean", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value()
            .id();
    artifacts.publish(
        new ArtifactStore.PublishRequest(
            "Company Only In Clean Thread",
            ArtifactKinds.Kind.DOC,
            "text/markdown",
            "co-only.md",
            ArtifactKinds.Scope.COMPANY,
            ch,
            cleanThread,
            carol,
            carol,
            null,
            null,
            Map.of()),
        new ByteArrayInputStream("co".getBytes(StandardCharsets.UTF_8)));
    assertEquals(
        Map.of(),
        queue.latestArtifacts(carol, List.of(cleanThread)),
        "company-scoped artifact must not correlate origin via latest_artifact");

    // 8. EXPLAIN QUERY PLAN: ArtifactStore visibility, thread_id, channel_id, and FTS queries use
    // indexed PK lookups!
    var findPlan =
        String.join(
            "\n",
            db.query(
                "EXPLAIN QUERY PLAN "
                    + ArtifactStore.SELECT_VISIBLE_COLS
                    + "WHERE a.id = ?2 AND"
                    + ArtifactStore.VISIBILITY_CLAUSE,
                row -> row.text(3),
                carol,
                resArt.id()));
    assertFalse(findPlan.contains("SCAN "), findPlan);
    assertFalse(findPlan.contains("AUTOMATIC"), findPlan);

    var ftsPlan =
        String.join(
            "\n",
            db.query(
                "EXPLAIN QUERY PLAN "
                    + ArtifactStore.SELECT_VISIBLE_COLS
                    + "JOIN artifacts_fts_map fm ON fm.artifact_id = a.id"
                    + " JOIN artifacts_fts ON artifacts_fts.rowid = fm.fts_rowid"
                    + " WHERE"
                    + ArtifactStore.VISIBILITY_CLAUSE
                    + " AND artifacts_fts MATCH ?2"
                    + " ORDER BY a.updated_at DESC, a.id DESC LIMIT 21",
                row -> row.text(3),
                carol,
                "\"quartz\"*"));
    assertFalse(ftsPlan.contains("SCAN a "), ftsPlan);
    assertFalse(ftsPlan.contains("SCAN cm"), ftsPlan);
    assertFalse(ftsPlan.contains("SCAN cc"), ftsPlan);
    assertFalse(ftsPlan.contains("SCAN t "), ftsPlan);
    assertFalse(ftsPlan.contains("AUTOMATIC"), ftsPlan);

    var threadListPlan =
        String.join(
            "\n",
            db.query(
                "EXPLAIN QUERY PLAN "
                    + ArtifactStore.SELECT_VISIBLE_COLS
                    + "WHERE"
                    + ArtifactStore.VISIBILITY_CLAUSE
                    + " AND a.thread_id = ?2 AND "
                    + ArtifactVisibility.threadVisibleExists("?1")
                    + " ORDER BY a.updated_at DESC, a.id DESC LIMIT 21",
                row -> row.text(3),
                carol,
                resThread));
    assertFalse(threadListPlan.contains("SCAN "), threadListPlan);
    assertFalse(threadListPlan.contains("AUTOMATIC"), threadListPlan);
  }
}
