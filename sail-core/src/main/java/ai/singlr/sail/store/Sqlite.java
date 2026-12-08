/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import java.lang.foreign.Arena;
import java.lang.foreign.FunctionDescriptor;
import java.lang.foreign.Linker;
import java.lang.foreign.MemorySegment;
import java.lang.foreign.SymbolLookup;
import java.lang.foreign.ValueLayout;
import java.lang.invoke.MethodHandle;
import java.nio.file.Path;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.locks.ReentrantLock;
import java.util.function.Supplier;

/**
 * Thin Panama FFI wrapper over the system {@code libsqlite3.so.0}. Opens a database with WAL mode,
 * foreign keys enabled, and a 5-second busy timeout.
 *
 * <p>The busy timeout is installed <em>first</em>, before any other pragma. Until it is set the
 * connection fails instantly on contention, and {@code journal_mode = WAL} briefly needs an
 * exclusive lock — so opening while any other process held a write lock threw "database is locked"
 * out of {@link #open} itself, with the very timeout meant to absorb that contention still one
 * statement away. Every process opens through here (CLI, in-container helpers, the sync server, the
 * reconciler), so the ordering is what makes concurrent access survivable at all.
 *
 * <p>Thread-safe at the LOGICAL level, not just the C level: a connection-wide reentrant lock
 * serializes every statement and every whole transaction scope. SQLite's serialized mode ({@code
 * FULLMUTEX}) only protects individual C calls — it happily interleaves two threads' {@code BEGIN}s
 * on one connection, so a server whose event-bus subscribers and request threads share this object
 * would sporadically die with {@code cannot start a transaction within a transaction} (surfacing as
 * a scrambled {@code sqlite3_errmsg} like "another row available"), which is exactly how the review
 * pipeline silently lost agent stops in the field. The lock is reentrant so statements inside a
 * {@link #transaction} body nest without deadlock, and a nested {@link #transaction} call joins the
 * enclosing transaction: the outermost scope alone begins, commits, or rolls back, so store methods
 * that each open their own transaction compose into one atomic write when a caller wraps them.
 *
 * <p>Not a JDBC driver. Exposes exactly the surface Sail needs: execute, query, and transactions.
 */
public final class Sqlite implements AutoCloseable {

  private static final int SQLITE_OK = 0;
  private static final int SQLITE_ROW = 100;
  private static final int SQLITE_DONE = 101;
  private static final int SQLITE_OPEN_READWRITE = 0x00000002;
  private static final int SQLITE_OPEN_CREATE = 0x00000004;
  private static final int SQLITE_OPEN_FULLMUTEX = 0x00010000;
  private static final int SQLITE_NULL = 5;

  private static final MemorySegment SQLITE_TRANSIENT = MemorySegment.ofAddress(-1);

  private final Arena arena;
  private final MemorySegment db;
  private final SqliteLib lib;
  private final ReentrantLock lock = new ReentrantLock();
  private int transactionDepth;
  private boolean writeLocked;
  private RuntimeException doom;
  private boolean closed;
  private long statements;
  private Path path;
  final BlobRetention contentRetention = new BlobRetention(null);
  final ChangeLog.Watchers appended = new ChangeLog.Watchers();
  private final Set<Runnable> afterCommit = new LinkedHashSet<>();
  private volatile StreamLog.Listener streamListener = StreamLog.Listener.NONE;

  private Sqlite(Arena arena, MemorySegment db, SqliteLib lib) {
    this.arena = arena;
    this.db = db;
    this.lib = lib;
  }

  /**
   * Opens the database file at {@code path}. A command whose process announces its commits to the
   * box's API server binds {@link #ANNOUNCING} around its work, and every database it opens then
   * runs that announcer after each commit that appended to the change log; the server binds none.
   */
  public static Sqlite open(Path path) {
    var sqlite = open(path, path.toAbsolutePath().toString());
    if (ANNOUNCING.isBound()) {
      sqlite.appended.add(ANNOUNCING.get());
    }
    return sqlite;
  }

