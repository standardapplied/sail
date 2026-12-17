/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.config.YamlUtil;
import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.time.Instant;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Which database this is: minted with it, kept by upgrades and copies, never by another one. */
class DatabaseCatalogTest {

  @TempDir Path dir;

  private static Sqlite migrated(Path file) {
    var db = Sqlite.open(file);
    new SchemaManager(db).migrate();
    return db;
  }

  @Test
  void everyDatabaseIsMintedItsOwnRandomCatalogIdThatUpgradesAndCopiesKeep() {
    try (var db = migrated(dir.resolve("a.db"));
        var other = migrated(dir.resolve("b.db"))) {
      var id = new DatabaseCatalog(db).id();
      assertTrue(id.matches("[0-9a-f]{32}"), id);
      assertNotEquals(id, new DatabaseCatalog(other).id());

      new SchemaManager(db).migrate();
      db.execute("VACUUM INTO ?", dir.resolve("copy.db").toString());

      assertEquals(id, new DatabaseCatalog(db).id());
      try (var copy = migrated(dir.resolve("copy.db"))) {
        assertEquals(id, new DatabaseCatalog(copy).id());
      }
    }
  }

  @Test
  void aNodeRecordsTheFirstMainCatalogItIsOfferedAndKeepsItWhateverItIsOfferedNext() {
    try (var db = migrated(dir.resolve("node.db"))) {
      var catalog = new DatabaseCatalog(db);
      assertEquals(Optional.empty(), catalog.main());

      assertEquals("aaaa", catalog.recordMain("aaaa"));
      assertEquals("aaaa", catalog.recordMain("bbbb"));

      assertEquals(Optional.of("aaaa"), catalog.main());
      assertEquals(List.of(1L), db.query("SELECT count(*) FROM catalog", row -> row.integer(0)));
    }
  }

  @Test
  void aBoxThatIsNoLongerANodeForgetsMainsCatalogAndRecordsTheNextItIsOffered() {
    try (var db = migrated(dir.resolve("node.db"))) {
      var catalog = new DatabaseCatalog(db);
      catalog.recordMain("aaaa");

      catalog.forgetMain();

      assertEquals(Optional.empty(), catalog.main());
      assertEquals("bbbb", catalog.recordMain("bbbb"));
    }
  }

  @Test
  void aBlankCatalogIsNeverRecorded() {
    try (var db = migrated(dir.resolve("node.db"))) {
      var catalog = new DatabaseCatalog(db);

      assertThrows(IllegalArgumentException.class, () -> catalog.recordMain(" "));

      assertEquals(Optional.empty(), catalog.main());
    }
  }

  @Test
  void displayNameStartsEmptyTrimsClearsAndRefusesInvalidNames() {
    try (var db = migrated(dir.resolve("named.db"))) {
      var catalog = new DatabaseCatalog(db);
      assertEquals(Optional.empty(), catalog.name());

      assertEquals(Optional.of("Standard Applied"), catalog.rename("  Standard Applied  "));
      assertEquals(Optional.of("Standard Applied"), catalog.name());

      assertEquals(Optional.empty(), catalog.rename(null));
      assertEquals(Optional.empty(), catalog.name());

      assertThrows(IllegalArgumentException.class, () -> catalog.rename("   "));
      assertThrows(IllegalArgumentException.class, () -> catalog.rename("\u3000"));
      assertThrows(
          IllegalArgumentException.class,
          () -> catalog.rename("a".repeat(DatabaseCatalog.NAME_MAX + 1)));
      assertThrows(IllegalArgumentException.class, () -> catalog.rename("Bad\nName"));
      assertThrows(IllegalArgumentException.class, () -> catalog.rename("Acme\n"));
      assertThrows(IllegalArgumentException.class, () -> catalog.rename("\u0000Acme"));
      assertThrows(IllegalArgumentException.class, () -> catalog.rename("Bad\0Name"));
    }
  }

