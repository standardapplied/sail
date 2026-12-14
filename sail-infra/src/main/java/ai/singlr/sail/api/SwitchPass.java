/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.ProjectStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.SwitchStore;
import java.time.Duration;
import java.util.HashMap;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Consumer;
import java.util.function.Function;

/**
 * The switch to channels on a running box (V8, rules 6 to 14): a pass of the server's, at its start
 * and each {@link #EVERY} until it is settled, not a step of {@code sail migrate}, since it reads
 * Incus. It converts only what the box held as its database crossed into this release ({@link
 * SwitchStore#crossing}): a project catalogued since, or a workspace Incus made since, is never
 * its; a database made fresh at this release is settled from the start. Each pass reads every
 * instance once, then makes each project a channel ({@link SwitchChannels}) and each workspace its
 * owner's private thread ({@link SwitchWorkspaces}). Incus that does not answer changes nothing:
 * the next pass tries again. Every write is one transaction recorded with what it made ({@link
 * SwitchStore}), so a restart, a second pass or a person's start of their workspace meanwhile never
 * makes anything twice. Templates are left as they are (rule 14). It is settled once {@value
 * #CLEAN_PASSES} passes in a row found nothing to do and nothing to wait for, so no absence is
 * acted on from one read; settled, it is recorded, and no later start runs it again. Each line is
 * said on the server's log once.
 */
public final class SwitchPass {

  /** How often the pass runs until it is settled. */
  static final Duration EVERY = Duration.ofMinutes(1);

  /** How many passes in a row find nothing left before the switch is settled. */
  static final int CLEAN_PASSES = 2;

  /**
   * What the server's log says when the database records no crossing: it cannot tell what the box
   * held, so it converts nothing and never settles on that absence.
   */
  static final String UNCROSSED =
      "The database records no crossing: nothing is converted, and the switch is not settled.";

  /** What the server's log says once the switch is settled. */
  static final String SETTLED =
      "Every project is a channel and every workspace its owner's thread: the switch is done.";

  private final SwitchStore store;
  private final ProjectStore projects;
  private final FdeStore fdes;
  private final SwitchBox box;
  private final SwitchChannels channels;
  private final SwitchWorkspaces workspaces;
  private final Consumer<String> log;
  private final Set<String> said = ConcurrentHashMap.newKeySet();
  private int clean;
  private boolean settled;

  /**
   * @param people whom a person acts as here, by id, while they may act
   * @param log writes a line on the server's log
   */
  SwitchPass(
      SwitchStore store,
      ProjectStore projects,
      FdeStore fdes,
      Function<String, Optional<Actor>> people,
      SwitchBox box,
      Consumer<String> log) {
    this.store = Objects.requireNonNull(store, "store");
    this.projects = Objects.requireNonNull(projects, "projects");
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.box = Objects.requireNonNull(box, "box");
    this.log = Objects.requireNonNull(log, "log");
    this.channels = new SwitchChannels(store, people, this::say);
    this.workspaces = new SwitchWorkspaces(store, fdes, box, this::say);
  }

  /**
   * The switch of this box: its database {@code db}, its stores, whom each person acts as ({@code
   * people}), and its Incus.
   */
  public static SwitchPass onTheBox(
      Sqlite db, MessagingRouter.Stores stores, Function<String, Optional<Actor>> people) {
    var shell = new ShellExecutor(false);
    return new SwitchPass(
        new SwitchStore(db, stores.streamLog(), stores.clock()),
        new ProjectStore(db),
        stores.fdes(),
        people,
        new IncusSwitchBox(shell, Workspaces.onThisBox(shell), SailPaths.locksDir()),
        SwitchPass::onTheServerLog);
  }

  /** Writes {@code line} on the server's log, as the switch says it. */
  static void onTheServerLog(String line) {
    System.err.println("  [switch] " + line);
  }

  /**
   * Runs the first pass now, then one each {@link #EVERY} until settled; answers how to stop them.
   * A switch settled before runs no pass.
   */
  public AutoCloseable start() {
    if (store.settled()) {
      settled = true;
      return () -> {};
    }
    var passes = new PeriodicPass("switch", this::pass);
    passes.runIfIdle();
    passes.start(EVERY);
    return passes;
  }

  /** One pass, as this box's machinery; nothing once settled. Never throws. */
  void pass() {
    if (settled) {
      return;
    }
    try {
      clean = once() ? clean + 1 : 0;
    } catch (RuntimeException failed) {
      clean = 0;
      say("The pass is left for the next: " + failed.getMessage());
    }
    if (clean >= CLEAN_PASSES) {
      store.settle();
      settled = true;
      say(SETTLED);
    }
  }

  /** Whether the switch is settled. */
  boolean settled() {
    return settled;
  }

  /**
   * One pass over what the database held as it crossed into this release ({@link
   * SwitchStore#crossing}): whether it found nothing to do and nothing to wait for.
   */
  private boolean once() {
    var crossing = store.crossing();
    if (crossing.isEmpty()) {
      say(UNCROSSED);
      return false;
    }
    List<BoxInstances.Instance> listed;
    try {
      listed = box.instances();
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
      return false;
    } catch (Exception unread) {
      say("Projects become channels once Incus answers: " + unread.getMessage());
      return false;
    }
    var catalog = projects.list();
    var channeled =
        channels.pass(
            catalog.stream()
                .filter(project -> crossing.get().holds(project.name(), project.createdAt()))
                .toList(),
            store.switchedProjects(),
            fdes.list());
    var standings = new HashMap<String, SwitchChannels.Standing>();
    catalog.forEach(project -> standings.put(project.name(), new SwitchChannels.Never()));
    standings.putAll(channeled.standings());
    var steps = workspaces.pass(listed, crossing.get().at(), standings, store.switchedWorkspaces());
    return !channeled.wrote()
        && channeled.standings().values().stream()
            .noneMatch(SwitchChannels.Waiting.class::isInstance)
        && steps.stream().allMatch(SwitchWorkspaces.Step.NONE::equals);
  }

  private void say(String line) {
    if (said.add(line)) {
      log.accept(line);
    }
  }
}
