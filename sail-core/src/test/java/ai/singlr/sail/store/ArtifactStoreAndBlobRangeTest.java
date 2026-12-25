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
}
