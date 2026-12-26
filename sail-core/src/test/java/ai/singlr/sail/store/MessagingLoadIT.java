/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Optional;
import java.util.function.Supplier;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * The load check of the messaging stores: a database filled with {@code sail.load.messages}
 * messages in {@code sail.load.threads} threads across {@value #CHANNELS} channels holds the
 * statement counts and the index use {@link MessagingCeilingsTest} holds on a small one. What a
 * call took is reported beside its count ({@code target/messaging-load.txt} and the log) and never
 * asserted: nothing here passes or fails on a runner's speed.
 *
 * <p>CI runs the default size. The contract's size is run by hand:
 *
 * <pre>
 * mvn -Pintegration verify -pl sail-core -am -Dit.test=MessagingLoadIT -Dtest=NoUnitTests \
 *   -Dsurefire.failIfNoSpecifiedTests=false -Dfailsafe.failIfNoSpecifiedTests=false \
 *   -Dsail.load.messages=10000000 -Dsail.load.threads=200000 -Dsail.load.dir=/a/disk/with/8GB
 * </pre>
 *
 * <p>The messages are written thread by thread, in the order of the table's key, which is how the
 * fill stays minutes long at the contract's size; messages that arrive interleaved across threads
 * leave the table's pages less full, so the file a live server grows is larger than the one
 * reported here.
 */
class MessagingLoadIT {

  private static final long MESSAGES = Long.getLong("sail.load.messages", 1_000_000L);
  private static final long THREADS = Long.getLong("sail.load.threads", 20_000L);
  private static final int CHANNELS = 200;
  private static final long CHUNK = 250_000L;
  private static final int SAMPLES = 200;
  private static final String TEXT = "The quay crane is booked for the ferry at nine. ".repeat(6);

  @TempDir Path temp;

  private final List<String> report = new ArrayList<>();

  @Test
  void theCeilingsHoldOnAFullDatabase() throws IOException {
    var directory = Optional.ofNullable(System.getProperty("sail.load.dir")).map(Path::of);
    var file = directory.orElse(temp).resolve("messaging-load.db");
    Files.deleteIfExists(file);
    try (var db = Sqlite.open(file)) {
      new SchemaManager(db).migrate();
      var fdes = new FdeStore(db);
      var ada = fdes.add("ada", "Ada", null, "member").id();
      var bob = fdes.add("bob", "Bob", null, "member").id();
      var filled = timed(() -> fill(db, ada, bob));
      var perThread = MESSAGES / THREADS;
      say(
          "filled %,d messages in %,d threads of %d channels in %.1f s; the file is %,d MB,"
              + " %d bytes a message",
          perThread * THREADS,
          THREADS,
          CHANNELS,
          filled / 1e9,
          Files.size(file) >> 20,
          Files.size(file) / (perThread * THREADS));

      var log = new StreamLog(db, StreamLog.Listener.NONE);
      var channels = new ChannelStore(db, log);
      var threads = new ThreadStore(db, log);
      var threadMessages = new ThreadMessages(db, log);
      var channel = channelId(1);

      var posts = new ArrayList<Long>();
      for (var sample = 1; sample <= SAMPLES; sample++) {
        var thread = threadId(sample * (THREADS / SAMPLES));
        var client = "load-" + sample;
        posts.add(
            counted(
                db,
                MessagingCeilingsTest.POST_MESSAGE_STATEMENTS,
                () ->
                    threadMessages.postMessage(
                        ada, thread, client, TEXT, ThreadMessages.ReplyWhen.NOW, List.of())));
      }
      say(
          "POST messages: %d statements each, one transaction; %s",
          MessagingCeilingsTest.POST_MESSAGE_STATEMENTS, spread(posts));

      var firstPage = new ArrayList<ThreadStore.ThreadPage>();
      var first =
          counted(
              db,
              MessagingCeilingsTest.THREADS_PAGE_STATEMENTS,
              () -> firstPage.add(threads.threads(bob, channel, null, 50).value()));
      assertEquals(50, firstPage.getFirst().threads().size());
      var deeper = new ArrayList<Long>();
      var token = firstPage.getFirst().nextToken();
      while (token.isPresent() && deeper.size() < SAMPLES) {
        var from = token.get();
        var page = new ArrayList<ThreadStore.ThreadPage>();
        deeper.add(
            counted(
                db,
                MessagingCeilingsTest.THREADS_PAGE_STATEMENTS,
                () -> page.add(threads.threads(bob, channel, from, 50).value())));
        token = page.getFirst().nextToken();
      }
      say(
          "GET threads (50 rows): %d statements; first page %s, the pages after it %s",
          MessagingCeilingsTest.THREADS_PAGE_STATEMENTS, millis(first), spread(deeper));

      var pages = new ArrayList<Long>();
      for (var sample = 1; sample <= SAMPLES; sample++) {
        var thread = threadId(sample * (THREADS / SAMPLES));
        var before = sample % 2 == 0 ? null : Math.max(2, perThread / 2);
        pages.add(
            counted(
                db,
                MessagingCeilingsTest.MESSAGES_PAGE_STATEMENTS,
                () -> threadMessages.messages(bob, thread, before, 100)));
      }
      say(
          "GET messages (up to 100 rows): %d statements; %s",
          MessagingCeilingsTest.MESSAGES_PAGE_STATEMENTS, spread(pages));

      var mine = new ArrayList<Long>();
      for (var person : List.of(ada, bob, ada, bob, ada, bob)) {
        mine.add(counted(db, MessagingCeilingsTest.ME_STATEMENTS, () -> channels.me(person)));
      }
      assertEquals(CHANNELS, channels.me(bob).value().channels().size());
      say(
          "GET /v1/me (%d channels): %d statements; %s",
          CHANNELS, MessagingCeilingsTest.ME_STATEMENTS, spread(mine));

      var reads = new ArrayList<Long>();
      for (var sample = 1; sample <= SAMPLES; sample++) {
        var thread = threadId(sample * (THREADS / SAMPLES));
        reads.add(
            counted(
                db,
                MessagingCeilingsTest.READ_THREAD_STATEMENTS,
                () -> channels.readThread(bob, thread, perThread + 1)));
      }
      say(
          "POST thread:read: %d statements; %s",
          MessagingCeilingsTest.READ_THREAD_STATEMENTS, spread(reads));

      var seen = ChannelStoreTest.position(db);
      // Bob has 10,000 unread threads across 10 channels (both before and after hit the 1,000 cap),
      // so readChannel emits channel.changed without a no-op counts.changed (-1 statement).
      var readChannelStatements = MessagingCeilingsTest.READ_CHANNEL_STATEMENTS - 1L;
      var wholeChannel =
          counted(db, readChannelStatements, () -> channels.readChannel(bob, channelId(2), seen));
      say(
          "POST channel:read with %,d unread threads: one mark and one event, %d statements; %s",
          THREADS / CHANNELS, readChannelStatements, millis(wholeChannel));

      plans(db, ada, channel);
    }
    Files.write(Path.of("target", "messaging-load.txt"), report, StandardCharsets.UTF_8);
  }

  /** The plans of the page queries on the full database: the index, no scan, no sort. */
  private void plans(Sqlite db, String person, String channel) {
    var threadsPlan = explain(db, ThreadStore.THREADS_BEFORE_PAGE_SQL, channel, person, 50L, 101);
    assertTrue(threadsPlan.contains("idx_threads_channel_activity"), threadsPlan);
    assertFalse(threadsPlan.contains("SCAN"), threadsPlan);
    assertFalse(threadsPlan.contains("USE TEMP B-TREE"), threadsPlan);
    var messagesPlan = explain(db, ThreadMessages.MESSAGES_BEFORE_PAGE_SQL, threadId(1), 50L, 100);
    assertTrue(messagesPlan.contains("PRIMARY KEY"), messagesPlan);
    assertFalse(messagesPlan.contains("SCAN"), messagesPlan);
    assertFalse(messagesPlan.contains("USE TEMP B-TREE"), messagesPlan);
    var probePlan =
        explain(db, ThreadMessages.FIND_MESSAGE_BY_CLIENT_ID_SQL, threadId(1), person, "load-1");
    assertTrue(probePlan.contains("idx_messages_thread_client"), probePlan);
    var mePlan = explain(db, ChannelStore.ME_CHANNELS_SQL, person);
    assertTrue(mePlan.contains("idx_threads_channel_activity"), mePlan);
    assertFalse(mePlan.contains("SCAN"), mePlan);
    say("plans: threads page [%s]; messages page [%s]", threadsPlan, messagesPlan);
  }

  private static String explain(Sqlite db, String sql, Object... params) {
    return String.join(
            "; ", db.query("EXPLAIN QUERY PLAN " + sql, row -> String.valueOf(row.text(3)), params))
        .replace("SCAN s", "the page's own rows");
  }

  /**
   * Every thread holds the same number of messages, the newest of each naming a client id as a day
   * of live messages does; ada has read every thread and bob none.
   */
  private static void fill(Sqlite db, String ada, String bob) {
    var perThread = MESSAGES / THREADS;
    db.transaction(
        () -> {
          db.execute(
              numbers()
                  + "INSERT INTO channels (id, name, created_by, client_id, created_at)"
                  + " SELECT printf('00000000-0000-7000-8000-%012d', i), 'c' || i, ?3, 'c' || i, 1"
                  + " FROM n",
              1L,
              (long) CHANNELS,
              ada);
          db.execute(
              "INSERT INTO channel_members"
                  + " (channel_id, member_id, kind, name, read_through, unread_above, joined_at)"
                  + " SELECT id, ?1, 'person', ?1, ?2, ?2, 1 FROM channels",
              ada,
              THREADS);
          db.execute(
              "INSERT INTO channel_members (channel_id, member_id, kind, name, joined_at)"
                  + " SELECT id, ?1, 'person', ?1, 1 FROM channels",
              bob);
          db.execute(
              numbers()
                  + "INSERT INTO threads (id, channel_id, title, visibility, owner_id, last_seq,"
                  + " last_author_id, last_text, last_at, activity, created_at)"
                  + " SELECT printf('00000000-0000-7000-9000-%012d', i),"
                  + " printf('00000000-0000-7000-8000-%012d', 1 + i % ?5), 'Thread ' || i,"
                  + " 'channel', ?3, ?4, ?3, ?6, i, i, i FROM n",
              1L,
              THREADS,
              ada,
              perThread,
              (long) CHANNELS,
              TEXT);
          db.execute(
              "INSERT INTO thread_participants (thread_id, member_id, since)"
                  + " SELECT id, ?1, activity FROM threads",
              ada);
          db.execute(
              "INSERT INTO thread_reads (thread_id, person_id, seq)"
                  + " SELECT id, ?1, last_seq FROM threads",
              ada);
          db.execute(
              "INSERT INTO stream_events (seq, channel_id, type, payload, at)"
                  + " VALUES (?1, ?2, 'message.added', '{}', 1)",
              THREADS,
              channelId(1));
        });
    for (var from = 0L; from < perThread * THREADS; from += CHUNK) {
      db.execute(
          numbers()
              + "INSERT INTO messages (thread_id, seq, author_id, kind, text, client_id, at, event)"
              + " SELECT printf('00000000-0000-7000-9000-%012d', 1 + i / ?3), 1 + i % ?3, ?4,"
              + " 'text', ?5, CASE WHEN 1 + i % ?3 = ?3 THEN 'm' || i END, i, 1 + i / ?3 FROM n",
          from,
          Math.min(from + CHUNK, perThread * THREADS) - 1,
          perThread,
          ada,
          TEXT);
    }
  }

  /** The integers from {@code ?1} to {@code ?2} as the rows of {@code n(i)}. */
  private static String numbers() {
    return "WITH RECURSIVE n(i) AS (SELECT ?1 UNION ALL SELECT i + 1 FROM n WHERE i < ?2) ";
  }

  private static String channelId(long number) {
    return String.format(Locale.ROOT, "00000000-0000-7000-8000-%012d", number);
  }

  private static String threadId(long number) {
    return String.format(Locale.ROOT, "00000000-0000-7000-9000-%012d", number);
  }

  /** Runs {@code call}, holds it to {@code statements}, and answers the nanoseconds it took. */
  private static long counted(Sqlite db, long statements, Supplier<?> call) {
    var before = db.statements();
    var took = timed(call::get);
    assertEquals(statements, db.statements() - before);
    return took;
  }

  private static long timed(Runnable work) {
    var start = System.nanoTime();
    work.run();
    return System.nanoTime() - start;
  }

  private static String spread(List<Long> nanos) {
    var sorted = nanos.stream().sorted().toList();
    return String.format(
        Locale.ROOT,
        "median %s, p95 %s, slowest %s of %d",
        millis(sorted.get(sorted.size() / 2)),
        millis(sorted.get(Math.min(sorted.size() - 1, sorted.size() * 95 / 100))),
        millis(sorted.getLast()),
        sorted.size());
  }

  private static String millis(long nanos) {
    return String.format(Locale.ROOT, "%.2f ms", nanos / 1e6);
  }

  private void say(String format, Object... values) {
    var line = String.format(Locale.ROOT, format, values);
    report.add(line);
    System.out.println("  [messaging-load] " + line);
  }
}