  /**
   * The announcer the command running on this thread has its databases run after each commit that
   * appended to the change log ({@link #open}).
   */
  public static final ScopedValue<Runnable> ANNOUNCING = ScopedValue.newInstance();

  public static Sqlite openMemory() {
    return open(Path.of(":memory:"), ":memory:");
  }

  private static Sqlite open(Path path, String location) {
    var arena = Arena.ofShared();
    try {
      var lib = SqliteLib.load(arena);
      var dbPtr = arena.allocate(ValueLayout.ADDRESS);
      var pathStr = arena.allocateFrom(location);
      var flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX;
      var rc = (int) lib.open.invokeExact(pathStr, dbPtr, flags, MemorySegment.NULL);
      if (rc != SQLITE_OK) {
        throw new SqliteException("Failed to open database: " + path, rc);
      }
      var db = dbPtr.get(ValueLayout.ADDRESS, 0);
      var sqlite = new Sqlite(arena, db, lib);
      sqlite.path = location.equals(":memory:") ? null : path.toAbsolutePath().normalize();
      sqlite.pragma("busy_timeout", "5000");
      sqlite.pragma("journal_mode", "WAL");
      sqlite.pragma("foreign_keys", "ON");
      return sqlite;
    } catch (SqliteException e) {
      arena.close();
      throw e;
    } catch (Throwable t) {
      arena.close();
      throw new SqliteException("Failed to open database " + path + ": " + t.getMessage(), t);
    }
  }

  /**
   * Closes the connection once another thread's statement or scope on it has ended: the close takes
   * the connection's lock, so neither the handle nor the arena its calls run through is freed under
   * a call in flight, and every call that comes after is refused ("Database is closed").
   */
  @Override
  public void close() {
    lock.lock();
    try {
      if (!closed) {
        closed = true;
        free();
      }
    } finally {
      lock.unlock();
    }
  }

  private void free() {
    try {
      var _ = (int) lib.close.invokeExact(db);
    } catch (Throwable t) {
      throw new SqliteException("Failed to close database", t);
    } finally {
      arena.close();
    }
  }

  /** The file this database lives in, or null for an in-memory one. */
  public Path path() {
    return path;
  }

  /**
   * Whether the calling thread is inside a {@link #transaction} scope, which took the database's
   * write lock at {@code BEGIN IMMEDIATE}. A {@link #read} scope is a transaction too, but holds no
   * lock until its first write, so it offers none of the exclusion a caller may want to rely on.
   */
  boolean holdsWriteLock() {
    return inScope() && writeLocked;
  }

  /**
   * Whether the calling thread is inside a {@link #transaction} or {@link #read} scope. Either
   * holds this connection's lock for the whole scope, so every other thread's statement on it waits
   * until the scope ends: anything the scope itself waits for must never be waiting on that.
   */
  boolean inScope() {
    return lock.isHeldByCurrentThread() && transactionDepth > 0;
  }

  public void execute(String sql, Object... params) {
    lockOpen();
    try (var stmtArena = Arena.ofConfined()) {
      var stmt = prepare(stmtArena, sql);
      try {
        bind(stmtArena, stmt, params);
        var rc = (int) lib.step.invokeExact(stmt);
        if (rc != SQLITE_DONE && rc != SQLITE_ROW) {
          throw new SqliteException(errmsg(), rc);
        }
      } finally {
        var _ = (int) lib.finalize_.invokeExact(stmt);
      }
    } catch (SqliteException e) {
      throw e;
    } catch (Throwable t) {
      throw new SqliteException("Execute failed: " + sql, t);
    } finally {
      lock.unlock();
    }
  }

