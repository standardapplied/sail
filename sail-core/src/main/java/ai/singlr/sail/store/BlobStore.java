/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */
package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.YamlUtil;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collection;
import java.util.HashMap;
import java.util.HexFormat;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/** Verified, content-addressed blobs and deduplicated chunks, streamed through SQLite. */
public final class BlobStore {
  public static final long MAX_SIZE = 8L * 1024 * 1024 * 1024;
  private static final Map<Path, BlobRetention> RETENTION = new HashMap<>();
  private final Sqlite db;
  private final BlobRetention retention;

  public BlobStore(Sqlite db) {
    this.db = Objects.requireNonNull(db, "db");
    synchronized (RETENTION) {
      retention =
          db.path() == null
              ? db.contentRetention
              : RETENTION.computeIfAbsent(db.path(), BlobRetention::new);
    }
  }

  /**
   * Shares retention across rounds and ingests while excluding collection, across processes. A
   * waiting collector does not block new transfers from joining the active shared leases. Inside a
   * write transaction the lease is not needed: the database's write lock already keeps a collector
   * in any process from committing between a chunk and the row that references it. A read
   * transaction holds no such lock, so an ingest under one needs the lease, taken before the
   * transaction opened: see {@link #requireRetentionBeforeConnection}.
   */
  public Scope retain() {
    if (db.holdsWriteLock()) return () -> {};
    requireRetentionBeforeConnection(retention.heldSharedByCurrentThread());
    return retention.acquireShared();
  }

  /**
   * Retention is taken before the connection lock, everywhere. A collector holds exclusive
   * retention while it waits for the connection; a scope that holds the connection and waits for
   * retention would then wait for the collector forever, and every statement on the connection
   * behind them both. So a transaction scope may only enter retention it already holds.
   */
  private void requireRetentionBeforeConnection(boolean alreadyHeld) {
    if (db.inScope() && !alreadyHeld) {
      throw new IllegalStateException(
          "Take blob retention before opening a transaction, not inside one");
    }
  }

  @FunctionalInterface
  public interface Scope extends AutoCloseable {
    @Override
    void close();
  }

  public static final class NotHeld extends IllegalStateException {
    public NotHeld(String hash) {
      super("blob " + hash + " not held");
    }
  }

  public record Manifest(String hash, long size, List<String> chunkHashes) {
    public Manifest {
      requireHash(hash);
      chunkHashes = List.copyOf(chunkHashes);
      chunkHashes.forEach(BlobStore::requireHash);
      if (size < 0 || size > MAX_SIZE || chunkHashes.size() > MAX_SIZE / FastCdc.MIN + 1) {
        throw new IllegalArgumentException(
            "Invalid blob manifest size: " + hash + " (" + size + ")");
      }
      if ((size == 0) != chunkHashes.isEmpty()
          || size > (long) chunkHashes.size() * FastCdc.MAX
          || size > 0 && size <= (long) (chunkHashes.size() - 1) * FastCdc.MIN) {
        throw new IllegalArgumentException("Invalid blob manifest chunks: " + hash);
      }
    }
  }

  public String put(InputStream input) {
    try (var scope = retain()) {
      return ingest(input);
    }
  }

  private String ingest(InputStream input) {
    var digest = digest();
    var chunks = new ArrayList<String>();
    var buffer = new byte[FastCdc.MAX];
    var held = 0;
    var size = 0L;
    try {
      var eof = false;
      while (!eof || held > 0) {
        while (!eof && held < buffer.length) {
          var read = input.read(buffer, held, buffer.length - held);
          if (read == -1) eof = true;
          else if (read > 0) held += read;
          else throw new IOException("Content stream made no progress");
        }
        if (held == 0) break;
        var length = FastCdc.cut(buffer, held);
        size += length;
        if (size > MAX_SIZE)
          throw new IllegalArgumentException("Blob exceeds " + MAX_SIZE + " bytes");
        var bytes = Arrays.copyOf(buffer, length);
        digest.update(bytes);
        var hash = hash(bytes);
        putChunk(hash, bytes);
        chunks.add(hash);
        held -= length;
        System.arraycopy(buffer, length, buffer, 0, held);
      }
    } catch (IOException e) {
      throw new UncheckedIOException("Cannot read blob content", e);
    }
    var hash = hex(digest);
    publish(new Manifest(hash, size, chunks));
    return hash;
  }

