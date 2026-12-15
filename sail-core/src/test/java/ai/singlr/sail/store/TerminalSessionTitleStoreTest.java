/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import ai.singlr.sail.config.YamlUtil;
import java.time.Instant;
import java.time.InstantSource;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class TerminalSessionTitleStoreTest {

  private static final Instant AT = Instant.parse("2026-12-01T09:00:00Z");

  private Sqlite db;
  private StreamLog log;
  private ComputerStore computers;
  private TerminalSessionTitleStore titles;
  private final List<Map.Entry<StreamLog.Event, StreamLog.Audience>> emitted = new ArrayList<>();
  private String ada;
  private String t1;
  private String t2;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var fdes = new FdeStore(db);
    ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    emitted.clear();
    log = new StreamLog(db, (event, audience) -> emitted.add(Map.entry(event, audience)));
    var channels = new ChannelStore(db, log);
    var threads = new ThreadStore(db, log);
    var channelId = channels.createChannel(ada, "ch-1", "app").value().id();
    db.execute(
        "INSERT INTO channel_environments (channel_id, project) VALUES (?1, 'app')", channelId);
    computers = new ComputerStore(db, log, InstantSource.fixed(AT));
    titles = new TerminalSessionTitleStore(db, log, InstantSource.fixed(AT));
    t1 =
        threads
            .createThread(
                ada, channelId, "t1", "T1", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value()
            .id();
    t2 =
        threads
            .createThread(
                ada, channelId, "t2", "T2", "hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value()
            .id();
    computers.begin(ada, t1, List.of("t-1"), 4, true);
    computers.ran(t1, 1L, "v1");
    emitted.clear();
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void terminalSessionTitlesPersistBatchReadClearValidateEmitPersonOnlyEventsAndCleanUp() {
    assertEquals(Map.of(), titles.titlesForThread(t1));
    assertEquals(Map.of(), titles.titlesForThreads(List.of()));
    assertEquals(Map.of(), titles.titlesForThreads(List.of(t1, t2)));

    var set1 = titles.setTitle(ada, t1, "app-claude", "  API server  ");
    assertEquals("API server", set1.value());
    assertEquals(log.position(), set1.seq());
    assertEquals(1, emitted.size());
    assertEquals(StreamLog.EventType.TERMINAL_SESSIONS_CHANGED, emitted.getFirst().getKey().type());
    assertEquals(StreamLog.Audience.personOnly(ada), emitted.getFirst().getValue());
    assertEquals(
        Map.of("thread_id", t1),
        YamlUtil.parseMap(emitted.getFirst().getKey().payload()).get("object"));

    // Setting the exact same title is a no-op and emits no spurious event
    emitted.clear();
    var same = titles.setTitle(ada, t1, "app-claude", "API server");
    assertEquals("API server", same.value());
    assertEquals(List.of(), emitted);

    titles.setTitle(ada, t1, "app-shell", "Logs");
    titles.setTitle(ada, t2, "app-main", "Worker");

    assertEquals(
        Map.of("app-claude", "API server", "app-shell", "Logs"), titles.titlesForThread(t1));

    var beforeBatch = db.statements();
    var batched = titles.titlesForThreads(List.of(t1, t2, t1));
    assertEquals(
        Map.of(
            t1, Map.of("app-claude", "API server", "app-shell", "Logs"),
            t2, Map.of("app-main", "Worker")),
        batched);
    assertEquals(
        3L,
        db.statements() - beforeBatch,
        "batched read is BEGIN + one SELECT + COMMIT regardless of thread count");

    emitted.clear();
    assertEquals("API v2", titles.setTitle(ada, t1, "app-claude", "API v2").value());
    assertEquals("API v2", titles.titlesForThread(t1).get("app-claude"));
    assertEquals(1, emitted.size());

    emitted.clear();
    assertEquals(log.position() + 1L, titles.clearTitle(ada, t1, "app-shell"));
    assertEquals(Map.of("app-claude", "API v2"), titles.titlesForThread(t1));
    assertEquals(1, emitted.size());
    assertEquals(StreamLog.EventType.TERMINAL_SESSIONS_CHANGED, emitted.getFirst().getKey().type());

    // Clearing an already-absent title is a no-op and emits no event
    emitted.clear();
    assertEquals(log.position(), titles.clearTitle(ada, t1, "app-shell"));
    assertEquals(List.of(), emitted);

    // Explicit notification when opening a new session
    var seq = titles.notifySessionsChanged(ada, t1);
    assertEquals(log.position(), seq);
    assertEquals(1, emitted.size());
    assertEquals(StreamLog.EventType.TERMINAL_SESSIONS_CHANGED, emitted.getFirst().getKey().type());
    assertEquals(StreamLog.Audience.personOnly(ada), emitted.getFirst().getValue());
    assertEquals(
        Map.of("thread_id", t1),
        YamlUtil.parseMap(emitted.getFirst().getKey().payload()).get("object"));

    assertTrue(computers.moved(t1, ComputerStore.State.RUNNING, ComputerStore.State.GONE));
    assertEquals(Map.of(), titles.titlesForThread(t1));
    assertEquals(Map.of("app-main", "Worker"), titles.titlesForThread(t2));

    assertThrows(
        IllegalArgumentException.class, () -> titles.setTitle(ada, t2, "../escape", "Bad"));
    assertThrows(IllegalArgumentException.class, () -> titles.setTitle(ada, t2, "app-main", null));
    assertThrows(IllegalArgumentException.class, () -> titles.setTitle(ada, t2, "app-main", "   "));
    assertThrows(
        IllegalArgumentException.class, () -> titles.setTitle(ada, t2, "app-main", "\u3000"));
    assertThrows(
        IllegalArgumentException.class, () -> titles.setTitle(ada, t2, "app-main", "a".repeat(65)));
    assertThrows(
        IllegalArgumentException.class, () -> titles.setTitle(ada, t2, "app-main", "Line\nBreak"));
    assertThrows(
        IllegalArgumentException.class, () -> titles.setTitle(ada, t2, "app-main", "API\n"));
    assertThrows(
        IllegalArgumentException.class, () -> titles.setTitle(ada, t2, "app-main", "\tAPI"));
    assertThrows(
        IllegalArgumentException.class,
        () -> titles.setTitle(ada, t2, "app-main", "Null\u0000Char"));

    // Batched lookup chunks > 500 thread IDs cleanly within one read transaction
    var manyIds = new ArrayList<String>(520);
    for (var i = 0; i < 510; i++) {
      manyIds.add("00000000-0000-7000-8000-" + String.format("%012d", i + 1));
    }
    manyIds.add(t2);
    assertEquals(Map.of(t2, Map.of("app-main", "Worker")), titles.titlesForThreads(manyIds));
  }
}
