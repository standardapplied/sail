/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.push;

import ai.singlr.sail.store.DeviceStore;
import java.util.Map;
import java.util.Objects;

/** Transport abstraction for delivering APNs push notifications to registered iOS devices. */
@FunctionalInterface
public interface PushSender {

  /** A single APNs notification with its required APNs headers and JSON body. */
  record Message(String pushType, int priority, String collapseId, Map<String, Object> payload) {
    public Message {
      Objects.requireNonNull(pushType, "pushType");
      Objects.requireNonNull(collapseId, "collapseId");
      payload = Map.copyOf(Objects.requireNonNull(payload, "payload"));
    }
  }

  /** Delivery outcome returned to {@link PushNotificationDispatcher}. */
  enum Outcome {
    DELIVERED,
    INVALID_TOKEN,
    FAILED
  }

  /** No-op sender used when APNs is not configured on the host. */
  PushSender NOOP = (device, message) -> Outcome.DELIVERED;

  Outcome send(DeviceStore.Device device, Message message);
}
