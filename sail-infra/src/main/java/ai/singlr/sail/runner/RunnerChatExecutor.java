/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.runner;

import java.util.Map;
import java.util.function.Consumer;

/**
 * Worker-side chat/turn execution contract behind {@link RunnerWorker}, handling both {@code
 * turn.*} ({@link HybridChatOfThread}) and {@code chat.*} RPC methods.
 */
public interface RunnerChatExecutor extends AutoCloseable {

  /** Sets the sink receiving streaming {@code turn.event} notifications from active sessions. */
  void setEventSink(Consumer<Map<String, Object>> eventSink);

  Map<String, Object> open(Map<String, Object> params) throws Exception;

  Map<String, Object> say(Map<String, Object> params) throws Exception;

  Map<String, Object> answer(Map<String, Object> params) throws Exception;

  Map<String, Object> stop(Map<String, Object> params) throws Exception;

  Map<String, Object> finish(Map<String, Object> params) throws Exception;

  Map<String, Object> items(Map<String, Object> params) throws Exception;

  Map<String, Object> sent(Map<String, Object> params) throws Exception;

  Map<String, Object> idle(Map<String, Object> params) throws Exception;

  @Override
  void close();
}
