/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.identity.ActingAs;
import java.nio.file.Path;
import java.util.List;
import java.util.Set;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

@ActingAs
class FileStoreTest {

  @TempDir Path tempDir;
  private Sqlite db;
  private FileStore files;

  @BeforeEach
  void setUp() {
    db = Sqlite.open(tempDir.resolve("test.db"));
    new SchemaManager(db).migrate();
    files = new FileStore(db);
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  private String id(String path) {
    return FileStore.idOf("acme", path);
  }

  @Test
  void reprojectMovesFilesToTheNewProjectName() {
    ContentFixtures.put(files, "old", "a.txt", "AAA");
    ContentFixtures.put(files, "old", "dir/b.txt", "BBB");

    files.reproject("old", "renamed");

    assertTrue(files.find("old", "a.txt").isEmpty(), "nothing left under the old project");
    assertEquals("AAA", ContentFixtures.text(files, "renamed", "a.txt"));
    assertEquals("BBB", ContentFixtures.text(files, "renamed", "dir/b.txt"));
  }

  @Test
  void reprojectToTheSameNameLeavesFilesIntact() {
    ContentFixtures.put(files, "old", "a.txt", "AAA");

    files.reproject("old", "old");

    assertEquals("AAA", ContentFixtures.text(files, "old", "a.txt"));
  }

  @Test
  void aCopyIsThisBoxsAsAnyVersionItHasInFlightUntilOneLandsAndThatOneAlone() {
    var first = files.blobs().putText("first");
    var second = files.blobs().putText("second");
    var third = files.blobs().putText("third");

    files.recordMaterialized(id("known"), first, 0644);

    assertEquals(MaterializedFiles.Copy.SETTLED, files.copyOf(id("known"), first, 0644));
    assertEquals(
        MaterializedFiles.Copy.PERSONS,
        files.copyOf(id("known"), first, 0600),
        "a chmod is a person's");
    assertEquals(
        MaterializedFiles.Copy.PERSONS,
        files.copyOf(id("known"), second, 0644),
        "an edit is a person's");
    assertEquals(
        MaterializedFiles.Copy.PERSONS,
        files.copyOf(id("other"), first, 0644),
        "no record, a person's");
    files.recordWriting(id("known"), second, 0600);
    files.recordWriting(id("known"), third, 0644);
    assertEquals(
        MaterializedFiles.Copy.OURS,
        files.copyOf(id("known"), first, 0644),
        "the version that landed stays this box's while writes are in flight");
    assertEquals(
        MaterializedFiles.Copy.OURS,
        files.copyOf(id("known"), second, 0600),
        "so does every write in flight, whether or not it landed");
    assertEquals(MaterializedFiles.Copy.OURS, files.copyOf(id("known"), third, 0644));
    files.recordMaterialized(id("known"), third, 0644);
    assertEquals(MaterializedFiles.Copy.SETTLED, files.copyOf(id("known"), third, 0644));
    assertEquals(
        MaterializedFiles.Copy.PERSONS,
        files.copyOf(id("known"), first, 0644),
        "once a write landed, a hand revert to an earlier version is a person's");
    assertEquals(MaterializedFiles.Copy.PERSONS, files.copyOf(id("known"), second, 0600));
    files.forgetMaterialized(id("known"));
    assertEquals(MaterializedFiles.Copy.PERSONS, files.copyOf(id("known"), third, 0644));
  }

  @Test
  void anUndecidedCopyIsNeitherThisBoxsNorAPersonsUntilAVersionThisBoxWritesLandsInItsPlace() {
    var undecided = files.blobs().putText("undecided");
    var next = files.blobs().putText("next");

    files.recordUndecided(id("doubt"), undecided, 0644);

    assertEquals(MaterializedFiles.Copy.UNDECIDED, files.copyOf(id("doubt"), undecided, 0644));
    assertEquals(MaterializedFiles.Copy.PERSONS, files.copyOf(id("doubt"), undecided, 0600));
    files.recordUndecided(id("doubt"), next, 0644);
    assertEquals(
        MaterializedFiles.Copy.PERSONS,
        files.copyOf(id("doubt"), next, 0644),
        "one undecided copy per file, the first the seed met");
    files.recordWriting(id("doubt"), next, 0644);
    assertEquals(MaterializedFiles.Copy.OURS, files.copyOf(id("doubt"), next, 0644));
    assertEquals(
        MaterializedFiles.Copy.UNDECIDED,
        files.copyOf(id("doubt"), undecided, 0644),
        "a write in flight leaves the undecided copy as it is: it may still be on disk");
    files.recordMaterialized(id("doubt"), next, 0644);
    assertEquals(MaterializedFiles.Copy.SETTLED, files.copyOf(id("doubt"), next, 0644));
    assertEquals(
        MaterializedFiles.Copy.PERSONS,
        files.copyOf(id("doubt"), undecided, 0644),
        "a write that landed in its place retires it");
    files.recordUndecided(id("doubt"), undecided, 0644);
    assertEquals(
        MaterializedFiles.Copy.PERSONS,
        files.copyOf(id("doubt"), undecided, 0644),
        "nor is one recorded beside what this box holds");
  }

  @Test
  void publishingAVersionRecordsItAsThisBoxs() {
    ContentFixtures.put(files, "acme", "pub.txt", "v1");
    var row = files.find("acme", "pub.txt").orElseThrow();

    assertTrue(
        files.copyOf(id("pub.txt"), row.contentHash(), row.mode()).ours(),
        "a copy on disk holding a version this box published is never a lost edit");
    ContentFixtures.put(files, "acme", "pub.txt", "v2");
    assertTrue(
        files.copyOf(id("pub.txt"), row.contentHash(), row.mode()).ours(),
        "the version before stays this box's until the materialize that follows lands");
    assertTrue(row.holds(row.contentHash(), row.mode()));
    assertFalse(row.holds(row.contentHash(), row.mode() ^ 0100));
  }

  @Test
  void aRecordIsValidatedBeforeItIsWritten() {
    var hash = files.blobs().putText("x");
    assertThrows(IllegalArgumentException.class, () -> files.recordMaterialized(" ", hash, 0644));
    assertThrows(
        IllegalArgumentException.class, () -> files.recordMaterialized(id("x"), "nothash", 0644));
    assertThrows(
        IllegalArgumentException.class, () -> files.recordMaterialized(id("x"), hash, 01000));
  }

  @Test
  void theRecordGoesWithAnErasureAndMovesWithARename() {
    ContentFixtures.put(files, "acme", "a.txt", "v1");
    ContentFixtures.put(files, "acme", "gone.txt", "old");
    files.delete("acme", "gone.txt");
    var hash = files.find("acme", "a.txt").orElseThrow().contentHash();
    var old = files.blobs().putText("old");
    files.recordMaterialized(id("a.txt"), hash, 0644);
    files.recordMaterialized(id("gone.txt"), old, 0644);

    ContentFixtures.put(files, "acme", "doubt.txt", "current");
    files.forgetMaterialized(id("doubt.txt"));
    files.recordUndecided(id("doubt.txt"), old, 0644);

    files.reproject("acme", "globex");

    assertEquals(
        MaterializedFiles.Copy.UNDECIDED,
        files.copyOf("globex/doubt.txt", old, 0644),
        "an undecided copy stays undecided under the new name, never a person's to publish");
    assertTrue(files.copyOf("globex/a.txt", hash, 0644).ours(), "re-keyed with the row");
    assertTrue(
        files.copyOf("globex/gone.txt", old, 0644).ours(), "a deleted file's copy moves too");
    assertFalse(files.copyOf(id("a.txt"), hash, 0644).ours());
    files.eraseRow("globex/a.txt");
    assertFalse(files.copyOf("globex/a.txt", hash, 0644).ours(), "the record went with the row");
    assertTrue(files.find("globex", "a.txt").isEmpty());
  }

  @Test
  void putAndFindAndList() {
    ContentFixtures.put(files, "acme", "a.txt", "AAA");
    ContentFixtures.put(files, "acme", "dir/b.txt", "BBB");

    assertEquals("AAA", ContentFixtures.text(files, "acme", "a.txt"));
    assertEquals(
        List.of("a.txt", "dir/b.txt"),
        files.list("acme").stream().map(FileStore.FileRow::path).toList());
  }

  @Test
  void deleteReturnsFalseWhenAbsentAndTrueWhenPresent() {
    assertFalse(files.delete("acme", "missing"));
    ContentFixtures.put(files, "acme", "a.txt", "AAA");
    assertTrue(files.delete("acme", "a.txt"));
    assertTrue(files.find("acme", "a.txt").isEmpty());
  }

  @Test
  void liveContentHashesTracksLiveFilesOnly() {
    ContentFixtures.put(files, "acme", "a.txt", "AAA");
    ContentFixtures.put(files, "acme", "b.txt", "BBB");
    var aHash = files.find("acme", "a.txt").orElseThrow().contentHash();
    var bHash = files.find("acme", "b.txt").orElseThrow().contentHash();
    files.delete("acme", "a.txt");

    assertEquals(Set.of(bHash), files.liveContentHashes());
    assertFalse(files.liveContentHashes().contains(aHash));
  }

  @Test
  void aFileRowMustBeOwnerReadable() {
    var hash = files.blobs().putText("x");

    assertThrows(
        IllegalArgumentException.class,
        () -> new FileStore.FileRow("acme", "dark", hash, 1, 0000, "text"));
    assertThrows(
        IllegalArgumentException.class,
        () -> new FileStore.FileRow("acme", "dark", hash, 1, 0200, "text"));
    assertEquals(0400, new FileStore.FileRow("acme", "ro", hash, 1, 0400, "text").mode());
  }
}
