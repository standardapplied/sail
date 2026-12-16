/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import ai.singlr.sail.identity.ProjectScope;
import java.util.Comparator;
import java.util.List;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class ChannelCandidatesTest {

  private Sqlite db;
  private FdeStore fdes;
  private StreamLog log;
  private ChannelStore channels;
  private ChannelCandidates candidates;
  private String ada;
  private String bob;
  private String admin;

  @BeforeEach
  void setUp() {
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    fdes = new FdeStore(db);
    log = new StreamLog(db, StreamLog.Listener.NONE);
    channels = new ChannelStore(db, log);
    candidates = new ChannelCandidates(db, log);
    ada = fdes.add("ada", "Ada Lovelace", "ada@example.com", "member").id();
    bob = fdes.add("bob", null, "bob@example.com", "member").id();
    admin = fdes.add("boss", "Boss Admin", "boss@example.com", "admin").id();
  }

  @AfterEach
  void tearDown() {
    db.close();
  }

  @Test
  void candidatesAreTheActivePeopleNotInTheChannelByIdWhomTheCallerMayList() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    var all = ProjectScope.all();
    var bobCandidate = new ChannelCandidates.Candidate(bob, "bob", "bob");
    var bossCandidate = new ChannelCandidates.Candidate(admin, "Boss Admin", "boss");
    var listed = candidates.of(ada, channel.id(), all);
    assertEquals(
        Stream.of(bobCandidate, bossCandidate)
            .sorted(Comparator.comparing(ChannelCandidates.Candidate::id))
            .toList(),
        listed.value(),
        "everyone active but the caller, a member, in the order of their ids");
    assertEquals(log.position(), listed.seq());

    channels.addMember(ada, channel.id(), bob);
    assertEquals(List.of(bossCandidate), candidates.of(ada, channel.id(), all).value());
    channels.removeMember(ada, channel.id(), bob);
    assertEquals(
        List.of(bob, admin).stream().sorted().toList(),
        candidates.of(ada, channel.id(), all).value().stream()
            .map(ChannelCandidates.Candidate::id)
            .toList(),
        "one who left is listed again");

    db.execute("UPDATE fdes SET status = 'disabled' WHERE id = ?", admin);
    assertEquals(List.of(bobCandidate), candidates.of(ada, channel.id(), all).value());
    fdes.remove(bob);
    assertEquals(List.of(), candidates.of(ada, channel.id(), all).value());
  }

  @Test
  void candidatesAreListedByIdAsTheMembersAreWhateverTheirHandles() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    channels.addMember(ada, channel.id(), bob);
    channels.addMember(ada, channel.id(), admin);
    for (var person : List.of(List.of("fde_2", "anna"), List.of("fde_1", "zed"))) {
      db.execute(
          "INSERT INTO fdes (id, handle, role, status, created_at) VALUES (?, ?, 'member', 'active', 1)",
          person.get(0),
          person.get(1));
    }

    assertEquals(
        List.of(
            new ChannelCandidates.Candidate("fde_1", "zed", "zed"),
            new ChannelCandidates.Candidate("fde_2", "anna", "anna")),
        candidates.of(ada, channel.id(), ProjectScope.all()).value());
  }

  @Test
  void candidatesOfAScopedCallerAreOnlyThePeopleTheRosterListsThem() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    var carol = fdes.add("carol", "Carol", "carol@example.com", "viewer").id();
    fdes.restrict("carol");
    fdes.grant("carol", "apollo");
    fdes.restrict("bob");

    assertEquals(
        List.of(carol, admin).stream().sorted().toList(),
        candidates.of(ada, channel.id(), ProjectScope.of(List.of("apollo"))).value().stream()
            .map(ChannelCandidates.Candidate::id)
            .toList(),
        "those who can touch a project the caller holds: bob, granted nothing, is not listed");
    assertEquals(List.of(), candidates.of(ada, channel.id(), ProjectScope.of(List.of())).value());
  }

  @Test
  void candidatesAreRefusedAsAbsentToAnyoneNotInTheChannel() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    var all = ProjectScope.all();
    for (var stranger : List.of(bob, admin)) {
      assertEquals(
          "Channel not found.",
          assertThrows(
                  MessagingNotFoundException.class,
                  () -> candidates.of(stranger, channel.id(), all))
              .getMessage());
    }
    channels.addMember(ada, channel.id(), bob);
    channels.removeMember(ada, channel.id(), bob);
    assertThrows(MessagingNotFoundException.class, () -> candidates.of(bob, channel.id(), all));
  }

  @Test
  void atMostTheCeilingAreListedTheFirstByIdInTheSameStatementsHoweverManyPeople() {
    var channel = channels.createChannel(ada, "c1", "app").value();
    channels.addMember(ada, channel.id(), bob);
    channels.addMember(ada, channel.id(), admin);
    var few = db.statements();
    candidates.of(ada, channel.id(), ProjectScope.all());
    var statements = db.statements() - few;
    for (var n = 0; n < MessagingLimits.CANDIDATES_MAX + 5; n++) {
      db.execute(
          "INSERT INTO fdes (id, handle, role, status, created_at) VALUES (?, ?, 'member', 'active', 1)",
          "fde_%05d".formatted(n),
          "h%05d".formatted(n));
    }

    var many = db.statements();
    var listed = candidates.of(ada, channel.id(), ProjectScope.all()).value();
    assertEquals(statements, db.statements() - many, "one read of the roster, whatever it holds");
    assertEquals(MessagingLimits.CANDIDATES_MAX, listed.size());
    assertEquals(1_000, MessagingLimits.CANDIDATES_MAX);
    assertEquals("fde_00000", listed.getFirst().id());
    assertEquals("fde_00999", listed.getLast().id());
  }
}