  public <T> List<T> query(String sql, RowMapper<T> mapper, Object... params) {
    lockOpen();
    try (var stmtArena = Arena.ofConfined()) {
      var stmt = prepare(stmtArena, sql);
      try {
        bind(stmtArena, stmt, params);
        var results = new ArrayList<T>();
        var row = new SqliteRow(lib, stmt);
        while (true) {
          var rc = (int) lib.step.invokeExact(stmt);
          if (rc == SQLITE_DONE) break;
          if (rc != SQLITE_ROW) throw new SqliteException(errmsg(), rc);
          results.add(mapper.map(row));
        }
        return List.copyOf(results);
      } finally {
        var _ = (int) lib.finalize_.invokeExact(stmt);
      }
    } catch (RuntimeException e) {
      throw e;
    } catch (Throwable t) {
      throw new SqliteException("Query failed: " + sql, t);
    } finally {
      lock.unlock();
    }
  }

  public <T> Optional<T> queryOne(String sql, RowMapper<T> mapper, Object... params) {
    var results = query(sql, mapper, params);
    return results.isEmpty() ? Optional.empty() : Optional.of(results.getFirst());
  }

  public void transaction(Runnable work) {
    transaction(
        () -> {
          work.run();
          return null;
        });
  }

  /**
   * Runs {@code work} as a write transaction: {@code BEGIN IMMEDIATE}, the write lock taken at the
   * start rather than on the first write. Every transaction in this codebase reads and then writes,
   * and a node's database is shared by several processes (the server, the pty host, a CLI). Under a
   * deferred {@code BEGIN} a commit from any of them between the read and the write leaves this
   * connection unable to upgrade its snapshot, and the work fails with "database is locked" instead
   * of waiting its turn. Declaring the write up front makes the other writer the one that waits,
   * within the busy timeout, and a compare-and-set sees the first writer's result instead of a
   * stale snapshot. Readers are never blocked: WAL serves them the last commit.
   */
  public <T> T transaction(Supplier<T> work) {
    return transaction("BEGIN IMMEDIATE", work);
  }

  /**
   * Runs {@code work} as a write transaction that is always rolled back, and answers what it
   * computed: a rehearsal that sees its own writes and leaves none. How a dry run is made to report
   * exactly what the real run then does — it is the real run, undone. Must be the outermost scope;
   * without savepoints a nested rehearsal could not undo only itself.
   */
  public <T> T rehearse(Supplier<T> work) {
    lock.lock();
    try {
      if (transactionDepth > 0) {
        throw new IllegalStateException("A rehearsal must be the outermost transaction");
      }
      return transaction("BEGIN IMMEDIATE", work, false);
    } finally {
      lock.unlock();
    }
  }

  /**
   * Runs {@code work} as one read snapshot: a deferred {@code BEGIN} that WAL serves from the last
   * commit, so every read inside sees the same state and no writer, in this process or another, is
   * ever made to wait for it. For work that reads and then writes, use {@link #transaction}.
   */
  public <T> T read(Supplier<T> work) {
    return transaction("BEGIN", work);
  }

  private <T> T transaction(String begin, Supplier<T> work) {
    return transaction(begin, work, true);
  }

  private <T> T transaction(String begin, Supplier<T> work, boolean commit) {
    lockOpen();
    try {
      if (transactionDepth > 0) {
        transactionDepth++;
        try {
          return work.get();
        } finally {
          transactionDepth--;
        }
      }
      requireNoTransactionOpen();
      execute(begin);
      transactionDepth = 1;
      writeLocked = begin.equals("BEGIN IMMEDIATE");
      try {
        var result = work.get();
        if (doom != null) {
          throw doom;
        }
        execute(commit ? "COMMIT" : "ROLLBACK");
        if (commit) {
          afterCommit.forEach(Runnable::run);
        }
        return result;
      } catch (Throwable e) {
        try {
          execute("ROLLBACK");
        } catch (Throwable rollbackEx) {
          e.addSuppressed(rollbackEx);
        }
        throw e;
      } finally {
        transactionDepth = 0;
        doom = null;
        afterCommit.clear();
      }
    } finally {
      lock.unlock();
    }
  }

