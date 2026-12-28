/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

import java.net.InetAddress;
import java.net.UnknownHostException;
import java.util.Objects;

/** Validates outbound connector HTTP(S) URLs and delegates SSRF checks to {@link SsrfGuard}. */
public final class TransportValidator {

  /** Resolves a host name to all IP addresses; injectable so unit tests never touch DNS. */
  @FunctionalInterface
  public interface HostResolver {
    InetAddress[] resolve(String host) throws UnknownHostException;
  }

  private final HostResolver resolver;
  private final boolean allowLocalForTests;

  private TransportValidator(HostResolver resolver, boolean allowLocalForTests) {
    this.resolver = Objects.requireNonNull(resolver, "resolver");
    this.allowLocalForTests = allowLocalForTests;
  }

  /** Strict production validator blocking all private, loopback, and link-local addresses. */
  public static TransportValidator strict() {
    return new TransportValidator(InetAddress::getAllByName, false);
  }

  /** Strict validator backed by a custom {@link HostResolver} for deterministic tests. */
  public static TransportValidator strict(HostResolver resolver) {
    return new TransportValidator(resolver, false);
  }

  /** Local-test validator that explicitly permits loopback addresses. */
  public static TransportValidator forLocalTest(HostResolver resolver) {
    return new TransportValidator(resolver, true);
  }

  /** Validates that {@code url} is an HTTP(S) URL whose resolved host is safe against SSRF. */
  public void validateHttpUrl(String url) {
    TransportSanitizer.requireNoControlChars(url, "transport.url");
    SsrfGuard.validateUrl(url, resolver, allowLocalForTests);
  }

  /**
   * Resolves {@code url}'s host once, validates every returned address against {@link
   * BlockedAddresses}, and returns the pinned safe addresses so callers never suffer DNS-rebinding
   * TOCTOU between validation and connect.
   */
  public InetAddress[] resolveAndValidateHttpUrl(String url) {
    TransportSanitizer.requireNoControlChars(url, "transport.url");
    return SsrfGuard.resolveAndValidate(url, resolver, allowLocalForTests);
  }
}
