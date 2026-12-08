/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

/**
 * The result of an idempotent create or add: {@code value} is the stored object, and {@code
 * created} is {@code true} when this call wrote it rather than replaying an existing one.
 */
public record Created<T>(T value, boolean created) {}
