/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import ai.singlr.sail.common.PrivateDirectory;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.CapabilityMaterializer;
import ai.singlr.sail.engine.ContainerExec;
import ai.singlr.sail.engine.ContainerFilePush;
import ai.singlr.sail.engine.ContainerSailBinary;
import ai.singlr.sail.engine.PersonAuthBundle;
import ai.singlr.sail.engine.PersonAuthMount;
import ai.singlr.sail.engine.ProjectSkillInstaller;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.engine.StageSkill;
import ai.singlr.sail.harness.Harnesses;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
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
  private final Set<String> containersWithMcp = ConcurrentHashMap.newKeySet();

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
      ContainerSailBinary.syncAllQuietly(cli.shell(), instance);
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
    ContainerSailBinary.syncAllQuietly(cli.shell(), instance);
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
    var recordedThread = info.config().get(BoxInstances.THREAD_KEY);
    if (Strings.isNotBlank(recordedThread)) {
      out.put("thread_id", recordedThread);
    }
    return out;
  }

  @Override
  public Map<String, Object> holdings(String project, String workspace, String threadId)
      throws Exception {
    var instance = IncusRunnerCli.instanceName(project, workspace);
    var existing = cli.queryInstance(instance);
    if (existing.isEmpty()) {
      return Map.of("repositories", List.of());
    }
    requireThreadOwnership(existing.get(), threadId);
    var startedTemporarily = false;
    if (!existing.get().running()) {
      try {
        cli.runOrThrow(List.of("incus", "start", instance), "incus start " + instance);
        startedTemporarily = true;
      } catch (Exception startFailed) {
        return Map.of(
            "unreadable",
            "Failed to start container '" + instance + "': " + startFailed.getMessage());
      }
    }
    try {
      return RemoteGitHoldings.inspectContainer(cli.shell(), instance);
    } finally {
      if (startedTemporarily) {
        try {
          cli.stopInstance(instance);
        } catch (Exception ignored) {
          var unused = ignored;
        }
      }
    }
  }

  @Override
  public Map<String, Object> list() throws Exception {
    var instances = cli.listAllInstances();
    var computers = new ArrayList<Map<String, Object>>();
    var runningNow = new java.util.HashSet<String>();
    for (var info : instances) {
      var project = info.config().get(BoxInstances.PROJECT_KEY);
      var workspace = info.config().get(BoxInstances.WORKSPACE_KEY);
      if (Strings.isBlank(project) || Strings.isBlank(workspace)) {
        continue;
      }
      if (info.running()) {
        runningNow.add(info.name());
      }
      var entry = new LinkedHashMap<String, Object>();
      entry.put("project", project);
      entry.put("workspace", workspace);
      entry.put("running", info.running());
      var tid = info.config().get(BoxInstances.THREAD_KEY);
      if (Strings.isNotBlank(tid)) {
        entry.put("thread_id", tid);
      }
      computers.add(entry);
    }
    active.retainAll(runningNow);
    active.addAll(runningNow);
    return Map.of("computers", computers);
  }

  /** Hydrates {@link #activeComputers()} from real Incus state (call on boot & reconnect). */
  public void syncActiveFromIncus() {
    try {
      list();
    } catch (Exception ignored) {
      var unused = ignored;
    }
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
    if (RemoteGitHoldings.hasUnsavedWork(held)) {
      stopIfRunning(instance, existing.get());
      return Map.of("kept_why", "UNSAVED", "kept_detail", "Workspace has unsaved repositories.");
    }
    delete(project, workspace, threadId);
    return Map.of();
  }

  @Override
  public Map<String, Object> prepareTurn(
      String project,
      String workspace,
      String threadId,
      String harnessName,
      Map<String, String> skills,
      String mcpJson)
      throws Exception {
    var instance = IncusRunnerCli.instanceName(project, workspace);
    var existing = cli.queryInstance(instance);
    if (existing.isEmpty()) {
      throw new IllegalStateException("Container " + instance + " does not exist.");
    }
    requireThreadOwnership(existing.get(), threadId);
    var harness =
        Harnesses.of(Strings.isBlank(harnessName) ? Harnesses.DEFAULT.yamlName() : harnessName);
    var effectiveSkills = new LinkedHashMap<>(skills);
    if ((effectiveSkills.containsKey("sail-company") || effectiveSkills.containsKey("sail-office"))
        && !ContainerSailBinary.ensureAvailableForCompanySkill(cli.shell(), instance)) {
      effectiveSkills.remove("sail-company");
      effectiveSkills.remove("sail-office");
      System.err.println(
          "  [runner] Warning: "
              + ContainerSailBinary.CONTAINER_BINARY_PATH
              + " is unavailable in "
              + instance
              + "; withholding sail-company and sail-office skills.");
    }
    var byName = new LinkedHashMap<String, byte[]>();
    var stageSkills = new ArrayList<StageSkill>(effectiveSkills.size());
    for (var entry : effectiveSkills.entrySet()) {
      var bytes = entry.getValue().getBytes(StandardCharsets.UTF_8);
      byName.put(entry.getKey(), bytes);
      var file =
          new StageSkill.File(
              StageSkill.MANIFEST,
              ai.singlr.sail.common.Secrets.hash(entry.getValue()),
              bytes.length,
              0644);
      stageSkills.add(StageSkill.of(entry.getKey(), entry.getValue(), List.of(file)));
    }
    ProjectSkillInstaller.installAll(
        cli.shell(),
        instance,
        ProjectSkillInstaller.skillsDirOf(harness),
        stageSkills,
        (skill, file) -> new ByteArrayInputStream(byName.get(skill.name())),
        ProjectSkillInstaller.COMPANY_STAMP);
    if (Strings.isBlank(mcpJson)) {
      containersWithMcp.remove(instance);
      cli.shell()
          .exec(
              ContainerExec.asDevUser(
                  instance, List.of("rm", "-f", CapabilityMaterializer.MCP_JSON_PATH)));
    } else {
      var targetDir = ContainerExec.DEV_HOME + "/.sail";
      cli.runOrThrow(
          ContainerExec.asDevUser(instance, List.of("mkdir", "-p", targetDir)),
          "create " + targetDir + " in " + instance);
      var staged = Files.createTempFile("sail-remote-mcp-", ".tmp");
      try {
        Files.writeString(staged, mcpJson, StandardCharsets.UTF_8);
        ContainerFilePush.push(
            cli.shell(),
            instance,
            CapabilityMaterializer.MCP_JSON_PATH,
            staged,
            List.of(
                "--uid", ContainerExec.DEV_UID, "--gid", ContainerExec.DEV_GID, "--mode", "0600"));
      } finally {
        Files.deleteIfExists(staged);
      }
      containersWithMcp.add(instance);
    }
    return Map.of("ok", true);
  }

  @Override
  public String mcpConfigPath(String project, String workspace) {
    var instance = IncusRunnerCli.instanceName(project, workspace);
    return containersWithMcp.contains(instance) ? CapabilityMaterializer.MCP_JSON_PATH : null;
  }

  @Override
  public Map<String, Object> seedAuth(
      String project, String workspace, String threadId, Map<?, ?> files) throws Exception {
    var instance = IncusRunnerCli.instanceName(project, workspace);
    if (PersonAuthMount.isTemplate(instance)) {
      throw new SecurityException("Refusing to seed person auth into template: " + instance);
    }
    var existing = cli.queryInstance(instance);
    if (existing.isEmpty()) {
      throw new IllegalStateException("Container " + instance + " does not exist.");
    }
    requireThreadOwnership(existing.get(), threadId);
    if (files == null || files.isEmpty()) {
      return Map.of("seeded", 0);
    }
    var stage = Files.createTempDirectory("sail-auth-seed-");
    try {
      PrivateDirectory.ensure(stage);
      var unpacked = PersonAuthBundle.unpack(stage, files);
      if (unpacked == 0) {
        return Map.of("seeded", 0);
      }
      try (var walk = Files.walk(stage, 6)) {
        for (var file : walk.sorted().toList()) {
          if (Files.isSymbolicLink(file) || !Files.isRegularFile(file)) {
            continue;
          }
          var rel = stage.relativize(file).toString().replace('\\', '/');
          var targetPath = ContainerExec.DEV_HOME + "/" + rel;
          var parentDir = targetPath.substring(0, targetPath.lastIndexOf('/'));
          cli.runOrThrow(
              ContainerExec.asDevUser(instance, List.of("mkdir", "-p", parentDir)),
              "mkdir " + parentDir);
          ContainerFilePush.push(
              cli.shell(),
              instance,
              targetPath,
              file,
              List.of(
                  "--uid",
                  ContainerExec.DEV_UID,
                  "--gid",
                  ContainerExec.DEV_GID,
                  "--mode",
                  "0600"));
          var mtime = Files.getLastModifiedTime(file).toInstant();
          if (mtime.isAfter(java.time.Instant.EPOCH)) {
            var formatted =
                String.format(
                    java.util.Locale.ROOT,
                    "@%d.%03d",
                    mtime.getEpochSecond(),
                    mtime.getNano() / 1_000_000);
            cli.runOrThrow(
                ContainerExec.asDevUser(
                    instance, List.of("touch", "-d", formatted, "--", targetPath)),
                "touch " + targetPath);
          }
        }
      }
      return Map.of("seeded", unpacked);
    } finally {
      deleteTempTree(stage);
    }
  }

  @Override
  public Map<String, Object> captureAuth(String project, String workspace, String threadId)
      throws Exception {
    var instance = IncusRunnerCli.instanceName(project, workspace);
    if (PersonAuthMount.isTemplate(instance)) {
      throw new SecurityException("Refusing to capture person auth from template: " + instance);
    }
    var existing = cli.queryInstance(instance);
    if (existing.isEmpty() || !existing.get().running()) {
      return Map.of("files", Map.of());
    }
    requireThreadOwnership(existing.get(), threadId);
    var script =
        "set -eu; cd /home/dev; for p in \"$@\"; do"
            + " if [ -e \"$p\" ] && [ ! -L \"$p\" ]; then"
            + " find \"$p\" -maxdepth 4 -type f ! -type l -print;"
            + " fi; done | while IFS= read -r f; do"
            + " [ -f \"$f\" ] && [ ! -L \"$f\" ] || continue;"
            + " sz=$(stat -c '%s' -- \"$f\" 2>/dev/null) || continue;"
            + " [ \"$sz\" -gt 0 ] && [ \"$sz\" -le "
            + PersonAuthBundle.MAX_FILE_BYTES
            + " ] || continue;"
            + " mt=$(stat -c '%.3Y' -- \"$f\" 2>/dev/null"
            + " || stat -c '%Y' -- \"$f\" 2>/dev/null) || continue;"
            + " b64=$(base64 -- \"$f\" 2>/dev/null | tr -d '\\r\\n') || continue;"
            + " printf '%s\\t%s\\t%s\\n' \"$mt\" \"$f\" \"$b64\"; done";
    var cmd = new ArrayList<String>();
    cmd.addAll(
        List.of(
            "incus",
            "exec",
            instance,
            "--user",
            ContainerExec.DEV_UID,
            "--group",
            ContainerExec.DEV_GID,
            "--env",
            "HOME=/home/dev",
            "--",
            "sh",
            "-c",
            script,
            "--"));
    cmd.addAll(ai.singlr.sail.engine.PersonAuthStore.persistedPaths());
    var res = cli.shell().exec(cmd, null, java.time.Duration.ofSeconds(15));
    if (!res.ok() || Strings.isBlank(res.stdout())) {
      return Map.of("files", Map.of());
    }
    return Map.of("files", parseCapturedAuth(res.stdout()));
  }

  private static Map<String, Map<String, Object>> parseCapturedAuth(String stdout) {
    var allowed = ai.singlr.sail.engine.PersonAuthStore.persistedPaths();
    var maxEncoded = ((long) PersonAuthBundle.MAX_FILE_BYTES + 2) / 3 * 4 + 4;
    var out = new LinkedHashMap<String, Map<String, Object>>();
    var totalBytes = 0;
    for (var line : stdout.split("\\R")) {
      if (out.size() >= PersonAuthBundle.MAX_FILES) {
        break;
      }
      var firstTab = line.indexOf('\t');
      var secondTab = firstTab >= 0 ? line.indexOf('\t', firstTab + 1) : -1;
      if (firstTab <= 0 || secondTab <= firstTab + 1) {
        continue;
      }
      var mtimeMs = PersonAuthBundle.parseMtimeMillis(line.substring(0, firstTab).strip());
      var rel = line.substring(firstTab + 1, secondTab).strip();
      var b64 = line.substring(secondTab + 1).strip();
      if (mtimeMs <= 0
          || !PersonAuthBundle.isAllowedRelativePath(rel, allowed)
          || b64.isEmpty()
          || b64.length() > maxEncoded) {
        continue;
      }
      byte[] decoded;
      try {
        decoded = java.util.Base64.getDecoder().decode(b64);
      } catch (IllegalArgumentException badBase64) {
        continue;
      }
      if (decoded.length == 0
          || decoded.length > PersonAuthBundle.MAX_FILE_BYTES
          || totalBytes + decoded.length > PersonAuthBundle.MAX_TOTAL_BYTES) {
        continue;
      }
      totalBytes += decoded.length;
      out.put(rel, Map.of("b64", b64, "mtime", mtimeMs / 1_000L, "mtime_ms", mtimeMs));
    }
    return out;
  }

  private static void deleteTempTree(Path dir) {
    try (var walk = Files.walk(dir)) {
      var paths = walk.sorted(java.util.Comparator.reverseOrder()).toList();
      for (var p : paths) {
        Files.deleteIfExists(p);
      }
    } catch (IOException ignored) {
      var unused = ignored;
    }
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
      if (Strings.isNotBlank(threadId)) {
        throw new IllegalStateException(
            "Workspace " + info.name() + " has no thread ownership label.");
      }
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
