/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.time.InstantSource;
import java.util.List;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/**
 * Whose a thread's own computer is, as the store says it: its owner's while they are a member of
 * the channel whose Environment its project is, of that thread alone, and never a shared one's.
 */
class ChannelComputersTest {

  private Sqlite db;
  private ChannelStore channels;
  private String channel;
  private String thread;
  private String ada;
  private String bob;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    var fdes = new FdeStore(db);
    ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "member").id();
    var log = new StreamLog(db, StreamLog.Listener.NONE);
    channels = new ChannelStore(db, log);
    channel = channels.createChannel(ada, "c-1", "acme").value().id();
    EnvironmentStoreTest.link(db, channel, "acme");
    channels.addMember(ada, channel, bob);
    thread =
        new ThreadStore(db, log)
            .createThread(
                ada, channel, "t1", "Ship", "Hi", ThreadStore.Visibility.CHANNEL, List.of())
            .value()
            .id();
    new ComputerStore(db, log, InstantSource.system()).begin(ada, thread, List.of("t-1"), 4, true);
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void aThreadsOwnComputerIsItsOwnersWhileTheyAreAMemberAndNoOneElses() {
    var computers = new ChannelComputers(db);

    assertTrue(computers.owns("ada", "acme", "t-1", null));
    assertTrue(computers.owns("ada", "acme", "t-1", thread));
    assertFalse(computers.owns("ada", "acme", "t-1", "another-thread"));
    assertFalse(computers.owns("ada", "acme", "t-2", null), "another workspace");
    assertFalse(computers.owns("bob", "acme", "t-1", null), "a member who is not its owner");
    assertFalse(computers.owns(null, "acme", "t-1", null), "a credential that names no one");
    db.execute("UPDATE thread_computers SET shared = 1 WHERE thread_id = ?1", thread);
    assertFalse(
        computers.owns("ada", "acme", "t-1", null), "a shared workspace is no thread's own");
    db.execute("UPDATE thread_computers SET shared = 0 WHERE thread_id = ?1", thread);
    channels.removeMember(ada, channel, ada);
    assertFalse(computers.owns("ada", "acme", "t-1", null), "once they leave the channel");
  }
}
