/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.commands;

import static org.junit.jupiter.api.Assertions.assertEquals;

import ai.singlr.sail.commands.InitPlan.Step;
import java.util.List;
import org.junit.jupiter.api.Test;

class InitPlanTest {

  @Test
  void freshBoxProvisionsInstallsSystemApiThenSetsSshIdentity() {
    assertEquals(
        List.of(Step.PROVISION, Step.INSTALL_API_SYSTEM, Step.SSH_IDENTITY, Step.ENROL_OPERATOR),
        InitPlan.plan(false));
  }

  @Test
  void anAlreadyProvisionedBoxSkipsProvisioning() {
    assertEquals(
        List.of(Step.INSTALL_API_SYSTEM, Step.SSH_IDENTITY, Step.ENROL_OPERATOR),
        InitPlan.plan(true));
  }

  @Test
  void theApiIsOnlyEverTheSystemService() {
    assertEquals(
        List.of(Step.PROVISION, Step.INSTALL_API_SYSTEM, Step.SSH_IDENTITY, Step.ENROL_OPERATOR),
        List.of(Step.values()));
  }
}
