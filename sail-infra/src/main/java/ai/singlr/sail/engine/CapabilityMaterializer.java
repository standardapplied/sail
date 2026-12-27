/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.capability.CapabilityTypes.EffectiveIntegration;
import ai.singlr.sail.capability.CapabilityTypes.IntegrationKind;
import ai.singlr.sail.capability.CapabilityTypes.Skill;
import ai.singlr.sail.capability.IntegrationStore;
import ai.singlr.sail.capability.SkillRegistryStore;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.harness.Harness;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.TreeMap;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeoutException;

/**
 * Materializes a channel's effective company skills (attached + {@code auto_attach}) into a
 * thread's container using {@link ProjectSkillInstaller}'s stamp pattern and pushes {@code
 * /home/dev/.sail/mcp.json} ({@code 0600}) when the channel's capability fingerprint changes.
 */
public final class CapabilityMaterializer {

  public static final String MCP_JSON_PATH = ContainerExec.DEV_HOME + "/.sail/mcp.json";
  private static final int SKILL_FILE_MODE = 0644;
  private static final int MAX_CACHED_TARGETS = 1024;

  /** Outcome of container materialization: whether any capability changed, and whether MCP did. */
  public record Outcome(boolean changed, boolean mcpChanged) {}

  /** Pure-data capability bundle for remote runner materialization ({@code turn.prepare}). */
  public record Bundle(
      String fingerprint, String mcpFingerprint, Map<String, String> skillsMd, String mcpJson) {}

  private final SkillRegistryStore skills;
  private final IntegrationStore integrations;
  private final Map<String, String> builtInSkills;
  private final Map<String, String> lastFingerprints;
  private final Map<String, String> lastMcpFingerprints;
  private final Set<String> containersWithMcp = ConcurrentHashMap.newKeySet();

  public CapabilityMaterializer(SkillRegistryStore skills, IntegrationStore integrations) {
    this(skills, integrations, Map.of());
  }

  /**
   * Creates a materializer that also installs {@code builtInSkills} (slug to raw {@code SKILL.md}
   * content) under the company stamp unless overridden by a channel skill of the same slug.
   */
  public CapabilityMaterializer(
      SkillRegistryStore skills, IntegrationStore integrations, Map<String, String> builtInSkills) {
    this.skills = Objects.requireNonNull(skills, "skills");
    this.integrations = Objects.requireNonNull(integrations, "integrations");
    this.builtInSkills = Map.copyOf(Objects.requireNonNull(builtInSkills, "builtInSkills"));
    this.lastFingerprints = boundedLru();
    this.lastMcpFingerprints = boundedLru();
  }

  /**
   * Renders a pure-data {@link Bundle} of effective skills and optional {@code mcp.json} for remote
   * runner materialization without running any local container commands.
   */
  public Bundle renderBundle(String channelId) {
    return renderBundle(channelId, null, false, Set.of());
  }

  /**
   * Renders a pure-data {@link Bundle} of effective skills (including the acting person's personal
   * skills when {@code personalAllowed}, excluding any {@code excludedBuiltIns}) and optional
   * {@code mcp.json} for remote runner materialization.
   */
  public Bundle renderBundle(
      String channelId, String personId, boolean personalAllowed, Set<String> excludedBuiltIns) {
    var excluded = Objects.requireNonNullElse(excludedBuiltIns, Set.<String>of());
    var effectiveSkills = skills.effectiveForTurn(channelId, personId, personalAllowed);
    var effectiveIntegrations = integrations.effectiveForChannel(channelId);
    var fp = computeFingerprint(effectiveSkills, effectiveIntegrations, excluded);
    var mcpFp = computeMcpFingerprint(effectiveIntegrations);
    var renderedSkills = new LinkedHashMap<String, String>();
    for (var skill : effectiveSkills) {
      renderedSkills.put(skill.slug(), renderSkillMd(skill));
    }
    var activeBuiltIns = new TreeMap<>(builtInSkills);
    activeBuiltIns.keySet().removeAll(excluded);
    for (var builtIn : activeBuiltIns.entrySet()) {
      renderedSkills.putIfAbsent(
          builtIn.getKey(), renderBuiltInSkillMd(builtIn.getKey(), builtIn.getValue()));
    }
    var mcpJson = effectiveIntegrations.isEmpty() ? null : renderMcpJson(effectiveIntegrations);
    return new Bundle(fp, mcpFp, Map.copyOf(renderedSkills), mcpJson);
  }

  /**
   * Computes a deterministic SHA-256 fingerprint of all effective skills and enabled integrations
   * for {@code channelId}.
   */
  public String fingerprint(String channelId) {
    return computeFingerprint(
        skills.effectiveForChannel(channelId),
        integrations.effectiveForChannel(channelId),
        Set.of());
  }

  /** Returns whether {@code container} currently has a materialized {@code mcp.json} file. */
  public boolean hasMcpConfig(String container) {
    return container != null && containersWithMcp.contains(container);
  }