  @Test
  void companyLogoValidatesSquarePngStoresEtagAndClears() {
    try (var db = migrated(dir.resolve("logo.db"))) {
      var catalog = new DatabaseCatalog(db);
      assertEquals(Optional.empty(), catalog.logo());
      assertEquals(Optional.empty(), catalog.logoEtag());

      var png64 = minimalPng(64, 64, new byte[] {1, 2, 3, 4});
      var saved = catalog.setLogo(png64);
      var expectedEtag = Secrets.hash(png64).substring(0, 16);
      assertEquals(expectedEtag, saved.etag());
      assertTrue(saved.etag().matches("[0-9a-f]{16}"), saved.etag());
      assertArrayEquals(png64, saved.bytes());
      assertEquals(Optional.of(expectedEtag), catalog.logoEtag());
      var loaded = catalog.logo().orElseThrow();
      assertArrayEquals(png64, loaded.bytes());
      assertEquals(expectedEtag, loaded.etag());

      var pngMin = minimalPng(32, 32, new byte[0]);
      assertEquals(Secrets.hash(pngMin).substring(0, 16), catalog.setLogo(pngMin).etag());
      var pngMax = minimalPng(1024, 1024, new byte[0]);
      assertEquals(Secrets.hash(pngMax).substring(0, 16), catalog.setLogo(pngMax).etag());

      catalog.clearLogo();
      assertEquals(Optional.empty(), catalog.logo());
      assertEquals(Optional.empty(), catalog.logoEtag());

      assertThrows(IllegalArgumentException.class, () -> catalog.setLogo(null));
      assertThrows(IllegalArgumentException.class, () -> catalog.setLogo(new byte[0]));
      assertThrows(
          IllegalArgumentException.class,
          () ->
              catalog.setLogo(
                  "<svg xmlns='http://www.w3.org/2000/svg'/>".getBytes(StandardCharsets.UTF_8)));
      assertThrows(
          IllegalArgumentException.class,
          () -> catalog.setLogo(new byte[DatabaseCatalog.LOGO_MAX_BYTES + 1]));
      assertThrows(
          IllegalArgumentException.class, () -> catalog.setLogo(minimalPng(64, 32, new byte[0])));
      assertThrows(
          IllegalArgumentException.class, () -> catalog.setLogo(minimalPng(31, 31, new byte[0])));
      assertThrows(
          IllegalArgumentException.class,
          () -> catalog.setLogo(minimalPng(1025, 1025, new byte[0])));

      // Wrong IHDR length
      var badIhdrLen = minimalPng(64, 64, new byte[0]);
      badIhdrLen[11] = 12;
      assertThrows(IllegalArgumentException.class, () -> catalog.setLogo(badIhdrLen));

      // Wrong first chunk type
      var badFirstChunk = minimalPng(64, 64, new byte[0]);
      badFirstChunk[12] = 'X';
      assertThrows(IllegalArgumentException.class, () -> catalog.setLogo(badFirstChunk));

      // Missing IEND (truncated right after IHDR)
      var noIend = new byte[33];
      System.arraycopy(png64, 0, noIend, 0, 33);
      assertThrows(IllegalArgumentException.class, () -> catalog.setLogo(noIend));

      // Truncated trailing chunk header (< 12 bytes after IHDR)
      var shortTrailer = new byte[37];
      System.arraycopy(png64, 0, shortTrailer, 0, 37);
      assertThrows(IllegalArgumentException.class, () -> catalog.setLogo(shortTrailer));

      // Chunk length extends past EOF (and unsigned 32-bit overflow guard)
      var hugeChunk = minimalPng(64, 64, new byte[] {1, 2});
      hugeChunk[33] = (byte) 0xFF;
      hugeChunk[34] = (byte) 0xFF;
      hugeChunk[35] = (byte) 0xFF;
      hugeChunk[36] = (byte) 0xFF;
      assertThrows(IllegalArgumentException.class, () -> catalog.setLogo(hugeChunk));

      // Trailing garbage after IEND
      var trailing = new byte[pngMin.length + 1];
      System.arraycopy(pngMin, 0, trailing, 0, pngMin.length);
      assertThrows(IllegalArgumentException.class, () -> catalog.setLogo(trailing));

      // Non-zero IEND length
      var badIend = new ByteArrayOutputStream();
      badIend.writeBytes(noIend);
      badIend.writeBytes(ByteBuffer.allocate(4).putInt(1).array());
      badIend.writeBytes("IEND".getBytes(StandardCharsets.US_ASCII));
      badIend.write(0);
      badIend.writeBytes(new byte[4]);
      assertThrows(IllegalArgumentException.class, () -> catalog.setLogo(badIend.toByteArray()));

      // Non-ASCII-letter chunk types (0x00000000 and "<svg")
      var zeroType = new ByteArrayOutputStream();
      zeroType.writeBytes(noIend);
      zeroType.writeBytes(new byte[12]);
      writeChunk(zeroType, "IEND", new byte[0]);
      assertThrows(IllegalArgumentException.class, () -> catalog.setLogo(zeroType.toByteArray()));

      var svgChunk = new ByteArrayOutputStream();
      svgChunk.writeBytes(noIend);
      writeChunk(svgChunk, "<svg", new byte[0]);
      writeChunk(svgChunk, "IEND", new byte[0]);
      assertThrows(IllegalArgumentException.class, () -> catalog.setLogo(svgChunk.toByteArray()));

      // Duplicate IHDR chunk
      var dupIhdr = new ByteArrayOutputStream();
      dupIhdr.writeBytes(noIend);
      var ihdrData =
          ByteBuffer.allocate(13).putInt(64).putInt(64).put((byte) 8).put((byte) 6).array();
      writeChunk(dupIhdr, "IHDR", ihdrData);
      writeChunk(dupIhdr, "IEND", new byte[0]);
      assertThrows(IllegalArgumentException.class, () -> catalog.setLogo(dupIhdr.toByteArray()));
    }
  }

