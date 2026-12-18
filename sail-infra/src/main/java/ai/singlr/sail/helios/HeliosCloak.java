/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.helios;

import ai.singlr.sail.store.ThreadStore;
import com.standardapplied.helios.core.cloak.Cloak;
import com.standardapplied.helios.core.cloak.PatternDetector;
import java.util.Map;
import java.util.Optional;
import java.util.function.Consumer;

/**
 * Factory for opt-in reversible PII redaction ({@link Cloak}) at Sail's host model boundary.
 * Resolves the 4-way policy matrix ({@code servers.cloak_default} overridden by {@code
 * threads.cloak_override}) identically to {@link ThreadStore#effectiveCloak}.
 */
public final class HeliosCloak {

  private HeliosCloak() {}

  /** Resolves whether Cloak is active for a thread given company default and thread override. */
  public static boolean isEnabled(boolean companyCloakDefault, Boolean threadCloakOverride) {
    return ThreadStore.effectiveCloak(companyCloakDefault, threadCloakOverride);
  }

  /**
   * Resolves effective Cloak status with fail-safe precedence: explicit thread override wins over
   * routine {@code cloak_mode} ({@code "on"} / {@code "off"} / {@code "inherit"}), which falls back
   * to company default.
   */
  public static boolean isEnabled(
      boolean companyCloakDefault, String routineCloakMode, Boolean threadCloakOverride) {
    return ThreadStore.effectiveCloak(companyCloakDefault, routineCloakMode, threadCloakOverride);
  }

  /** Builds a standard {@link Cloak} when enabled, or empty when disabled. */
  public static Optional<Cloak> forThread(
      boolean companyCloakDefault,
      Boolean threadCloakOverride,
      Consumer<Map<String, Integer>> observer) {
    return forThread(companyCloakDefault, null, threadCloakOverride, observer);
  }

  /** Builds a standard {@link Cloak} when enabled, or empty when disabled. */
  public static Optional<Cloak> forThread(
      boolean companyCloakDefault,
      String routineCloakMode,
      Boolean threadCloakOverride,
      Consumer<Map<String, Integer>> observer) {
    if (!isEnabled(companyCloakDefault, routineCloakMode, threadCloakOverride)) {
      return Optional.empty();
    }
    var builder = Cloak.newBuilder().withDetector(PatternDetector.standard());
    if (observer != null) {
      builder.withObserver(observer);
    }
    return Optional.of(builder.build());
  }

  /** Builds a standard {@link Cloak} when enabled, or empty when disabled. */
  public static Optional<Cloak> forThread(
      boolean companyCloakDefault, Boolean threadCloakOverride) {
    return forThread(companyCloakDefault, null, threadCloakOverride, null);
  }

  /** Builds a standard {@link Cloak} respecting routine {@code cloak_mode} and thread override. */
  public static Optional<Cloak> forThread(
      boolean companyCloakDefault, String routineCloakMode, Boolean threadCloakOverride) {
    return forThread(companyCloakDefault, routineCloakMode, threadCloakOverride, null);
  }
}
