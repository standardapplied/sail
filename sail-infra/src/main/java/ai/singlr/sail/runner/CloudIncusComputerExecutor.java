/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ShellExec;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.regex.Pattern;

/**
 * Worker-side {@link RunnerComputerExecutor} for {@code cloud_incus} runner nodes backed by local
 * Incus + ZFS storage pools. Validates all identifiers, thread ownership, and resource limits
 * strictly before invoking {@link IncusRunnerCli}.
 */
public final class CloudIncusComputerExecutor implements RunnerComputerExecutor {

  public static final String DEFAULT_IMAGE = "images:ubuntu/24.04";
  static final String UNSUPPORTED_HOLDINGS =
      "Remote git holdings inspection is not yet supported on this runner";
  private static final int MAX_LABEL_LENGTH = 256;
  private static final Pattern SAFE_CPU = Pattern.compile("^[1-9][0-9]{0,2}$");
  private static final Pattern SAFE_MEMORY = Pattern.compile("^[1-9][0-9]{0,6}(?:[KMGT]i?B)$");

  private final IncusRunnerCli cli;
  private final String storagePool;
  private final String defaultImage;
  private final Set<String> active = ConcurrentHashMap.newKeySet();

  public CloudIncusComputerExecutor(ShellExec shell, String storagePool) {
    this(shell, storagePool, IncusRunnerCli.defaultLocksDir(), DEFAULT_IMAGE);
  }

  public CloudIncusComputerExecutor(ShellExec shell, String storagePool, Path locksDir) {
    this(shell, storagePool, locksDir, DEFAULT_IMAGE);
  }

  public CloudIncusComputerExecutor(
      ShellExec shell, String storagePool, Path locksDir, String defaultImage) {
    this.cli = new IncusRunnerCli(shell, locksDir);
    this.storagePool = RunnerCapabilities.validateOptionalPool(storagePool);
    this.defaultImage = Strings.isBlank(defaultImage) ? DEFAULT_IMAGE : defaultImage.strip();
  }

  @Override
  public Map<String, Object> bringUp(
      String project,
      String workspace,
      String threadId,
      String title,
      boolean shared,
      Map<String, Object> options)
      throws Exception {
    var instance = IncusRunnerCli.instanceName(project, workspace);
    var limitArgs = validatedResourceLimitArgs(options);
    var existing = cli.queryInstance(instance);
    if (existing.isPresent()) {
      var info = existing.get();
      requireThreadOwnership(info, threadId);
      if (Strings.isBlank(info.config().get(BoxInstances.READY_KEY))) {
        configureInstance(
            instance, project, workspace, threadId, title, info.templateVersion(), limitArgs);
      }
      if (!info.running()) {
        cli.runOrThrow(List.of("incus", "start", instance), "incus start " + instance);
      }
      active.add(instance);
      return runningPayload(instance, info.templateVersion());
    }
    if (shared) {
      throw new IllegalStateException("Workspace " + workspace + " of " + project + " is gone.");
    }
    var templateVersion = createInstance(project, instance);
    try {
      configureInstance(instance, project, workspace, threadId, title, templateVersion, limitArgs);
      cli.runOrThrow(List.of("incus", "start", instance), "incus start " + instance);
    } catch (Exception failure) {
      bestEffortDelete(instance);
      throw failure;
    }
    active.add(instance);
    return runningPayload(instance, templateVersion);
  }

  @Override
  public Map<String, Object> start(String project, String workspace, String threadId)
      throws Exception {
    return bringUp(project, workspace, threadId, "", false, Map.of());
  }

  @Override
  public Map<String, Object> stop(String project, String workspace, String threadId)
      throws Exception {
    var instance = IncusRunnerCli.instanceName(project, workspace);
    var existing = cli.queryInstance(instance);
    if (existing.isPresent()) {
      requireThreadOwnership(existing.get(), threadId);
      if (existing.get().running()) {
        cli.stopInstance(instance);
      }
    }
    active.remove(instance);
    return Map.of("instance", instance, "stopped", true, "state", "stopped", "running", false);
  }

