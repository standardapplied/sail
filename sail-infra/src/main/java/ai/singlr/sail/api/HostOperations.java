/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

/**
 * The host lane: what a command running on the control-plane box may do beyond the web API, grouped
 * by role so a caller depends on the facet it uses and nothing else. Only the in-process factory
 * hands one out; the HTTP router sees {@link Operations}, so a host-privileged verb can never leak
 * onto a door.
 */
public interface HostOperations extends Operations, AutoCloseable {

  HostCatalog catalog();

  HostIdentity identity();

  HostPty pty();

  HostSchema schema();

  @Override
  void close();
}
