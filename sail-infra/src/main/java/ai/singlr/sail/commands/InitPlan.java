/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import java.util.ArrayList;
import java.util.List;

/**
 * The ordered steps that bring a box fully online, decided without I/O so the sequencing across
 * heterogeneous box states is unit-tested. A box already provisioned skips provisioning; sail-api
 * is always installed as the system service, whoever invoked {@code sudo}; then the box sets up its
 * SSH identity and enrols its operator.
 */
final class InitPlan {

  enum Step {
    PROVISION,
    INSTALL_API_SYSTEM,
    SSH_IDENTITY,
    ENROL_OPERATOR
  }

  private InitPlan() {}

  static List<Step> plan(boolean provisioned) {
    var steps = new ArrayList<Step>();
    if (!provisioned) {
      steps.add(Step.PROVISION);
    }
    steps.add(Step.INSTALL_API_SYSTEM);
    steps.add(Step.SSH_IDENTITY);
    steps.add(Step.ENROL_OPERATOR);
    return List.copyOf(steps);
  }
}