  public InputStream open(String hash) {
    var manifest = manifest(hash);
    return new InputStream() {
      private int index;
      private ByteArrayInputStream current = new ByteArrayInputStream(new byte[0]);
      private boolean closed;

      private boolean advance() throws IOException {
        if (closed) throw new IOException("Blob stream is closed");
        while (current.available() == 0 && index < manifest.chunkHashes().size()) {
          current = new ByteArrayInputStream(chunk(manifest.chunkHashes().get(index++)));
        }
        return current.available() > 0;
      }

      @Override
      public int read() throws IOException {
        return advance() ? current.read() : -1;
      }

      @Override
      public int read(byte[] bytes, int offset, int length) throws IOException {
        Objects.checkFromIndexSize(offset, length, bytes.length);
        if (length == 0) return 0;
        return advance() ? current.read(bytes, offset, length) : -1;
      }

      @Override
      public void close() {
        closed = true;
        current = new ByteArrayInputStream(new byte[0]);
      }
    };
  }

  /**
   * Opens a byte-range slice {@code [offset, offset + length)} of a stored blob, seeking across
   * chunk metadata without reading skipped chunk payloads into memory.
   */
  public InputStream openRange(String hash, long offset, long length) {
    var manifest = manifest(hash);
    if (offset < 0 || length < 0 || offset > manifest.size() || length > manifest.size() - offset) {
      throw new IllegalArgumentException(
          "Range [" + offset + ", +" + length + ") out of bounds for size " + manifest.size());
    }
    if (length == 0) {
      return new ByteArrayInputStream(new byte[0]);
    }
    var hashes = manifest.chunkHashes();
    record SeekPos(int index, int skip) {}
    var pos =
        db.read(
            () -> {
              var startIndex = 0;
              var chunkStart = 0L;
              while (startIndex < hashes.size()) {
                var chunkSize = chunkSize(hashes.get(startIndex));
                if (chunkStart + chunkSize > offset) {
                  break;
                }
                chunkStart += chunkSize;
                startIndex++;
              }
              return new SeekPos(startIndex, (int) (offset - chunkStart));
            });
    final var initialIndex = pos.index();
    final var initialSkip = pos.skip();
    return new InputStream() {
      private int index = initialIndex;
      private int pendingSkip = initialSkip;
      private long remaining = length;
      private ByteArrayInputStream current = new ByteArrayInputStream(new byte[0]);
      private boolean closed;

      private boolean advance() throws IOException {
        if (closed) throw new IOException("Blob stream is closed");
        if (remaining <= 0) return false;
        while (current.available() == 0 && index < hashes.size()) {
          var bytes = chunk(hashes.get(index++));
          var skip = Math.min(pendingSkip, bytes.length);
          pendingSkip -= skip;
          current = new ByteArrayInputStream(bytes, skip, bytes.length - skip);
        }
        return current.available() > 0;
      }

      @Override
      public int read() throws IOException {
        if (!advance()) return -1;
        var b = current.read();
        if (b >= 0) remaining--;
        return b;
      }

      @Override
      public int read(byte[] bytes, int off, int len) throws IOException {
        Objects.checkFromIndexSize(off, len, bytes.length);
        if (len == 0) return 0;
        if (!advance()) return -1;
        var toRead = (int) Math.min(len, remaining);
        var n = current.read(bytes, off, toRead);
        if (n > 0) remaining -= n;
        return n;
      }

      @Override
      public void close() {
        closed = true;
        remaining = 0;
        current = new ByteArrayInputStream(new byte[0]);
      }
    };
  }

