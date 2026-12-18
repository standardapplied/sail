/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.helios;

import ai.singlr.sail.common.PrivateDirectory;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.traces.ColdTraceStore;
import ai.singlr.sail.traces.GzipJsonlFiles;
import com.standardapplied.helios.session.store.SessionConflictException;
import com.standardapplied.helios.session.store.SessionEntry;
import com.standardapplied.helios.session.store.SessionEntryJson;
import com.standardapplied.helios.session.store.SessionStore;
import com.standardapplied.helios.session.store.SessionStoreException;
import com.standardapplied.helios.session.store.StoredSession;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Crash-proof Helios {@link SessionStore} backed by concatenated Java stdlib GZIP JSONL files under
 * {@code <sessionsDir>/<sessionId>.jsonl.gz} (zero extra native zstd/JNI dependency and zero {@code
 * chat_items} writes to {@code sail.db}).
 *
 * <p>Enforces strict optimistic concurrency ({@link SessionConflictException}) per session via
 * striped locks and optionally mirrors every appended {@link SessionEntry} into an active {@link
 * ColdTraceStore} run when bound via {@link #bindTrace}.
 */
public final class ColdTraceSessionStore implements SessionStore {

  private static final int LOCK_STRIPES = 64;
  private static final String SESSIONS_SUBDIR = "sessions";

  private final Path sessionsDir;
  private final ColdTraceStore coldTraces;
  private final Object[] lockStripes = createStripes();
  private final ConcurrentHashMap<String, String> activeTraceBySession = new ConcurrentHashMap<>();

  /** Opens a standalone session store under {@code tracesDir/sessions}. */
  public static ColdTraceSessionStore underTracesDir(Path tracesDir) {
    Objects.requireNonNull(tracesDir, "tracesDir");
    return new ColdTraceSessionStore(tracesDir.resolve(SESSIONS_SUBDIR), null);
  }

  /** Opens a session store alongside {@code coldTraces} (under {@code tracesDir/sessions}). */
  public static ColdTraceSessionStore of(ColdTraceStore coldTraces) {
    Objects.requireNonNull(coldTraces, "coldTraces");
    return new ColdTraceSessionStore(coldTraces.tracesDir().resolve(SESSIONS_SUBDIR), coldTraces);
  }

  private ColdTraceSessionStore(Path sessionsDir, ColdTraceStore coldTraces) {
    var normalized = sessionsDir.toAbsolutePath().normalize();
    try {
      if (normalized.getParent() != null) {
        Files.createDirectories(normalized.getParent());
      }
      this.sessionsDir = PrivateDirectory.ensure(normalized).toRealPath();
    } catch (IOException e) {
      throw new UncheckedIOException("Failed to initialize sessions directory " + normalized, e);
    }
    this.coldTraces = coldTraces;
  }

  /** Binds {@code sessionId} to mirror subsequent appended entries into {@code traceId}. */
  public void bindTrace(String sessionId, String traceId) {
    var safeSession = validateSessionId(sessionId);
    var safeTrace = ColdTraceStore.requireSafeTraceId(traceId);
    activeTraceBySession.put(safeSession, safeTrace);
  }

  /** Unbinds {@code traceId} mirroring from {@code sessionId} when it is still the bound trace. */
  public void unbindTrace(String sessionId, String traceId) {
    if (Strings.isBlank(sessionId) || Strings.isBlank(traceId)) {
      return;
    }
    activeTraceBySession.remove(sessionId.trim(), traceId.trim());
  }

  @Override
  public StoredSession load(String sessionId) {
    var safeId = validateSessionId(sessionId);
    synchronized (lockOf(safeId)) {
      var file = sessionFile(safeId);
      if (!Files.exists(file)) {
        return new StoredSession(safeId, 0L, List.of());
      }
      var entries = readEntriesLocked(file);
      return StoredSession.fold(safeId, entries.size(), entries);
    }
  }

  @Override
  public void append(String sessionId, long expectedLastSeq, List<SessionEntry> entries) {
    var safeId = validateSessionId(sessionId);
    Objects.requireNonNull(entries, "entries");
    if (expectedLastSeq < 0L) {
      throw new IllegalArgumentException("expectedLastSeq must be >= 0: " + expectedLastSeq);
    }
    List<String> serialized;
    synchronized (lockOf(safeId)) {
      var file = sessionFile(safeId);
      var existingCount = Files.exists(file) ? readLinesLocked(file).size() : 0L;
      if (existingCount != expectedLastSeq) {
        throw new SessionConflictException(safeId, expectedLastSeq, existingCount);
      }
      if (entries.isEmpty()) {
        return;
      }
      serialized = new ArrayList<>(entries.size());
      for (var entry : entries) {
        Objects.requireNonNull(entry, "entry");
        serialized.add(SessionEntryJson.write(entry));
      }
      try {
        PrivateDirectory.ensure(sessionsDir);
        GzipJsonlFiles.appendLines(file, serialized);
      } catch (UncheckedIOException | IllegalArgumentException e) {
        throw new SessionStoreException("Failed to append session entries for " + safeId, e);
      }
      mirrorToColdTrace(safeId, serialized);
    }
  }

  /** Returns the canonical directory holding compressed {@code *.jsonl.gz} session logs. */
  public Path sessionsDir() {
    return sessionsDir;
  }

  private void mirrorToColdTrace(String sessionId, List<String> serializedLines) {
    if (coldTraces == null) {
      return;
    }
    var traceId = activeTraceBySession.get(sessionId);
    if (traceId == null) {
      return;
    }
    for (var line : serializedLines) {
      try {
        coldTraces.appendEvent(traceId, line);
      } catch (RuntimeException ignored) {
        var unused = ignored;
      }
    }
  }

  private List<SessionEntry> readEntriesLocked(Path file) {
    var lines = readLinesLocked(file);
    var entries = new ArrayList<SessionEntry>(lines.size());
    for (var line : lines) {
      if (line.isBlank()) {
        continue;
      }
      try {
        entries.add(SessionEntryJson.read(line));
      } catch (RuntimeException e) {
        throw new SessionStoreException("Corrupt session entry in " + file.getFileName(), e);
      }
    }
    return entries;
  }

  private static List<String> readLinesLocked(Path file) {
    try {
      return GzipJsonlFiles.readLines(file);
    } catch (UncheckedIOException | IllegalArgumentException e) {
      throw new SessionStoreException("Failed to read session file " + file.getFileName(), e);
    }
  }

  private Path sessionFile(String safeId) {
    var candidate = sessionsDir.resolve(safeId + ".jsonl.gz").normalize();
    if (!candidate.startsWith(sessionsDir)) {
      throw new IllegalArgumentException("Session path escapes sessions directory: " + safeId);
    }
    return candidate;
  }

  private static String validateSessionId(String sessionId) {
    SessionStore.requireValidId(sessionId);
    return ColdTraceStore.requireSafeTraceId(sessionId);
  }

  private Object lockOf(String sessionId) {
    return lockStripes[Math.floorMod(sessionId.hashCode(), lockStripes.length)];
  }

  private static Object[] createStripes() {
    var stripes = new Object[LOCK_STRIPES];
    for (var i = 0; i < stripes.length; i++) {
      stripes[i] = new Object();
    }
    return stripes;
  }
}