  /**
   * Runs {@code work} once the transaction the calling thread is in commits, and never when it
   * rolls back; at once outside one. Each distinct {@code work} runs once per commit, however often
   * the transaction asks. What it runs must not touch this database: it runs as the commit ends.
   */
  void afterCommit(Runnable work) {
    lock.lock();
    try {
      if (transactionDepth > 0) {
        afterCommit.add(work);
        return;
      }
    } finally {
      lock.unlock();
    }
    work.run();
  }

  /**
   * Names who is told, after each commit on this connection, of the people and credentials the
   * commit ended ({@link StreamLog#personEnded}, {@link StreamLog#credentialsEnded}) and of the
   * events a store that was handed no {@link StreamLog} appended: the process serving the stream
   * names its hub, and every other process tells no one.
   */
  public void streamListener(StreamLog.Listener listener) {
    streamListener = Objects.requireNonNull(listener, "listener");
  }

  StreamLog.Listener streamListener() {
    return streamListener;
  }

  /**
   * Dooms the transaction the calling thread is in, and answers {@code cause} for the caller to
   * throw: the outermost scope rolls back and throws {@code cause} even when a scope in between
   * swallowed it, so what was written before a refusal can never commit without what was refused.
   * Outside a transaction there is nothing to doom.
   */
  public <X extends RuntimeException> X doomed(X cause) {
    lock.lock();
    try {
      if (transactionDepth > 0 && doom == null) {
        doom = cause;
      }
      return cause;
    } finally {
      lock.unlock();
    }
  }

  /**
   * The rows changed by the most recent statement on this connection. Only meaningful for the
   * caller's own last statement when invoked inside a {@link #transaction} scope, which holds the
   * connection lock across both calls; outside one, another thread's write may intervene.
   */
  public int changes() {
    lockOpen();
    try {
      return (int) lib.changes.invokeExact(db);
    } catch (Throwable t) {
      throw new SqliteException("Failed to get changes", t);
    } finally {
      lock.unlock();
    }
  }

  /**
   * How many statements this connection has prepared since it opened: the cost a test counts a
   * request in.
   */
  public long statements() {
    lock.lock();
    try {
      return statements;
    } finally {
      lock.unlock();
    }
  }

  private void pragma(String name, String value) {
    execute("PRAGMA " + name + " = " + value);
  }

  private MemorySegment prepare(Arena stmtArena, String sql) throws Throwable {
    statements++;
    var sqlStr = stmtArena.allocateFrom(sql);
    var stmtPtr = stmtArena.allocate(ValueLayout.ADDRESS);
    var rc =
        (int)
            lib.prepare.invokeExact(
                db, sqlStr, (int) sqlStr.byteSize(), stmtPtr, MemorySegment.NULL);
    if (rc != SQLITE_OK) {
      throw new SqliteException(errmsg() + " [SQL: " + sql + "]", rc);
    }
    return stmtPtr.get(ValueLayout.ADDRESS, 0);
  }

  private void bind(Arena stmtArena, MemorySegment stmt, Object[] params) throws Throwable {
    for (var i = 0; i < params.length; i++) {
      var idx = i + 1;
      var param = params[i];
      int rc;
      switch (param) {
        case null -> rc = (int) lib.bindNull.invokeExact(stmt, idx);
        case String s -> {
          var str = stmtArena.allocateFrom(s);
          rc =
              (int)
                  lib.bindText.invokeExact(
                      stmt, idx, str, (int) (str.byteSize() - 1), SQLITE_TRANSIENT);
        }
        case byte[] bytes -> {
          var data = stmtArena.allocate(Math.max(1, bytes.length));
          MemorySegment.copy(bytes, 0, data, ValueLayout.JAVA_BYTE, 0, bytes.length);
          rc = (int) lib.bindBlob.invokeExact(stmt, idx, data, bytes.length, SQLITE_TRANSIENT);
        }
        case Instant instant ->
            rc = (int) lib.bindInt64.invokeExact(stmt, idx, DateTimeUtils.toMillis(instant));
        case Integer n -> rc = (int) lib.bindInt64.invokeExact(stmt, idx, (long) n);
        case Long n -> rc = (int) lib.bindInt64.invokeExact(stmt, idx, (long) n);
        case Double d -> rc = (int) lib.bindDouble.invokeExact(stmt, idx, (double) d);
        case Float f -> rc = (int) lib.bindDouble.invokeExact(stmt, idx, (double) f);
        default ->
            throw new SqliteException("Unsupported bind type: " + param.getClass().getName(), 0);
      }
      if (rc != SQLITE_OK) {
        throw new SqliteException(errmsg(), rc);
      }
    }
  }