  private long chunkSize(String hash) {
    requireHash(hash);
    return db.queryOne("SELECT size FROM chunks WHERE hash = ?", r -> r.integer(0), hash)
        .orElseThrow(() -> new NotHeld(hash));
  }

  public String putText(String text) {
    return put(
        new ByteArrayInputStream(Objects.toString(text, "").getBytes(StandardCharsets.UTF_8)));
  }

  public String text(String hash) {
    try (var input = open(hash);
        var output = new ByteArrayOutputStream()) {
      input.transferTo(output);
      return output.toString(StandardCharsets.UTF_8);
    } catch (IOException e) {
      throw new UncheckedIOException("Cannot read blob " + hash, e);
    }
  }

  public void requireHeld(String hash) {
    if (!has(hash)) throw new NotHeld(hash);
  }

  public boolean has(String hash) {
    requireHash(hash);
    return db.queryOne("SELECT 1 FROM blobs WHERE hash = ?", r -> r.integer(0), hash).isPresent();
  }

  public Set<String> missing(Collection<String> hashes) {
    var missing = new LinkedHashSet<String>();
    for (var hash : hashes) if (!has(hash)) missing.add(hash);
    return missing;
  }

  public Set<String> missingChunks(Collection<String> hashes) {
    var missing = new LinkedHashSet<String>();
    for (var hash : hashes) {
      requireHash(hash);
      if (db.queryOne("SELECT 1 FROM chunks WHERE hash = ?", r -> r.integer(0), hash).isEmpty()) {
        missing.add(hash);
      }
    }
    return missing;
  }

  public Manifest manifest(String hash) {
    requireHash(hash);
    return db.queryOne(
            "SELECT size, chunks FROM blobs WHERE hash = ?",
            r -> new Manifest(hash, r.integer(0), chunkHashes(r.text(1))),
            hash)
        .orElseThrow(() -> new NotHeld(hash));
  }

  private static final int MAX_MANIFEST_BYTES = 1024 * 1024;

  private static List<String> chunkHashes(String json) {
    var map = YamlUtil.parseJsonLine("{\"chunks\":" + json + "}", MAX_MANIFEST_BYTES);
    return ((List<?>) map.get("chunks")).stream().map(Object::toString).toList();
  }

  public byte[] chunk(String hash) {
    requireHash(hash);
    return db.queryOne("SELECT bytes FROM chunks WHERE hash = ?", r -> r.bytes(0), hash)
        .orElseThrow(() -> new IllegalStateException("chunk " + hash + " not held"));
  }

  public void putChunk(String hash, byte[] bytes) {
    requireHash(hash);
    if (bytes.length == 0 || bytes.length > FastCdc.MAX || !hash(bytes).equals(hash)) {
      throw new IllegalArgumentException("Invalid chunk " + hash + ": size or SHA-256 mismatch");
    }
    db.transaction(
        () ->
            db.execute(
                "INSERT OR IGNORE INTO chunks (hash, size, bytes) VALUES (?, ?, ?)",
                hash,
                bytes.length,
                bytes));
  }

  public void assemble(Manifest manifest) {
    try (var scope = retain()) {
      verifyAndPublish(manifest);
    }
  }

  private void verifyAndPublish(Manifest manifest) {
    var digest = digest();
    var size = 0L;
    for (var hash : manifest.chunkHashes()) {
      var bytes = chunk(hash);
      size += bytes.length;
      digest.update(bytes);
    }
    if (size != manifest.size() || !hex(digest).equals(manifest.hash())) {
      throw new IllegalArgumentException(
          "Invalid blob " + manifest.hash() + ": size or SHA-256 mismatch");
    }
    publish(manifest);
  }