  @Test
  void metadataMutationsEmitCompanyWideServerChangedOnlyWhenCatalogActuallyChanges() {
    try (var db = migrated(dir.resolve("events.db"))) {
      var emitted = new ArrayList<Map.Entry<StreamLog.Event, StreamLog.Audience>>();
      var log = new StreamLog(db, (event, audience) -> emitted.add(Map.entry(event, audience)));
      var clock = InstantSource.fixed(Instant.parse("2026-12-01T09:00:00Z"));
      var catalog = new DatabaseCatalog(db);

      // No-op clear when unset emits nothing
      assertEquals(0L, catalog.updateName(null, log, clock).seq());
      assertEquals(0L, catalog.removeLogo(log, clock).seq());
      assertEquals(List.of(), emitted);

      // Rename emits server.changed to company audience
      var renamed = catalog.updateName("  Acme  ", log, clock);
      assertEquals(1L, renamed.seq());
      assertEquals("Acme", renamed.value().name());
      assertEquals(1, emitted.size());
      assertEquals(StreamLog.EventType.SERVER_CHANGED, emitted.getFirst().getKey().type());
      assertEquals(StreamLog.Audience.company(), emitted.getFirst().getValue());
      assertEquals(
          Map.of("server", Map.of("id", catalog.id(), "name", "Acme")),
          YamlUtil.parseMap(emitted.getFirst().getKey().payload()).get("object"));

      // No-op rename with same value emits nothing
      emitted.clear();
      assertEquals(1L, catalog.updateName("Acme", log, clock).seq());
      assertEquals(List.of(), emitted);

      // Setting logo emits server.changed carrying both name and logo
      var png = minimalPng(64, 64, new byte[] {7, 8, 9});
      var withLogo = catalog.updateLogo(png, log, clock);
      assertEquals(2L, withLogo.seq());
      assertEquals(1, emitted.size());
      assertEquals(
          Map.of(
              "server",
              Map.of(
                  "id",
                  catalog.id(),
                  "name",
                  "Acme",
                  "logo",
                  Map.of("url", "/v1/server/logo", "etag", withLogo.value().logoEtag()))),
          YamlUtil.parseMap(emitted.getFirst().getKey().payload()).get("object"));

      // Re-uploading identical logo bytes is a no-op (skips BLOB UPDATE and emits nothing)
      emitted.clear();
      var beforeNoopLogo = db.statements();
      assertEquals(2L, catalog.updateLogo(png, log, clock).seq());
      assertEquals(4L, db.statements() - beforeNoopLogo, "BEGIN + metadata + position + COMMIT");
      assertEquals(List.of(), emitted);

      // Removing logo emits server.changed without logo
      var cleared = catalog.removeLogo(log, clock);
      assertEquals(3L, cleared.seq());
      assertEquals(1, emitted.size());
      assertEquals(
          Map.of("server", Map.of("id", catalog.id(), "name", "Acme")),
          YamlUtil.parseMap(emitted.getFirst().getKey().payload()).get("object"));

      // Second remove is a no-op
      emitted.clear();
      assertEquals(3L, catalog.removeLogo(log, clock).seq());
      assertEquals(List.of(), emitted);
    }
  }

