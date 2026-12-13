/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import java.util.List;

/**
 * A group a template build's steps are shown in (V5 rule 21): its name on the wire, and the first
 * step it holds.
 */
public record BuildGroup(String name, int firstStep) {

  /**
   * The groups in a build's order: each runs from its first step to the step before the next
   * group's, the last to the lane's finish.
   */
  public static final List<BuildGroup> ALL =
      List.of(
          new BuildGroup("container_created", ProjectPhase.CONTAINER_LAUNCHED.step()),
          new BuildGroup("tools_installed", ProjectPhase.PACKAGES_INSTALLED.step()),
          new BuildGroup("runtimes_installed", ProjectPhase.RUNTIMES_INSTALLED.step()),
          new BuildGroup("repositories_cloned", ProjectPhase.REPOS_CLONED.step()),
          new BuildGroup("services_set_up", ProjectPhase.SERVICES_PROVISIONED.step()),
          new BuildGroup("agents_installed", ProjectPhase.AGENT_TOOLS_INSTALLED.step()),
          new BuildGroup("ready", ProjectPhase.COMPLETE.step()));
}