  private void publish(Manifest manifest) {
    db.transaction(
        () ->
            db.execute(
                "INSERT OR IGNORE INTO blobs (hash, size, chunks, created_at) VALUES (?, ?, ?, ?)",
                manifest.hash(),
                manifest.size(),
                YamlUtil.dumpJson(manifest.chunkHashes()),
                DateTimeUtils.now()));
  }

  /**
   * Frees every blob and chunk nothing in {@code project_files} references; returns bytes freed.
   */
  public long collectUnreferenced() {
    requireRetentionBeforeConnection(false);
    try (var scope = retention.acquireExclusive()) {
      return collect();
    }
  }

  /** The chunk bytes a collection would free now, read without freeing anything. */
  public long collectable() {
    return db.read(
        () -> {
          var live = liveChunks(references());
          var bytes = 0L;
          for (var chunk : chunkSizes()) {
            if (!live.contains(chunk.hash())) bytes += chunk.size();
          }
          return bytes;
        });
  }

  private long collect() {
    return db.transaction(
        () -> {
          var retained = references();
          for (var hash : db.query("SELECT hash FROM blobs", r -> r.text(0))) {
            if (!retained.contains(hash)) db.execute("DELETE FROM blobs WHERE hash = ?", hash);
          }
          var live = liveChunks(retained);
          var freed = 0L;
          for (var chunk : chunkSizes()) {
            if (!live.contains(chunk.hash())) {
              db.execute("DELETE FROM chunks WHERE hash = ?", chunk.hash());
              freed += chunk.size();
            }
          }
          return freed;
        });
  }

  private Set<String> liveChunks(Set<String> retained) {
    var live = new LinkedHashSet<String>();
    for (var hash : db.query("SELECT hash FROM blobs", r -> r.text(0))) {
      if (retained.contains(hash)) live.addAll(manifest(hash).chunkHashes());
    }
    return live;
  }

  private List<ChunkSize> chunkSizes() {
    return db.query("SELECT hash, size FROM chunks", r -> new ChunkSize(r.text(0), r.integer(1)));
  }

  /**
   * Every blob hash still referenced by {@code project_files}, {@code artifacts}, or {@code
   * knowledge_*}.
   */
  public Set<String> references() {
    var live = new LinkedHashSet<>(new FileStore(db).liveContentHashes());
    addReferencedHashes(live, "artifacts");
    addReferencedHashes(live, "knowledge_files");
    addReferencedHashes(live, "knowledge_revisions");
    return live;
  }

  private void addReferencedHashes(Set<String> live, String tableName) {
    var exists =
        db.queryOne(
                "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1",
                r -> r.integer(0),
                tableName)
            .isPresent();
    if (exists) {
      live.addAll(db.query("SELECT DISTINCT content_hash FROM " + tableName, r -> r.text(0)));
    }
  }

  private record ChunkSize(String hash, long size) {}

  public static String hash(byte[] bytes) {
    return HexFormat.of().formatHex(digest().digest(bytes));
  }

  public static String hash(InputStream input) {
    var digest = digest();
    var buffer = new byte[64 * 1024];
    try {
      for (var read = input.read(buffer); read != -1; read = input.read(buffer)) {
        digest.update(buffer, 0, read);
      }
      return hex(digest);
    } catch (IOException e) {
      throw new UncheckedIOException("Cannot hash content", e);
    }
  }

  private static String hex(MessageDigest digest) {
    return HexFormat.of().formatHex(digest.digest());
  }

  private static MessageDigest digest() {
    try {
      return MessageDigest.getInstance("SHA-256");
    } catch (NoSuchAlgorithmException e) {
      throw new IllegalStateException("SHA-256 is unavailable", e);
    }
  }

  public static void requireHash(String hash) {
    if (hash == null || !hash.matches("[0-9a-f]{64}")) {
      throw new IllegalArgumentException("Invalid content hash: " + hash);
    }
  }
}
