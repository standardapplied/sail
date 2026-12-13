/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.config.TestDefinitions;
import ai.singlr.sail.identity.Acting;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;

/**
 * The world an Environment test runs in: Ada and Carol (members) and Bob (a viewer) in channel
 * {@code app}, whose Environment is the catalogued project {@code app} Ada made, and in channel
 * {@code bare}, which has none; the stores over one database with a clock the test moves, and what
 * the box knows as the test sets it.
 */
abstract class EnvironmentWorld {

  static final Instant AT = Instant.parse("2026-12-12T10:00:00Z");
  static final Instant SAVED = Instant.parse("2026-12-12T09:00:00Z");

  final AtomicReference<Instant> clock = new AtomicReference<>(AT);
  Sqlite db;
  StreamLog log;
  ChannelStore channels;
  EnvironmentStore environments;
  ProjectStore projects;
  FdeStore fdes;
  FakeFacts facts;
  String ada;
  String bob;
  String carol;
  String app;
  String bare;
  private Clock savedClock;

  @BeforeEach
  void setUpWorld() {
    savedClock = DateTimeUtils.clock;
    DateTimeUtils.clock = Clock.fixed(SAVED, ZoneOffset.UTC);
    db = Sqlite.openMemory();
    new SchemaManager(db).migrate();
    fdes = new FdeStore(db);
    log = new StreamLog(db, StreamLog.Listener.NONE);
    channels = new ChannelStore(db, log);
    environments = new EnvironmentStore(db, log, clock::get);
    projects = new ProjectStore(db);
    facts = new FakeFacts();
    ada = fdes.add("ada", "Ada", "ada@example.com", "member").id();
    bob = fdes.add("bob", "Bob", "bob@example.com", "viewer").id();
    carol = fdes.add("carol", "Carol", "carol@example.com", "member").id();
    Acting.as(
        "ada",
        () ->
            projects.upsert(
                TestDefinitions.yaml(
                    """
                    name: app
                    resources:
                      cpu: 4
                      memory: 8GB
                      disk: 50GB
                    repos:
                      - url: https://github.com/acme/app.git
                        path: app
                        branch: dev
                    agent:
                      type: claude-code
                      install: [claude-code, codex]
                    """)));
    app = channels.createChannel(ada, "c-app", "app").value().id();
    environments.link(app, "app");
    bare = channels.createChannel(ada, "c-bare", "bare").value().id();
    for (var channel : List.of(app, bare)) {
      channels.addMember(ada, channel, bob);
      channels.addMember(ada, channel, carol);
    }
    DateTimeUtils.clock = Clock.fixed(AT, ZoneOffset.UTC);
  }

  @AfterEach
  void tearDownWorld() {
    DateTimeUtils.clock = savedClock;
    db.close();
  }

  static Actor member(String handle) {
    return person(handle, Role.MEMBER);
  }

  static Actor person(String handle, Role role) {
    return new Actor(handle, role, Actor.Lane.API);
  }
}
