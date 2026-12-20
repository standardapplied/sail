/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorProviderKind;
import ai.singlr.sail.connector.ConnectorTypes.ConnectorScope;
import java.security.SecureRandom;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.Base64;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Predicate;

/**
 * Bounded, per-actor capped, single-use, 10-minute TTL store of in-flight OAuth 2.0 PKCE
 * authorization states with 256-bit CSRF browser-nonce binding and native-callback handoff support.
 */
public final class PendingOAuthStore {

  static final int MAX_PENDING = 1024;
  static final int MAX_PER_ACTOR = 16;
  static final Duration TTL = Duration.ofMinutes(10);
  private static final SecureRandom RANDOM = new SecureRandom();

  /**
   * Snapshot of an in-flight OAuth PKCE flow waiting for provider callback or native completion.
   */
  public record PendingAuth(
      String state,
      String browserNonce,
      boolean nativeCallback,
      ConnectorProviderKind provider,
      ConnectorScope scope,
      String channelId,
      String personId,
      String actorId,
      String connectorId,
      String slug,
      String name,
      List<String> scopes,
      String codeVerifier,
      String redirectUri,
      Instant expiresAt) {}

  private final ConcurrentHashMap<String, PendingAuth> entries = new ConcurrentHashMap<>();
  private final InstantSource clock;
  private final int maxPending;
  private final int maxPerActor;

  public PendingOAuthStore(InstantSource clock) {
    this(clock, MAX_PENDING, MAX_PER_ACTOR);
  }

  PendingOAuthStore(InstantSource clock, int maxPending, int maxPerActor) {
    this.clock = Objects.requireNonNull(clock, "clock");
    this.maxPending = maxPending;
    this.maxPerActor = maxPerActor;
  }

  /** Atomically creates and registers a fresh single-use PKCE state bound to the caller's scope. */
  public synchronized PendingAuth start(
      boolean nativeCallback,
      ConnectorProviderKind provider,
      ConnectorScope scope,
      String channelId,
      String personId,
      String actorId,
      String connectorId,
      String slug,
      String name,
      List<String> scopes,
      String codeVerifier,
      String redirectUri) {
    var now = clock.instant();
    entries.entrySet().removeIf(entry -> !entry.getValue().expiresAt().isAfter(now));
    var actorCount =
        entries.values().stream().filter(each -> each.actorId().equals(actorId)).count();
    if (entries.size() >= maxPending || actorCount >= maxPerActor) {
      throw new ApiException(
          ErrorCode.RATE_LIMITED, "Too many pending OAuth sign-in flows; try again shortly.");
    }
    var state = mintToken();
    var nonce = mintToken();
    var pending =
        new PendingAuth(
            state,
            nonce,
            nativeCallback,
            provider,
            scope,
            channelId,
            personId,
            actorId,
            connectorId,
            slug,
            name,
            List.copyOf(scopes),
            codeVerifier,
            redirectUri,
            now.plus(TTL));
    entries.put(state, pending);
    return pending;
  }

  /**
   * Peeks an unexpired native-callback flow without consuming it so the browser callback can hand
   * {@code state} and {@code code} off to the native app for authenticated completion.
   */
  public Optional<PendingAuth> peekNative(String state) {
    if (Strings.isBlank(state)) {
      return Optional.empty();
    }
    var found = entries.get(state.trim());
    if (found == null || !found.nativeCallback() || !found.expiresAt().isAfter(clock.instant())) {
      return Optional.empty();
    }
    return Optional.of(found);
  }

  /** Result of attempting to verify and consume a browser OAuth flow. */
  public record BrowserConsume(Status status, PendingAuth auth, boolean secureOrigin) {
    public enum Status {
      MISSING,
      NONCE_MISMATCH,
      CONSUMED
    }
  }

  /**
   * Atomically verifies the browser CSRF nonce before consuming a browser flow so a leaked {@code
   * state} without the matching cookie cannot burn the initiator's pending session. Refuses
   * native-callback flows.
   */
  public synchronized BrowserConsume consumeBrowser(String state, Predicate<String> nonceMatches) {
    if (Strings.isBlank(state)) {
      return new BrowserConsume(BrowserConsume.Status.MISSING, null, false);
    }
    var key = state.trim();
    var found = entries.get(key);
    if (found == null || found.nativeCallback()) {
      return new BrowserConsume(BrowserConsume.Status.MISSING, null, false);
    }
    if (!found.expiresAt().isAfter(clock.instant())) {
      entries.remove(key);
      return new BrowserConsume(BrowserConsume.Status.MISSING, null, false);
    }
    var secure = found.redirectUri().startsWith("https://");
    if (!nonceMatches.test(found.browserNonce())) {
      return new BrowserConsume(BrowserConsume.Status.NONCE_MISMATCH, null, secure);
    }
    entries.remove(key);
    return new BrowserConsume(BrowserConsume.Status.CONSUMED, found, secure);
  }

  /**
   * Atomically verifies and consumes a native-callback flow strictly for the authenticated
   * initiator who created it, preventing cross-user OAuth account-linking CSRF.
   */
  public synchronized Optional<PendingAuth> consumeForActor(
      String state, String actorId, boolean personal, String personId) {
    if (Strings.isBlank(state)) {
      return Optional.empty();
    }
    var key = state.trim();
    var found = entries.get(key);
    if (found == null
        || !found.nativeCallback()
        || !found.expiresAt().isAfter(clock.instant())
        || !Objects.equals(found.actorId(), actorId)) {
      return Optional.empty();
    }
    if (personal) {
      if (found.scope() != ConnectorScope.PERSON || !Objects.equals(found.personId(), personId)) {
        return Optional.empty();
      }
    } else if (found.scope() == ConnectorScope.PERSON) {
      return Optional.empty();
    }
    entries.remove(key);
    return Optional.of(found);
  }

  private static String mintToken() {
    var bytes = new byte[32];
    RANDOM.nextBytes(bytes);
    return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes);
  }
}