  /**
   * Returns {@value #MCP_JSON_PATH} when {@code container} has a materialized config, else null.
   */
  public String mcpConfigPath(String container) {
    return hasMcpConfig(container) ? MCP_JSON_PATH : null;
  }

  /** Evicts cached fingerprints and MCP state for {@code container} (e.g. after recreate). */
  public void invalidateContainer(String container) {
    if (container == null) {
      return;
    }
    var prefix = container + ":";
    synchronized (lastFingerprints) {
      lastFingerprints.keySet().removeIf(k -> k.startsWith(prefix));
    }
    synchronized (lastMcpFingerprints) {
      lastMcpFingerprints.keySet().removeIf(k -> k.startsWith(prefix));
    }
    containersWithMcp.remove(container);
  }

  /**
   * Materializes effective skills via {@link ProjectSkillInstaller#installAll} using {@link
   * ProjectSkillInstaller#COMPANY_STAMP} (leaving project and {@code spec-board} skills untouched)
   * and pushes (or removes when empty) {@value #MCP_JSON_PATH} ({@code 0600}) inside {@code
   * container} when the container's materialized capability fingerprint changed or {@code force} is
   * true.
   */
  public Outcome materializeContainer(
      ShellExec shell, String container, Harness harness, String channelId, boolean force)
      throws IOException, InterruptedException, TimeoutException {
    return materializeContainer(shell, container, harness, channelId, null, false, force, Set.of());
  }

  public Outcome materializeContainer(
      ShellExec shell,
      String container,
      Harness harness,
      String channelId,
      String personId,
      boolean personalAllowed,
      boolean force,
      Set<String> excludedBuiltIns)
      throws IOException, InterruptedException, TimeoutException {
    var excluded = Objects.requireNonNullElse(excludedBuiltIns, Set.<String>of());
    var effectiveSkills = skills.effectiveForTurn(channelId, personId, personalAllowed);
    var effectiveIntegrations = integrations.effectiveForChannel(channelId);
    var fp = computeFingerprint(effectiveSkills, effectiveIntegrations, excluded);
    var mcpFp = computeMcpFingerprint(effectiveIntegrations);
    var key = container + ":" + harness.yamlName();
    if (!force && fp.equals(lastFingerprints.get(key))) {
      return new Outcome(false, false);
    }
    var byName = new LinkedHashMap<String, byte[]>();
    var stageSkills = new ArrayList<StageSkill>(effectiveSkills.size() + builtInSkills.size());
    for (var skill : effectiveSkills) {
      var rendered = renderSkillMd(skill);
      addSkill(byName, stageSkills, skill.slug(), rendered);
    }
    var activeBuiltIns = new TreeMap<>(builtInSkills);
    activeBuiltIns.keySet().removeAll(excluded);
    for (var builtIn : activeBuiltIns.entrySet()) {
      if (!byName.containsKey(builtIn.getKey())) {
        addSkill(
            byName,
            stageSkills,
            builtIn.getKey(),
            renderBuiltInSkillMd(builtIn.getKey(), builtIn.getValue()));
      }
    }
    ProjectSkillInstaller.installAll(
        shell,
        container,
        ProjectSkillInstaller.skillsDirOf(harness),
        stageSkills,
        (skill, file) -> new ByteArrayInputStream(byName.get(skill.name())),
        ProjectSkillInstaller.COMPANY_STAMP);
    var previousMcpFp = lastMcpFingerprints.get(key);
    var mcpChanged = force || !mcpFp.equals(previousMcpFp);
    if (effectiveIntegrations.isEmpty()) {
      containersWithMcp.remove(container);
      shell.exec(ContainerExec.asDevUser(container, List.of("rm", "-f", MCP_JSON_PATH)));
    } else if (mcpChanged) {
      pushContainerMcpJson(shell, container, effectiveIntegrations);
      containersWithMcp.add(container);
    }
    lastFingerprints.put(key, fp);
    lastMcpFingerprints.put(key, mcpFp);
    return new Outcome(true, previousMcpFp != null && !mcpFp.equals(previousMcpFp));
  }

  /** Builds the JSON text for {@code mcp.json} from {@code effectiveIntegrations}. */
  public static String renderMcpJson(List<EffectiveIntegration> effectiveIntegrations) {
    var servers = new LinkedHashMap<String, Object>();
    for (var entry : effectiveIntegrations) {
      var integration = entry.integration();
      var server = new LinkedHashMap<String, Object>();
      if (integration.kind() == IntegrationKind.MCP_STDIO) {
        server.put("command", integration.transport().get("command"));
        if (integration.transport().containsKey("args")) {
          server.put("args", integration.transport().get("args"));
        }
        var env = mergeMaps(integration.transport().get("env"), entry.decryptedSecrets());
        if (!env.isEmpty()) {
          server.put("env", env);
        }
      } else {
        server.put("type", "http");
        server.put("url", integration.transport().get("url"));
        var headers = mergeMaps(integration.transport().get("headers"), entry.decryptedSecrets());
        if (!headers.isEmpty()) {
          server.put("headers", headers);
        }
      }
      servers.put(integration.slug(), server);
    }
    var root = new LinkedHashMap<String, Object>();
    root.put("mcpServers", servers);
    return YamlUtil.dumpJson(root);
  }