  @Test
  void privacyAndRlDefaultsStartFailClosedAndToggleAtomicallyWithServerChanged() {
    try (var db = migrated(dir.resolve("privacy.db"))) {
      var emitted = new ArrayList<Map.Entry<StreamLog.Event, StreamLog.Audience>>();
      var log = new StreamLog(db, (event, audience) -> emitted.add(Map.entry(event, audience)));
      var clock = InstantSource.fixed(Instant.parse("2026-12-01T09:00:00Z"));
      var catalog = new DatabaseCatalog(db);

      // Fail-closed defaults
      assertFalse(catalog.cloakDefault());
      assertFalse(catalog.rlOptIn());
      assertFalse(catalog.metadata().cloakDefault());
      assertFalse(catalog.metadata().rlOptIn());

      // No-op update to false emits nothing
      assertEquals(0L, catalog.updateSettings(false, null, false, false, log, clock).seq());
      assertEquals(List.of(), emitted);

      // Enabling cloak_default emits server.changed carrying cloak_default: true (omitting false
      // rl)
      var cloakOn = catalog.updateSettings(false, null, true, null, log, clock);
      assertEquals(1L, cloakOn.seq());
      assertTrue(cloakOn.value().cloakDefault());
      assertFalse(cloakOn.value().rlOptIn());
      assertTrue(catalog.cloakDefault());
      assertFalse(catalog.rlOptIn());
      assertEquals(1, emitted.size());
      assertEquals(
          Map.of("server", Map.of("id", catalog.id(), "cloak_default", true)),
          YamlUtil.parseMap(emitted.getFirst().getKey().payload()).get("object"));

      // Enabling rl_opt_in alongside name preserves cloak_default
      emitted.clear();
      var both = catalog.updateSettings(true, "Stead", null, true, log, clock);
      assertEquals(2L, both.seq());
      assertEquals("Stead", both.value().name());
      assertTrue(both.value().cloakDefault());
      assertTrue(both.value().rlOptIn());
      assertTrue(catalog.rlOptIn());
      assertEquals(
          Map.of(
              "server",
              Map.of(
                  "id", catalog.id(), "name", "Stead", "cloak_default", true, "rl_opt_in", true)),
          YamlUtil.parseMap(emitted.getFirst().getKey().payload()).get("object"));

      // Updating logo preserves cloak_default and rl_opt_in
      emitted.clear();
      var png = minimalPng(64, 64, new byte[] {4, 5, 6});
      var withLogo = catalog.updateLogo(png, log, clock);
      assertTrue(withLogo.value().cloakDefault());
      assertTrue(withLogo.value().rlOptIn());

      // Disabling both omits both flags from server.changed while keeping name and logo
      emitted.clear();
      var off = catalog.updateSettings(false, null, false, false, log, clock);
      assertFalse(off.value().cloakDefault());
      assertFalse(off.value().rlOptIn());
      assertEquals("Stead", off.value().name());
      assertEquals(withLogo.value().logoEtag(), off.value().logoEtag());
      assertEquals(
          Map.of(
              "server",
              Map.of(
                  "id",
                  catalog.id(),
                  "name",
                  "Stead",
                  "logo",
                  Map.of("url", "/v1/server/logo", "etag", withLogo.value().logoEtag()))),
          YamlUtil.parseMap(emitted.getFirst().getKey().payload()).get("object"));
    }
  }

  private static byte[] minimalPng(int width, int height, byte[] idatPayload) {
    var out = new ByteArrayOutputStream();
    out.writeBytes(new byte[] {(byte) 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A});
    var ihdr =
        ByteBuffer.allocate(13).putInt(width).putInt(height).put((byte) 8).put((byte) 6).array();
    writeChunk(out, "IHDR", ihdr);
    if (idatPayload.length > 0) {
      writeChunk(out, "IDAT", idatPayload);
    }
    writeChunk(out, "IEND", new byte[0]);
    return out.toByteArray();
  }

  private static void writeChunk(ByteArrayOutputStream out, String type, byte[] data) {
    out.writeBytes(ByteBuffer.allocate(4).putInt(data.length).array());
    out.writeBytes(type.getBytes(StandardCharsets.US_ASCII));
    out.writeBytes(data);
    out.writeBytes(new byte[4]);
  }
}
