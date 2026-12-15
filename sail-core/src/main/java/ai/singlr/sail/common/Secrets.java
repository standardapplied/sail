/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.common;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.security.SecureRandom;
import java.util.HexFormat;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

/**
 * Mints unguessable secrets — the bearer tokens, credentials, and tickets every store hands out.
 * One shared, thread-safe {@link SecureRandom} behind a single idiom (random bytes, hex-encoded,
 * optionally prefixed) so token generation reads identically everywhere instead of each store
 * hand-rolling the same {@code new byte[]} / {@code nextBytes} / {@code formatHex} dance.
 */
public final class Secrets {

  private static final SecureRandom RANDOM = new SecureRandom();
  private static final int DEFAULT_BYTES = 32;

  private Secrets() {}

  /** A {@code <prefix>_<hex>} secret over 32 random bytes — the common bearer-token shape. */
  public static String mint(String prefix) {
    return mint(prefix, DEFAULT_BYTES);
  }

  /** A {@code <prefix>_<hex>} secret over {@code bytes} random bytes. */
  public static String mint(String prefix, int bytes) {
    return prefix + "_" + hex(bytes);
  }

  /**
   * The SHA-256 of {@code secret} in hex: the one form every store keeps a bearer secret in, and
   * the terminal host names a ticket's credential by, so the secret itself is kept nowhere.
   */
  public static String hash(String secret) {
    return hash(secret.getBytes(StandardCharsets.UTF_8));
  }

  /** The SHA-256 of {@code bytes} in lowercase hex. */
  public static String hash(byte[] bytes) {
    try {
      return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
    } catch (NoSuchAlgorithmException e) {
      throw new IllegalStateException("SHA-256 not available", e);
    }
  }

  /** Computes an HMAC-SHA256 tag over {@code data} using {@code key}. */
  public static byte[] hmacSha256(byte[] key, byte[] data) {
    try {
      var mac = Mac.getInstance("HmacSHA256");
      mac.init(new SecretKeySpec(key, "HmacSHA256"));
      return mac.doFinal(data);
    } catch (GeneralSecurityException e) {
      throw new IllegalStateException("HmacSHA256 not available", e);
    }
  }

  /** Hex of {@code bytes} random bytes, unprefixed — for values that carry their own framing. */
  public static String hex(int bytes) {
    var value = new byte[bytes];
    RANDOM.nextBytes(value);
    return HexFormat.of().formatHex(value);
  }
}
