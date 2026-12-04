/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

/**
 * What is said of a session, a terminal's or a chat's, whose drops folder a drop asks for: its
 * person's own to drop into, not theirs or ended, or not read. Not read is never ended: nothing of
 * an open chat is removed on an answer that did not come.
 */
enum DropGate {
  OPEN,
  CLOSED,
  UNREAD
}
