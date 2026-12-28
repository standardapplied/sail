/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.SailPaths;
import ai.singlr.sail.engine.ShellExecutor;
import ai.singlr.sail.store.BoxDatabase;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.util.LinkedHashMap;
import java.util.concurrent.Callable;
import picocli.CommandLine.Command;
import picocli.CommandLine.Option;
import picocli.CommandLine.Parameters;

/**
 * Adopts an existing local Incus container into a private {@code keep_alive = 1} thread sandbox so
 * long-lived engineering workspaces appear in the apps without restarting or losing data.
 */
@Command(
    name = "adopt",
    description = "Adopt an existing local Incus container into a keep-alive thread sandbox.",
    mixinStandardHelpOptions = true)
public final class SandboxAdoptCommand implements Callable<Integer> {

  @Parameters(index = "0", paramLabel = "<container>", description = "Incus container name.")
  private String container;

  @Option(
      names = "--channel",
      required = true,
      paramLabel = "<channel>",
      description = "Target channel name or UUID.")
  private String channel;

  @Option(
      names = "--owner",
      paramLabel = "<handle>",
      description = "Owner handle or user ID (defaults to container label).")
  private String owner;

  @Option(
      names = "--title",
      paramLabel = "<title>",
      description = "Thread title (defaults to container title label or name).")
  private String title;

  @Option(names = "--json", description = "Emit machine-readable JSON output.")
  private boolean json;

  @Override
  public Integer call() throws Exception {
    try (var db = Sqlite.open(SailPaths.controlPlaneDb())) {
      BoxDatabase.prepare(db);
      var streamLog = new StreamLog(db, StreamLog.Listener.NONE);
      var adopt = new SandboxAdopt(db, streamLog, new ShellExecutor(false), SailPaths.locksDir());
      var result = adopt.adopt(container, channel, owner, title);
      if (json) {
        var out = new LinkedHashMap<String, Object>();
        out.put("thread_id", result.threadId());
        out.put("channel_id", result.channelId());
        out.put("channel_name", result.channelName());
        out.put("owner_id", result.ownerId());
        out.put("owner_handle", result.ownerHandle());
        out.put("project", result.project());
        out.put("workspace", result.workspace());
        out.put("title", result.title());
        out.put("state", result.state().wire());
        out.put("keep_alive", true);
        out.put("already_adopted", result.alreadyAdopted());
        System.out.println(YamlUtil.dumpJson(out));
      } else {
        System.out.printf(
            "%s sandbox %s-%s -> thread %s in #%s (owner=%s, state=%s, keep_alive=true)%n",
            result.alreadyAdopted() ? "Already adopted" : "Adopted",
            result.project(),
            result.workspace(),
            result.threadId(),
            result.channelName(),
            result.ownerHandle(),
            result.state().wire());
      }
      return 0;
    }
  }
}
