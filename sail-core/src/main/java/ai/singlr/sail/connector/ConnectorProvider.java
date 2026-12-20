/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorSummary;
import ai.singlr.sail.connector.ConnectorTypes.ToolEffect;
import ai.singlr.sail.connector.ConnectorTypes.ToolSpec;
import java.util.List;
import java.util.Map;

/**
 * Host-side provider SPI plugged into {@link ConnectorRouter}. Credentials are decrypted strictly
 * on the Sail host immediately before {@link #execute} and never leave the host process.
 */
public interface ConnectorProvider {

  /** Provider kind handled by this implementation. */
  ConnectorProviderKind kind();

  /** Tools exposed for {@code connector}. */
  List<ToolSpec> tools(ConnectorSummary connector);

  /**
   * Validates {@code toolName} and {@code args} (failing closed on malformed or disallowed inputs
   * before Inbox gating) and classifies whether the call is read-only or has external side effects.
   */
  ToolEffect classifyEffect(ConnectorSummary connector, String toolName, Map<String, Object> args);

  /** Executes {@code toolName} strictly on the host and returns a JSON-ready map. */
  Map<String, Object> execute(
      ConnectorRecord connector,
      Map<String, String> credentials,
      String toolName,
      Map<String, Object> args);
}
