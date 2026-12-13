/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.Role;
import ai.singlr.sail.store.Sqlite;
import java.util.ArrayList;
import java.util.List;

/**
 * The box a {@link ThreadBench}'s threads' computers live on: its workspaces as {@link ChatBench}'s
 * Incus lists them (sam's {@code try}, tom's {@code tom}, sam's {@code dock} of beta), and {@link
 * FakeComputers} that lists each computer it makes there too, labelled for the person it was made
 * as, so a chat finds it as it finds any workspace.
 */
final class BenchComputers {

  private final ChatBench chat;
  private final List<String> listed = new ArrayList<>();

  private BenchComputers(ChatBench chat) {
    this.chat = chat;
  }

  /**
   * Computers on {@code chat}'s box, which holds sam's and tom's workspaces, each person acting as
   * a member, or as an admin for Ada, on the API's lane.
   */
  static FakeComputers over(ChatBench chat, String samId, String tomId) {
    var box = new BenchComputers(chat);
    var computers =
        new FakeComputers(
            box::made,
            id ->
                chat.fdes
                    .byId(id)
                    .map(
                        fde ->
                            new Actor(
                                fde.handle(),
                                fde.handle().equals("ada") ? Role.ADMIN : Role.MEMBER,
                                Actor.Lane.API)));
    box.listed.add(ChatBench.workspace("try", "sam", samId));
    box.listed.add(ChatBench.workspace("tom", "tom", tomId));
    box.listed.add(ChatBench.workspace("beta", "dock", "sam", samId));
    box.listInstances();
    computers.running.put(new ComputerMaker.Place("acme", "try"), true);
    computers.running.put(new ComputerMaker.Place("acme", "tom"), true);
    computers.running.put(new ComputerMaker.Place("beta", "dock"), true);
    return computers;
  }

  /** Thread {@code threadId}'s computer {@code place} made, labelled for it and its maker. */
  private void made(ComputerMaker.Place place, String threadId) {
    var owner = Actor.current().handle();
    var ownerId = chat.fdes.byHandle(owner).orElseThrow().id();
    var instance = place.project() + "-" + place.workspace();
    var json =
        ChatBench.workspace(place.project(), place.workspace(), owner, ownerId)
            .replace(
                "\"user.sail.ready\"",
                "\"user.sail.thread\": \"" + threadId + "\", \"user.sail.ready\"");
    chat.incus.onOk("incus list ^" + instance + "$", "[" + json + "]");
    chat.processes.container().holdsInstance(instance);
    listed.add(json);
    listInstances();
  }

  private void listInstances() {
    chat.incus.onOk("incus list --format json", "[" + String.join(", ", listed) + "]");
  }

  /**
   * Thread {@code threadId} bound to its owner's workspace {@code workspace} in database {@code
   * db}, as the upgrade to V5 (migration 1018) leaves a thread whose agent ran there before ({@link
   * ThreadBench#share}).
   */
  static void share(Sqlite db, String threadId, String workspace) {
    db.execute(
        "INSERT INTO thread_computers (thread_id, project, workspace, state, shared, since)"
            + " SELECT t.id, c.name, ?2, 'running', 1, t.created_at FROM threads t"
            + " JOIN channels c ON c.id = t.channel_id WHERE t.id = ?1",
        threadId,
        workspace);
  }
}