  static String renderSkillMd(Skill skill) {
    return SkillRegistryStore.renderSkillMd(
        skill.slug(), skill.name(), skill.description(), skill.contentMd());
  }

  private static String renderBuiltInSkillMd(String slug, String content) {
    if (content.startsWith("---\n") || content.startsWith("---\r\n")) {
      return content;
    }
    return SkillRegistryStore.renderSkillMd(
        slug,
        slug,
        "Interact with Sail channels, threads, tasks, Inbox, and child agents via "
            + OperatorCommand.client("company")
            + ".",
        content);
  }

  private static void pushContainerMcpJson(
      ShellExec shell, String container, List<EffectiveIntegration> effective)
      throws IOException, InterruptedException, TimeoutException {
    var targetDir = ContainerExec.DEV_HOME + "/.sail";
    var mkdir = shell.exec(ContainerExec.asDevUser(container, List.of("mkdir", "-p", targetDir)));
    if (!mkdir.ok()) {
      throw new IOException(
          "Failed to create " + targetDir + " in " + container + ": " + mkdir.stderr());
    }
    var staged = Files.createTempFile("sail-mcp-", ".tmp");
    try {
      Files.writeString(staged, renderMcpJson(effective), StandardCharsets.UTF_8);
      ContainerFilePush.push(
          shell,
          container,
          MCP_JSON_PATH,
          staged,
          List.of(
              "--uid", ContainerExec.DEV_UID, "--gid", ContainerExec.DEV_GID, "--mode", "0600"));
    } finally {
      Files.deleteIfExists(staged);
    }
  }

  private String computeFingerprint(
      List<Skill> effectiveSkills,
      List<EffectiveIntegration> effectiveIntegrations,
      Set<String> excludedBuiltIns) {
    var sb = new StringBuilder();
    for (var s : effectiveSkills) {
      sb.append("S:").append(s.slug()).append(':').append(s.contentSha256()).append('\n');
    }
    var activeBuiltIns = new TreeMap<>(builtInSkills);
    activeBuiltIns.keySet().removeAll(excludedBuiltIns);
    for (var builtIn : activeBuiltIns.entrySet()) {
      sb.append("B:")
          .append(builtIn.getKey())
          .append(':')
          .append(Secrets.hash(builtIn.getValue()))
          .append('\n');
    }
    sb.append(computeMcpFingerprint(effectiveIntegrations));
    return Secrets.hash(sb.toString());
  }

  private static void addSkill(
      Map<String, byte[]> byName, List<StageSkill> stageSkills, String slug, String content) {
    var bytes = content.getBytes(StandardCharsets.UTF_8);
    byName.put(slug, bytes);
    var file =
        new StageSkill.File(
            StageSkill.MANIFEST, Secrets.hash(content), bytes.length, SKILL_FILE_MODE);
    stageSkills.add(StageSkill.of(slug, content, List.of(file)));
  }

  private static String computeMcpFingerprint(List<EffectiveIntegration> effectiveIntegrations) {
    var sb = new StringBuilder();
    for (var entry : effectiveIntegrations) {
      var i = entry.integration();
      sb.append("I:")
          .append(i.slug())
          .append(':')
          .append(i.kind().wire())
          .append(':')
          .append(YamlUtil.dumpJson(new LinkedHashMap<>(i.transport())))
          .append(':')
          .append(
              Secrets.hash(
                  YamlUtil.dumpJson(new LinkedHashMap<>(new TreeMap<>(entry.decryptedSecrets())))))
          .append(':')
          .append(new TreeMap<>(entry.effectivePolicies()))
          .append('\n');
    }
    return Secrets.hash(sb.toString());
  }

  private static Map<String, String> mergeMaps(Object baseObj, Map<String, String> secrets) {
    var merged = new LinkedHashMap<String, String>();
    if (baseObj instanceof Map<?, ?> base) {
      base.forEach((k, v) -> merged.put(String.valueOf(k), String.valueOf(v)));
    }
    merged.putAll(Objects.requireNonNullElse(secrets, Map.of()));
    return merged;
  }

  public static Map<String, String> boundedLru() {
    return Collections.synchronizedMap(
        new LinkedHashMap<String, String>(64, 0.75f, true) {
          @Override
          protected boolean removeEldestEntry(Map.Entry<String, String> eldest) {
            return size() > MAX_CACHED_TARGETS;
          }
        });
  }
}
