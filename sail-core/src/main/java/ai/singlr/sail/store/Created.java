/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

/**
 * The result of an idempotent create or add: {@code value} is the stored object, {@code created} is
 * {@code true} when this call wrote it rather than replaying an existing one, and {@code seq} is
 * the stream position the call left, read in its own transaction.
 */
public record Created<T>(T value, boolean created, long seq) {}