  @Override
  public Map<String, Object> delete(String project, String workspace, String threadId)
      throws Exception {
    var instance = IncusRunnerCli.instanceName(project, workspace);
    var existing = cli.queryInstance(instance);
    if (existing.isPresent()) {
      requireThreadOwnership(existing.get(), threadId);
      if (existing.get().running()) {
        cli.stopInstance(instance);
      }
      cli.runOrThrow(List.of("incus", "delete", "--force", instance), "incus delete " + instance);
    }
    active.remove(instance);
    return Map.of("deleted", true, "instance", instance);
  }

  @Override
  public Map<String, Object> inspect(String project, String workspace) throws Exception {
    var instance = IncusRunnerCli.instanceName(project, workspace);
    var existing = cli.queryInstance(instance);
    if (existing.isEmpty()) {
      active.remove(instance);
      return Map.of("exists", false, "state", "absent", "running", false, "instance", instance);
    }
    var info = existing.get();
    if (info.running()) {
      active.add(instance);
    } else {
      active.remove(instance);
    }
    var out = new LinkedHashMap<String, Object>();
    out.put("exists", true);
    out.put("state", info.state());
    out.put("running", info.running());
    out.put("instance", instance);
    if (Strings.isNotBlank(info.pool())) {
      out.put("pool", info.pool());
    }
    if (Strings.isNotBlank(info.templateVersion())) {
      out.put("template_version", info.templateVersion());
    }
    return out;
  }

  @Override
  public Map<String, Object> holdings(String project, String workspace, String threadId)
      throws Exception {
    var instance = IncusRunnerCli.instanceName(project, workspace);
    var existing = cli.queryInstance(instance);
    if (existing.isPresent()) {
      requireThreadOwnership(existing.get(), threadId);
    }
    return Map.of("unreadable", UNSUPPORTED_HOLDINGS);
  }

  @Override
  public Map<String, Object> rest(String project, String workspace, String threadId)
      throws Exception {
    var instance = IncusRunnerCli.instanceName(project, workspace);
    var existing = cli.queryInstance(instance);
    if (existing.isEmpty()) {
      active.remove(instance);
      return Map.of("stopped", true);
    }
    requireThreadOwnership(existing.get(), threadId);
    if (!existing.get().running()) {
      active.remove(instance);
      return Map.of("stopped", true);
    }
    if (cli.isAttended(instance)) {
      active.add(instance);
      return Map.of("stopped", false);
    }
    cli.stopInstance(instance);
    active.remove(instance);
    return Map.of("stopped", true);
  }

  @Override
  public Map<String, Object> retire(String project, String workspace, String threadId)
      throws Exception {
    var instance = IncusRunnerCli.instanceName(project, workspace);
    var existing = cli.queryInstance(instance);
    if (existing.isEmpty()) {
      active.remove(instance);
      return Map.of();
    }
    requireThreadOwnership(existing.get(), threadId);
    if (existing.get().running() && cli.isAttended(instance)) {
      throw new IllegalStateException(
          "Workspace " + workspace + " of " + project + " is currently attended.");
    }
    var held = holdings(project, workspace, threadId);
    if (held.get("unreadable") instanceof String reason) {
      stopIfRunning(instance, existing.get());
      return Map.of("kept_why", "UNREAD", "kept_detail", reason);
    }
    if (held.get("repositories") instanceof List<?> repos && !repos.isEmpty()) {
      stopIfRunning(instance, existing.get());
      return Map.of("kept_why", "UNSAVED", "kept_detail", "Workspace has unsaved repositories.");
    }
    delete(project, workspace, threadId);
    return Map.of();
  }

  @Override
  public int activeComputers() {
    return active.size();
  }

  private void stopIfRunning(String instance, IncusRunnerCli.InstanceSummary info)
      throws Exception {
    if (info.running()) {
      cli.stopInstance(instance);
    }
    active.remove(instance);
  }

  private void bestEffortDelete(String instance) {
    try {
      cli.runOrThrow(List.of("incus", "delete", "--force", instance), "cleanup " + instance);
    } catch (Exception ignored) {
      var unused = ignored;
    }
  }

