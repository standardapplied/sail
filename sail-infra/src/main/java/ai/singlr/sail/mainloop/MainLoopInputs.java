/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.mainloop;

import ai.singlr.sail.connector.OAuthTokenClient;
import ai.singlr.sail.engine.DocumentBackend;
import ai.singlr.sail.engine.ShellExec;
import ai.singlr.sail.helios.HeliosWakeExecutor;
import ai.singlr.sail.routine.RoutineStore;
import ai.singlr.sail.store.Sqlite;
import ai.singlr.sail.store.StreamLog;
import ai.singlr.sail.store.WakeStore;
import java.nio.file.Path;
import java.time.InstantSource;
import java.util.function.BiConsumer;
import java.util.function.Predicate;

/** Input dependencies required to open {@link MainLoopOnTheBox}. */
public record MainLoopInputs(
    Sqlite db,
    StreamLog streamLog,
    RoutineStore routines,
    WakeStore wakes,
    InstantSource clock,
    ShellExec shell,
    Path locksDir,
    Path companySocketsDir,
    Path tracesDir,
    BiConsumer<String, String> wakeSpawnedChild,
    Predicate<String> isRemoteThread,
    OAuthTokenClient oauthClient,
    DocumentBackend documents,
    HeliosWakeExecutor.WordsStreamFactory wordsStreamFactory) {}
