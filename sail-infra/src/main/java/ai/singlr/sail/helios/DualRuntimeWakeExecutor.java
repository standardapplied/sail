/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.helios;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.mainloop.WakeExecutor;
import java.util.Locale;
import java.util.Objects;

/**
 * Dual-runtime {@link WakeExecutor} router selecting between Sail's in-process Helios Native
 * runtime ({@code runtime_kind = "helios"}) and subscription CLI harnesses ({@code runtime_kind =
 * "harness"}, the default). Both runtimes share the identical Wake Queue, scoped {@code
 * SailCompanySocket}, Inbox approvals, and {@code ColdTraceStore}.
 */
public final class DualRuntimeWakeExecutor implements WakeExecutor {

  /** Canonical payload value selecting the in-process Helios Native runtime. */
  public static final String RUNTIME_HELIOS = "helios";

  /** Canonical payload value selecting a subscription CLI harness runtime. */
  public static final String RUNTIME_HARNESS = "harness";

  private final WakeExecutor harnessExecutor;
  private final WakeExecutor heliosExecutor;

  public DualRuntimeWakeExecutor(WakeExecutor harnessExecutor, WakeExecutor heliosExecutor) {
    this.harnessExecutor = Objects.requireNonNull(harnessExecutor, "harnessExecutor");
    this.heliosExecutor = Objects.requireNonNull(heliosExecutor, "heliosExecutor");
  }

  @Override
  public WakeOutcome execute(WakeContext context) {
    Objects.requireNonNull(context, "context");
    if (isHeliosRuntime(context)) {
      return heliosExecutor.execute(context);
    }
    return harnessExecutor.execute(context);
  }

  /** Returns {@code true} when {@code context} targets the Helios Native runtime. */
  public static boolean isHeliosRuntime(WakeContext context) {
    var raw = context.payload().get("runtime_kind");
    if (raw instanceof String kind && !Strings.isBlank(kind)) {
      return RUNTIME_HELIOS.equals(kind.trim().toLowerCase(Locale.ROOT));
    }
    return false;
  }
}