  private String errmsg() {
    try {
      var ptr = (MemorySegment) lib.errmsg.invokeExact(db);
      return ptr.reinterpret(1024).getString(0);
    } catch (Throwable t) {
      return "unknown error";
    }
  }

  /**
   * Takes the connection's lock, refusing once the connection is closed: checked under the lock, so
   * a call that waited for it while the connection closed never runs on the freed handle.
   */
  private void lockOpen() {
    lock.lock();
    if (closed) {
      lock.unlock();
      throw new IllegalStateException("Database is closed");
    }
  }

  /**
   * Rolls back, once, a transaction SQLite says this connection holds that no scope opened: what a
   * rollback that failed leaves, which no scope owns and a new scope would otherwise join as if it
   * were clean. Refuses the scope only when SQLite still holds one after that (H3).
   */
  private void requireNoTransactionOpen() {
    if (!inTransaction()) {
      return;
    }
    Throwable failed = null;
    try {
      execute("ROLLBACK");
    } catch (Throwable e) {
      failed = e;
    }
    if (inTransaction()) {
      var refused =
          new IllegalStateException(
              "Database "
                  + (path == null ? ":memory:" : path)
                  + " holds a transaction that no scope opened and that would not roll back, so"
                  + " it takes no new one: restart the process to reopen it.");
      if (failed != null) {
        refused.addSuppressed(failed);
      }
      throw refused;
    }
  }

  private boolean inTransaction() {
    try {
      return (int) lib.autocommit.invokeExact(db) == 0;
    } catch (Throwable t) {
      throw new SqliteException("Failed to read the transaction state", t);
    }
  }

  @FunctionalInterface
  public interface RowMapper<T> {
    T map(Row row);
  }

  public interface Row {
    String text(int col);

    byte[] bytes(int col);

    long integer(int col);

    boolean isNull(int col);

    int columnCount();

    /** The instant an integer millisecond column holds, or null. */
    default Instant instant(int col) {
      return isNull(col) ? null : DateTimeUtils.ofMillis(integer(col));
    }

    /** The number a real column holds, or null. */
    Double real(int col);
  }

  private record SqliteRow(SqliteLib lib, MemorySegment stmt) implements Row {
    @Override
    public String text(int col) {
      try {
        var ptr = (MemorySegment) lib.columnText.invokeExact(stmt, col);
        if (ptr.equals(MemorySegment.NULL)) return null;
        var bytes = (int) lib.columnBytes.invokeExact(stmt, col);
        return ptr.reinterpret(bytes + 1L).getString(0);
      } catch (Throwable t) {
        throw new SqliteException("Failed to read text column " + col, t);
      }
    }

    @Override
    public byte[] bytes(int col) {
      try {
        var ptr = (MemorySegment) lib.columnBlob.invokeExact(stmt, col);
        var length = (int) lib.columnBytes.invokeExact(stmt, col);
        return length == 0 ? new byte[0] : ptr.reinterpret(length).toArray(ValueLayout.JAVA_BYTE);
      } catch (Throwable t) {
        throw new SqliteException("Failed to read blob column " + col, t);
      }
    }

