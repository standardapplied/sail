/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

/** Raised when a member asks for something of a channel they see that is not theirs to do. */
public final class MessagingRefusedException extends RuntimeException {

  public MessagingRefusedException(String message) {
    super(message);
  }
}
