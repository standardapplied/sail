/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

/** A read result paired with the stream position at which its snapshot was taken. */
public record Positioned<T>(T value, long seq) {}
