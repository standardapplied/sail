/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

/** The database's own lifecycle: its version and migration. */
public interface HostSchema {
  int version();

  Migration initialize();

  record Migration(int before, int after) {}
}
