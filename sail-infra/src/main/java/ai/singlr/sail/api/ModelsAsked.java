/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.ChatItem;
import ai.singlr.sail.engine.ChatWire;
import java.util.HashMap;
import java.util.Map;
import java.util.Optional;

/**
 * The models asked of one chat process and not yet answered, as its log says them: each under the
 * id its request was made as, until the process took it or refused it. The one asked last is the
 * chat's when the process ends having done neither, so the next process starts on what the person
 * was last shown. Guarded by its log's monitor.
 */
final class ModelsAsked {

  private final Map<String, String> waiting = new HashMap<>();
  private String last;

  /** The log was told {@code entry}: a model asked of the process, taken by it, or refused. */
  void heard(Record entry) {
    if (entry instanceof ChatWire.ModelSet set && set.request() != null) {
      waiting.put(set.request(), set.model());
      last = set.request();
    } else if (entry instanceof ChatItem.ModelChanged changed) {
      waiting.values().remove(changed.model());
    } else if (entry instanceof ChatItem.Refused refused) {
      waiting.remove(refused.id());
    }
  }

  /** The process ended: the model asked last, if it neither took nor refused it; none waits now. */
  Optional<String> unanswered() {
    var model = Optional.ofNullable(waiting.get(last));
    waiting.clear();
    return model;
  }
}
