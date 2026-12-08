/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

/**
 * What a call answers, paired with the stream position it is true at, read in the call's own
 * transaction: a read's snapshot, or a command's write transaction after its last write. A
 * command's is then the position its own writes left (the one it found when it wrote nothing),
 * which a position read after the commit is not once another write has passed.
 */
public record Positioned<T>(T value, long seq) {}