    @Override
    public long integer(int col) {
      try {
        return (long) lib.columnInt64.invokeExact(stmt, col);
      } catch (Throwable t) {
        throw new SqliteException("Failed to read integer column " + col, t);
      }
    }

    @Override
    public Double real(int col) {
      if (isNull(col)) {
        return null;
      }
      try {
        return (double) lib.columnDouble.invokeExact(stmt, col);
      } catch (Throwable t) {
        throw new SqliteException("Failed to read real column " + col, t);
      }
    }

    @Override
    public boolean isNull(int col) {
      try {
        return (int) lib.columnType.invokeExact(stmt, col) == SQLITE_NULL;
      } catch (Throwable t) {
        throw new SqliteException("Failed to check null column " + col, t);
      }
    }

    @Override
    public int columnCount() {
      try {
        return (int) lib.columnCount.invokeExact(stmt);
      } catch (Throwable t) {
        throw new SqliteException("Failed to get column count", t);
      }
    }
  }

  static SymbolLookup library(String libName, Arena arena) {
    try {
      return SymbolLookup.libraryLookup(libName, arena);
    } catch (IllegalArgumentException e) {
      throw Remedied.state(
          "The SQLite library " + libName + " could not be loaded (" + e.getMessage() + ").",
          Remedy.of("On Ubuntu: sudo apt-get install -y libsqlite3-0"),
          e);
    }
  }

