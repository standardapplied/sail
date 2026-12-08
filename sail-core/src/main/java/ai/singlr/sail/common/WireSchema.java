/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.common;

/** The wire contract's schema version, carried as {@link #FIELD} on every HTTP and stream body. */
public final class WireSchema {

  public static final String FIELD = "schema_version";
  public static final int VERSION = 1;

  private WireSchema() {}
}
