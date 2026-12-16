/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import java.util.Objects;

/**
 * Runtime selection and governance primitives for Sail's dual-runtime proactive Main-Loop.
 * Switching an agent between Helios Native and a Subscription Harness is a single {@link
 * RuntimeKind} config field.
 */
public enum RuntimeKind {
  HELIOS("helios"),
  HARNESS("harness");

  private final String wire;

  RuntimeKind(String wire) {
    this.wire = wire;
  }

  public String wire() {
    return wire;
  }

  /** Outbound approval policy enforced deterministically on the Sail host. */
  public enum ApprovalPolicy {
    AUTO,
    ASK_BLUEPRINT,
    ASK_OUTBOUND,
    ASK_ALL
  }

  /** Agent-level Cloak (reversible PII redaction) setting. */
  public enum CloakMode {
    INHERIT,
    ON,
    OFF
  }

  /** Company-wide defaults for Cloak and RL trace eligibility (fail-closed by default). */
  public record CompanyPolicy(boolean cloakDefault, boolean rlOptIn) {
    public static CompanyPolicy defaults() {
      return new CompanyPolicy(false, false);
    }
  }

  /** Unified Company Agent definition shared across both Helios Native and Subscription Harness. */
  public record AgentProfile(
      String id,
      String slug,
      String name,
      String ownerId,
      RuntimeKind runtimeKind,
      String modelOrHarness,
      ApprovalPolicy approvalPolicy,
      CloakMode cloakMode,
      String instructionsMd) {

    public AgentProfile {
      Objects.requireNonNull(id, "id");
      Objects.requireNonNull(slug, "slug");
      Objects.requireNonNull(name, "name");
      Objects.requireNonNull(ownerId, "ownerId");
      Objects.requireNonNull(runtimeKind, "runtimeKind");
      Objects.requireNonNull(modelOrHarness, "modelOrHarness");
      Objects.requireNonNull(approvalPolicy, "approvalPolicy");
      Objects.requireNonNull(cloakMode, "cloakMode");
      instructionsMd = instructionsMd == null ? "" : instructionsMd;
    }

    public AgentProfile withRuntime(RuntimeKind nextKind, String nextModelOrHarness) {
      return new AgentProfile(
          id,
          slug,
          name,
          ownerId,
          nextKind,
          nextModelOrHarness,
          approvalPolicy,
          cloakMode,
          instructionsMd);
    }

    public AgentProfile withCloakMode(CloakMode nextCloakMode) {
      return new AgentProfile(
          id,
          slug,
          name,
          ownerId,
          runtimeKind,
          modelOrHarness,
          approvalPolicy,
          nextCloakMode,
          instructionsMd);
    }
  }
}