  private String createInstance(String project, String instance) throws Exception {
    var templateName = project + BoxInstances.TEMPLATE_SUFFIX;
    var template =
        templateName.length() <= IncusRunnerCli.MAX_INSTANCE_NAME
            ? cli.queryInstance(templateName)
            : Optional.<IncusRunnerCli.InstanceSummary>empty();
    var command = new ArrayList<String>();
    String templateVersion = null;
    if (template.isPresent()) {
      command.add("incus");
      command.add("copy");
      var currentVersion = template.get().config().get(IncusRunnerCli.TEMPLATE_CURRENT_KEY);
      templateVersion = Strings.isNotBlank(currentVersion) ? currentVersion.strip() : null;
      command.add(templateVersion != null ? templateName + "/" + templateVersion : templateName);
      command.add(instance);
    } else {
      command.addAll(List.of("incus", "init", defaultImage, instance));
    }
    if (storagePool != null) {
      command.addAll(List.of("-s", storagePool));
    }
    cli.runOrThrow(command, "create container " + instance);
    return templateVersion;
  }

  private void configureInstance(
      String instance,
      String project,
      String workspace,
      String threadId,
      String title,
      String templateVersion,
      List<String> limitArgs)
      throws Exception {
    var assignments =
        new ArrayList<>(
            List.of(
                BoxInstances.PROJECT_KEY + "=" + project,
                BoxInstances.WORKSPACE_KEY + "=" + workspace,
                BoxInstances.READY_KEY + "=true"));
    if (Strings.isNotBlank(threadId)) {
      assignments.add(BoxInstances.THREAD_KEY + "=" + boundedLabel(threadId));
    }
    if (Strings.isNotBlank(title)) {
      assignments.add(BoxInstances.TITLE_KEY + "=" + boundedLabel(title));
    }
    if (Strings.isNotBlank(templateVersion)) {
      assignments.add(IncusRunnerCli.TEMPLATE_VERSION_KEY + "=" + boundedLabel(templateVersion));
    }
    assignments.addAll(limitArgs);
    cli.setConfig(instance, assignments);
  }

  private static void requireThreadOwnership(IncusRunnerCli.InstanceSummary info, String threadId) {
    var recorded = info.config().get(BoxInstances.THREAD_KEY);
    if (Strings.isBlank(recorded)) {
      return;
    }
    if (Strings.isBlank(threadId) || !recorded.equals(boundedLabel(threadId))) {
      throw new IllegalStateException(
          "Workspace " + info.name() + " belongs to a different thread.");
    }
  }

  private static String boundedLabel(String raw) {
    var oneLine = Strings.oneLine(raw).strip();
    return oneLine.length() <= MAX_LABEL_LENGTH ? oneLine : oneLine.substring(0, MAX_LABEL_LENGTH);
  }

  private static List<String> validatedResourceLimitArgs(Map<String, Object> options) {
    if (options == null || options.isEmpty()) {
      return List.of();
    }
    var args = new ArrayList<String>();
    if (options.get("cpu") != null) {
      var cpu = String.valueOf(options.get("cpu")).strip();
      if (!SAFE_CPU.matcher(cpu).matches()) {
        throw new IllegalArgumentException("Invalid cpu limit: '" + cpu + "'.");
      }
      args.add("limits.cpu=" + cpu);
    }
    if (options.get("memory") != null) {
      var memory = String.valueOf(options.get("memory")).strip();
      if (!SAFE_MEMORY.matcher(memory).matches()) {
        throw new IllegalArgumentException("Invalid memory limit: '" + memory + "'.");
      }
      args.add("limits.memory=" + memory);
    }
    return args;
  }

  private static Map<String, Object> runningPayload(String instance, String templateVersion) {
    var map = new LinkedHashMap<String, Object>();
    map.put("instance", instance);
    map.put("state", "running");
    map.put("running", true);
    if (Strings.isNotBlank(templateVersion)) {
      map.put("template_version", templateVersion);
    }
    return map;
  }
}
