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
    assertTrue(artifacts.delete(admin.id(), handbook.id(), true).value());
    assertTrue(artifacts.findVisible(ada.id(), handbook.id()).value().isEmpty());
  }
}
