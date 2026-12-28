/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.capability.CapabilityTypes.Skill;
import ai.singlr.sail.capability.SkillRegistryStore;
import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.harness.Harness;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.TreeMap;
import java.util.concurrent.TimeoutException;

/**
 * Materializes a channel's effective company and personal skills (attached + {@code auto_attach} +
 * built-in skills) into a thread's container using {@link ProjectSkillInstaller}'s stamp pattern
 * when the capability fingerprint changes.
 */
public final class CapabilityMaterializer {

  /** Legacy container MCP config path removed on materialization for pre-Slice-C sandboxes. */
  public static final String MCP_JSON_PATH = ContainerExec.DEV_HOME + "/.sail/mcp.json";

  private static final int SKILL_FILE_MODE = 0644;
  private static final int MAX_CACHED_TARGETS = 1024;

  /** Outcome of container skill materialization. */
  public record Outcome(boolean changed) {}

  /** Pure-data skill bundle for remote runner materialization ({@code turn.prepare}). */
  public record Bundle(String fingerprint, Map<String, String> skillsMd) {}

  private final SkillRegistryStore skills;
  private final Map<String, String> builtInSkills;
  private final Map<String, String> lastFingerprints;

  public CapabilityMaterializer(SkillRegistryStore skills) {
    this(skills, Map.of());
  }

  /**
   * Creates a materializer that also installs {@code builtInSkills} (slug to raw {@code SKILL.md}
   * content) under the company stamp unless overridden by a channel skill of the same slug.
   */
  public CapabilityMaterializer(SkillRegistryStore skills, Map<String, String> builtInSkills) {
    this.skills = Objects.requireNonNull(skills, "skills");
    this.builtInSkills = Map.copyOf(Objects.requireNonNull(builtInSkills, "builtInSkills"));
    this.lastFingerprints = boundedLru();
  }

  /**
   * Renders a pure-data {@link Bundle} of effective skills for remote runner materialization
   * without running any local container commands.
   */
  public Bundle renderBundle(String channelId) {
    return renderBundle(channelId, null, false, Set.of());
  }

  /**
   * Renders a pure-data {@link Bundle} of effective skills (including the acting person's personal
   * skills when {@code personalAllowed}, excluding any {@code excludedBuiltIns}) for remote runner
   * materialization.
   */
  public Bundle renderBundle(
      String channelId, String personId, boolean personalAllowed, Set<String> excludedBuiltIns) {
    var excluded = Objects.requireNonNullElse(excludedBuiltIns, Set.<String>of());
    var effectiveSkills = skills.effectiveForTurn(channelId, personId, personalAllowed);
    var fp = computeFingerprint(effectiveSkills, excluded);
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
    return new Bundle(fp, Map.copyOf(renderedSkills));
  }

  /** Computes a deterministic SHA-256 fingerprint of all effective skills for {@code channelId}. */
  public String fingerprint(String channelId) {
    return computeFingerprint(skills.effectiveForChannel(channelId), Set.of());
  }

  /** Evicts cached fingerprints for {@code container} (e.g. after recreate). */
  public void invalidateContainer(String container) {
    if (container == null) {
      return;
    }
    var prefix = container + ":";
    synchronized (lastFingerprints) {
      lastFingerprints.keySet().removeIf(k -> k.startsWith(prefix));
    }
  }

  /**
   * Materializes effective skills via {@link ProjectSkillInstaller#installAll} using {@link
   * ProjectSkillInstaller#COMPANY_STAMP} (leaving project and {@code spec-board} skills untouched)
   * when the container's materialized capability fingerprint changed or {@code force} is true.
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
    var fp = computeFingerprint(effectiveSkills, excluded);
    var key = container + ":" + harness.yamlName();
    if (!force && fp.equals(lastFingerprints.get(key))) {
      return new Outcome(false);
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
    var rmResult =
        shell.exec(ContainerExec.asDevUser(container, List.of("rm", "-f", MCP_JSON_PATH)));
    if (rmResult != null && rmResult.exitCode() != 0) {
      System.err.println(
          "  [capabilities] Warning: failed to remove legacy "
              + MCP_JSON_PATH
              + " in "
              + container
              + " (exit "
              + rmResult.exitCode()
              + ").");
    }
    lastFingerprints.put(key, fp);
    return new Outcome(true);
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

  private String computeFingerprint(List<Skill> effectiveSkills, Set<String> excludedBuiltIns) {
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

  /** Bounded synchronized LRU map preventing unbounded growth across short-lived sandboxes. */
  public static Map<String, String> boundedLru() {
    return Collections.synchronizedMap(
        new LinkedHashMap<>(64, 0.75f, true) {
          @Override
          protected boolean removeEldestEntry(Map.Entry<String, String> eldest) {
            return size() > MAX_CACHED_TARGETS;
          }
        });
  }
}
