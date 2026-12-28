/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerConfig;
import ai.singlr.sail.engine.ContainerState;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.SandboxAdoption;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import java.io.IOException;
import java.nio.file.Path;
import java.time.Duration;
import java.util.Objects;
import java.util.concurrent.TimeoutException;

/**
 * Orchestrates adopting an existing local Incus workspace container into a private {@code
 * keep_alive = 1} thread sandbox without restarting the container or touching its filesystem.
 */
final class SandboxAdopt {

  private static final Duration INSPECT_TIMEOUT = Duration.ofSeconds(10);
  private static final java.util.regex.Pattern LOWERCASE_CONTAINER =
      java.util.regex.Pattern.compile("[a-z0-9][a-z0-9-]*");

  private final Sqlite db;
  private final StreamLog streamLog;
  private final BoxInstances box;
  private final ContainerConfig config;

  SandboxAdopt(Sqlite db, StreamLog streamLog, ShellExec shell, Path locks) {
    this.db = Objects.requireNonNull(db, "db");
    this.streamLog = Objects.requireNonNull(streamLog, "streamLog");
    Objects.requireNonNull(shell, "shell");
    this.box = new BoxInstances(shell);
    this.config = new ContainerConfig(shell, locks);
  }

  SandboxAdoption.Adopted adopt(
      String container, String channelRef, String ownerOverride, String titleOverride)
      throws IOException, InterruptedException, TimeoutException {
    Strings.requireNonBlank(container, "Container");
    var trimmed = container.trim();
    if (!LOWERCASE_CONTAINER.matcher(trimmed).matches()) {
      throw new IllegalArgumentException(
          "Container name '" + trimmed + "' must use lowercase letters, digits, and hyphens.");
    }
    var inst =
        box.one(trimmed, INSPECT_TIMEOUT)
            .orElseThrow(
                () ->
                    new IllegalArgumentException(
                        "Incus container '" + container + "' was not found."));
    if (!"container".equals(inst.type())) {
      throw new IllegalArgumentException(
          "Incus instance '" + container + "' is not a container (type=" + inst.type() + ").");
    }
    if (inst.kind() instanceof BoxInstances.Template) {
      throw new IllegalArgumentException(
          "Refusing to adopt template container '" + container + "'.");
    }
    if (inst.key(BoxInstances.SPEC_KEY).isPresent()) {
      throw new IllegalArgumentException(
          "Refusing to adopt spec workspace container '" + container + "'.");
    }
    var pair = resolvePlace(inst, channelRef);
    var ownerRef =
        !Strings.isBlank(ownerOverride)
            ? ownerOverride.trim()
            : inst.key(BoxInstances.OWNER_ID_KEY)
                .or(() -> inst.key(BoxInstances.OWNER_KEY))
                .orElseThrow(
                    () ->
                        new IllegalArgumentException(
                            "Container '"
                                + container
                                + "' has no owner label; pass --owner <handle>."));
    var title =
        !Strings.isBlank(titleOverride)
            ? titleOverride.trim()
            : inst.key(BoxInstances.TITLE_KEY).orElse(inst.name());
    var state =
        inst.state() instanceof ContainerState.Running
            ? ComputerStore.State.RUNNING
            : ComputerStore.State.STOPPED;
    var templateVersion = inst.key(Workspaces.TEMPLATE_KEY).orElse(null);

    var adopted =
        SandboxAdoption.adopt(
            db,
            streamLog,
            channelRef,
            ownerRef,
            pair.project(),
            pair.workspace(),
            title,
            templateVersion,
            state);
    var labels = new java.util.ArrayList<String>();
    labels.add(BoxInstances.PROJECT_KEY + "=" + adopted.project());
    labels.add(BoxInstances.WORKSPACE_KEY + "=" + adopted.workspace());
    if (adopted.state() == ComputerStore.State.RUNNING
        || adopted.state() == ComputerStore.State.STOPPED) {
      labels.add(BoxInstances.READY_KEY + "=true");
    }
    labels.add(BoxInstances.OWNER_KEY + "=" + adopted.ownerHandle());
    labels.add(BoxInstances.OWNER_ID_KEY + "=" + adopted.ownerId());
    labels.add(BoxInstances.THREAD_KEY + "=" + adopted.threadId());
    labels.add(BoxInstances.TITLE_KEY + "=" + Strings.oneLine(adopted.title()).strip());
    var labelRes = config.set(inst.name(), labels);
    if (!labelRes.ok()) {
      throw new IOException(
          "Failed to label container '"
              + inst.name()
              + "': "
              + labelRes.stderr().strip()
              + " (re-run this command safely to retry labeling).");
    }
    return adopted;
  }

  private record Place(String project, String workspace) {}

  private Place resolvePlace(BoxInstances.Instance inst, String channelRef) {
    if (inst.kind() instanceof BoxInstances.Workspace(var project, var workspace, var ignored)) {
      return new Place(project, workspace);
    }
    var name = inst.name();
    var envProject =
        db.read(
                () ->
                    db.queryOne(
                        "SELECT e.project FROM channel_environments e"
                            + " JOIN channels c ON c.id = e.channel_id"
                            + " WHERE (c.id = ?1 OR c.name = ?1) AND c.archived_at IS NULL",
                        row -> row.text(0),
                        channelRef.trim()))
            .orElse(null);
    if (envProject != null
        && name.startsWith(envProject + "-")
        && name.length() > envProject.length() + 1) {
      return new Place(envProject, name.substring(envProject.length() + 1));
    }
    var dash = name.lastIndexOf('-');
    if (dash > 0 && dash < name.length() - 1) {
      return new Place(name.substring(0, dash), name.substring(dash + 1));
    }
    throw new IllegalArgumentException(
        "Container '"
            + name
            + "' must be named '<project>-<workspace>' so Sail can route terminals and files to"
            + " it.");
  }
}
