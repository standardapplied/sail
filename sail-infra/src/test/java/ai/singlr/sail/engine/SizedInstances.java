/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.config.ProjectDefinition;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;

/**
 * This box's Incus as a change of size reads it: the instances it lists, each answering for itself
 * by its name with its limits and its root disk quota, and every write answered done unless a test
 * scripts it otherwise.
 */
public final class SizedInstances {
  private final ScriptedShellExecutor incus =
      new ScriptedShellExecutor(new ShellExec.Result(0, "", ""));
  private final List<String> entries = new ArrayList<>();

  public SizedInstances() {
    incus.onOk("incus list --format json", "[]");
  }

  public SizedInstances template(
      String project, ProjectDefinition built, String cpu, String memory, String disk) {
    return listed(
        project + BoxInstances.TEMPLATE_SUFFIX,
        "Stopped",
        "\"user.sail.template.of\":\""
            + project
            + "\",\"user.sail.template.current\":\"v1\",\"user.sail.template.inputs\":\""
            + ProjectProvisioner.inputs(built, Optional.empty())
            + "\"",
        cpu,
        memory,
        disk);
  }

  public SizedInstances workspace(
      String project, String name, String status, String cpu, String memory, String disk) {
    return listed(
        project + "-" + name,
        status,
        "\"user.sail.project\":\"" + project + "\",\"user.sail.workspace\":\"" + name + "\"",
        cpu,
        memory,
        disk);
  }

  public SizedInstances own(String project, String status, String cpu, String memory, String disk) {
    return listed(project, status, "\"user.sail.project\":\"" + project + "\"", cpu, memory, disk);
  }

  public SizedInstances listed(
      String name, String status, String keys, String cpu, String memory, String disk) {
    return listed(name, "container", status, keys, cpu, memory, disk);
  }

  public SizedInstances listed(
      String name,
      String type,
      String status,
      String keys,
      String cpu,
      String memory,
      String disk) {
    var config = new ArrayList<String>();
    if (!keys.isEmpty()) {
      config.add(keys);
    }
    if (cpu != null) {
      config.add("\"limits.cpu\":\"" + cpu + "\"");
    }
    if (memory != null) {
      config.add("\"limits.memory\":\"" + memory + "\"");
    }
    var entry =
        "{\"name\":\""
            + name
            + "\",\"type\":\""
            + type
            + "\",\"status\":\""
            + status
            + "\",\"config\":{"
            + String.join(",", config)
            + "}}";
    entries.add(entry);
    incus.onOk("incus list ^" + name + "$", "[" + entry + "]");
    incus.onOk("incus config device get " + name + " root size", disk);
    incus.on(
        "incus list --format json",
        new ShellExec.Result(0, "[" + String.join(",", entries) + "]", ""));
    return this;
  }

  public ScriptedShellExecutor incus() {
    return incus;
  }

  ProjectResourceReconciler reconciler() {
    return new ProjectResourceReconciler(incus, incus, System::nanoTime);
  }

  /** What Incus was asked to change, in order. */
  public List<String> writes() {
    return incus.invocations().stream()
        .filter(command -> !command.startsWith("incus list "))
        .filter(command -> !command.startsWith("incus config device get "))
        .toList();
  }
}