  private record SqliteLib(
      MethodHandle open,
      MethodHandle close,
      MethodHandle prepare,
      MethodHandle step,
      MethodHandle finalize_,
      MethodHandle bindText,
      MethodHandle bindBlob,
      MethodHandle bindInt64,
      MethodHandle bindDouble,
      MethodHandle bindNull,
      MethodHandle columnText,
      MethodHandle columnBlob,
      MethodHandle columnInt64,
      MethodHandle columnDouble,
      MethodHandle columnType,
      MethodHandle columnBytes,
      MethodHandle columnCount,
      MethodHandle errmsg,
      MethodHandle changes,
      MethodHandle autocommit) {

    static SqliteLib load(Arena arena) {
      var libName =
          System.getProperty("os.name", "").toLowerCase().contains("mac")
              ? "libsqlite3.dylib"
              : "libsqlite3.so.0";
      var lookup = library(libName, arena);
      var linker = Linker.nativeLinker();

      return new SqliteLib(
          linker.downcallHandle(
              lookup.find("sqlite3_open_v2").orElseThrow(),
              FunctionDescriptor.of(
                  ValueLayout.JAVA_INT,
                  ValueLayout.ADDRESS,
                  ValueLayout.ADDRESS,
                  ValueLayout.JAVA_INT,
                  ValueLayout.ADDRESS)),
          linker.downcallHandle(
              lookup.find("sqlite3_close_v2").orElseThrow(),
              FunctionDescriptor.of(ValueLayout.JAVA_INT, ValueLayout.ADDRESS)),
          linker.downcallHandle(
              lookup.find("sqlite3_prepare_v2").orElseThrow(),
              FunctionDescriptor.of(
                  ValueLayout.JAVA_INT,
                  ValueLayout.ADDRESS,
                  ValueLayout.ADDRESS,
                  ValueLayout.JAVA_INT,
                  ValueLayout.ADDRESS,
                  ValueLayout.ADDRESS)),
          linker.downcallHandle(
              lookup.find("sqlite3_step").orElseThrow(),
              FunctionDescriptor.of(ValueLayout.JAVA_INT, ValueLayout.ADDRESS)),
          linker.downcallHandle(
              lookup.find("sqlite3_finalize").orElseThrow(),
              FunctionDescriptor.of(ValueLayout.JAVA_INT, ValueLayout.ADDRESS)),
          linker.downcallHandle(
              lookup.find("sqlite3_bind_text").orElseThrow(),
              FunctionDescriptor.of(
                  ValueLayout.JAVA_INT,
                  ValueLayout.ADDRESS,
                  ValueLayout.JAVA_INT,
                  ValueLayout.ADDRESS,
                  ValueLayout.JAVA_INT,
                  ValueLayout.ADDRESS)),
          linker.downcallHandle(
              lookup.find("sqlite3_bind_blob").orElseThrow(),
              FunctionDescriptor.of(
                  ValueLayout.JAVA_INT,
                  ValueLayout.ADDRESS,
                  ValueLayout.JAVA_INT,
                  ValueLayout.ADDRESS,
                  ValueLayout.JAVA_INT,
                  ValueLayout.ADDRESS)),
          linker.downcallHandle(
              lookup.find("sqlite3_bind_int64").orElseThrow(),
              FunctionDescriptor.of(
                  ValueLayout.JAVA_INT,
                  ValueLayout.ADDRESS,
                  ValueLayout.JAVA_INT,
                  ValueLayout.JAVA_LONG)),
          linker.downcallHandle(
              lookup.find("sqlite3_bind_double").orElseThrow(),
              FunctionDescriptor.of(
                  ValueLayout.JAVA_INT,
                  ValueLayout.ADDRESS,
                  ValueLayout.JAVA_INT,
                  ValueLayout.JAVA_DOUBLE)),
          linker.downcallHandle(
              lookup.find("sqlite3_bind_null").orElseThrow(),
              FunctionDescriptor.of(
                  ValueLayout.JAVA_INT, ValueLayout.ADDRESS, ValueLayout.JAVA_INT)),
          linker.downcallHandle(
              lookup.find("sqlite3_column_text").orElseThrow(),
              FunctionDescriptor.of(
                  ValueLayout.ADDRESS, ValueLayout.ADDRESS, ValueLayout.JAVA_INT)),
          linker.downcallHandle(
              lookup.find("sqlite3_column_blob").orElseThrow(),
              FunctionDescriptor.of(
                  ValueLayout.ADDRESS, ValueLayout.ADDRESS, ValueLayout.JAVA_INT)),
          linker.downcallHandle(
              lookup.find("sqlite3_column_int64").orElseThrow(),
              FunctionDescriptor.of(
                  ValueLayout.JAVA_LONG, ValueLayout.ADDRESS, ValueLayout.JAVA_INT)),
          linker.downcallHandle(
              lookup.find("sqlite3_column_double").orElseThrow(),
              FunctionDescriptor.of(
                  ValueLayout.JAVA_DOUBLE, ValueLayout.ADDRESS, ValueLayout.JAVA_INT)),
          linker.downcallHandle(
              lookup.find("sqlite3_column_type").orElseThrow(),
              FunctionDescriptor.of(
                  ValueLayout.JAVA_INT, ValueLayout.ADDRESS, ValueLayout.JAVA_INT)),
          linker.downcallHandle(
              lookup.find("sqlite3_column_bytes").orElseThrow(),
              FunctionDescriptor.of(
                  ValueLayout.JAVA_INT, ValueLayout.ADDRESS, ValueLayout.JAVA_INT)),
          linker.downcallHandle(
              lookup.find("sqlite3_column_count").orElseThrow(),
              FunctionDescriptor.of(ValueLayout.JAVA_INT, ValueLayout.ADDRESS)),
          linker.downcallHandle(
              lookup.find("sqlite3_errmsg").orElseThrow(),
              FunctionDescriptor.of(ValueLayout.ADDRESS, ValueLayout.ADDRESS)),
          linker.downcallHandle(
              lookup.find("sqlite3_changes").orElseThrow(),
              FunctionDescriptor.of(ValueLayout.JAVA_INT, ValueLayout.ADDRESS)),
          linker.downcallHandle(
              lookup.find("sqlite3_get_autocommit").orElseThrow(),
              FunctionDescriptor.of(ValueLayout.JAVA_INT, ValueLayout.ADDRESS)));
    }
  }
}
