/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.push;

import ai.singlr.sail.config.ApnsConfig;
import ai.singlr.sail.config.YamlUtil;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFilePermission;
import java.security.AlgorithmParameters;
import java.security.GeneralSecurityException;
import java.security.KeyFactory;
import java.security.PrivateKey;
import java.security.Signature;
import java.security.interfaces.ECPrivateKey;
import java.security.spec.ECGenParameterSpec;
import java.security.spec.ECParameterSpec;
import java.security.spec.PKCS8EncodedKeySpec;
import java.time.Duration;
import java.time.Instant;
import java.time.InstantSource;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.Objects;

/**
 * Pure-JDK RFC 7515 ES256 JWT signer for Apple Push Notification service (APNs) token-based
 * authentication. Validates that the loaded EC private key uses NIST P-256 ({@code secp256r1}),
 * signs with {@code SHA256withECDSAinP1363Format} (native 64-byte IEEE P1363 {@code r || s}), and
 * caches each token for {@value #TOKEN_REFRESH_MINUTES} minutes (safely below Apple's 60-minute
 * expiration and above its 20-minute refresh throttle).
 */
public final class ApnsJwtSigner {

  static final long TOKEN_REFRESH_MINUTES = 45L;
  private static final int ES256_SIGNATURE_BYTES = 64;
  private static final Duration TOKEN_LIFETIME = Duration.ofMinutes(TOKEN_REFRESH_MINUTES);
  private static final Base64.Encoder B64_URL = Base64.getUrlEncoder().withoutPadding();
  private static final ECParameterSpec P256_SPEC = loadP256Spec();

  private final String keyId;
  private final String teamId;
  private final ECPrivateKey privateKey;
  private final InstantSource clock;
  private String cachedToken;
  private Instant cachedAt;

  public ApnsJwtSigner(String keyId, String teamId, PrivateKey privateKey, InstantSource clock) {
    ApnsConfig.requireValidAppleId(keyId, "APNs key ID");
    ApnsConfig.requireValidAppleId(teamId, "APNs team ID");
    this.keyId = keyId.strip();
    this.teamId = teamId.strip();
    this.privateKey = requireP256Key(privateKey);
    this.clock = Objects.requireNonNull(clock, "clock");
  }

  /** Loads an Apple {@code .p8} PKCS#8 EC private key PEM file from disk. */
  public static ApnsJwtSigner fromPemFile(
      String keyId, String teamId, Path keyPath, InstantSource clock) throws IOException {
    Objects.requireNonNull(keyPath, "keyPath");
    warnIfOverlyPermissive(keyPath);
    var pem = Files.readString(keyPath, StandardCharsets.UTF_8);
    return new ApnsJwtSigner(keyId, teamId, parsePkcs8Pem(pem), clock);
  }

  /** Parses a NIST P-256 EC private key from standard PKCS#8 PEM text ({@code .p8}). */
  public static ECPrivateKey parsePkcs8Pem(String pem) throws IOException {
    var base64 =
        Objects.requireNonNull(pem, "pem")
            .replace("-----BEGIN PRIVATE KEY-----", "")
            .replace("-----END PRIVATE KEY-----", "")
            .replaceAll("\\s+", "");
    if (base64.isEmpty()) {
      throw new IOException("APNs .p8 key file is empty.");
    }
    try {
      var der = Base64.getDecoder().decode(base64);
      var key = KeyFactory.getInstance("EC").generatePrivate(new PKCS8EncodedKeySpec(der));
      return requireP256Key(key);
    } catch (IllegalArgumentException | GeneralSecurityException e) {
      throw new IOException("Invalid APNs .p8 P-256 EC private key: " + e.getMessage(), e);
    }
  }

  /** Returns a valid cached ES256 provider JWT, minting a fresh one when expired or invalidated. */
  public synchronized String token() {
    var now = clock.instant();
    if (cachedToken != null && cachedAt != null) {
      var age = Duration.between(cachedAt, now);
      if (!age.isNegative() && age.compareTo(TOKEN_LIFETIME) < 0) {
        return cachedToken;
      }
    }
    cachedToken = sign(now);
    cachedAt = now;
    return cachedToken;
  }

  /**
   * Clears the cached token only if it still equals {@code failedToken}, preventing concurrent
   * {@code 403 ExpiredProviderToken} retries from double-refreshing and hitting Apple's provider
   * token update throttle.
   */
  public synchronized void invalidateIfMatches(String failedToken) {
    if (failedToken != null && failedToken.equals(cachedToken)) {
      cachedToken = null;
      cachedAt = null;
    }
  }

  private String sign(Instant issuedAt) {
    var header = new LinkedHashMap<String, Object>();
    header.put("alg", "ES256");
    header.put("kid", keyId);
    var claims = new LinkedHashMap<String, Object>();
    claims.put("iss", teamId);
    claims.put("iat", issuedAt.getEpochSecond());

    var encodedHeader =
        B64_URL.encodeToString(YamlUtil.dumpJson(header).getBytes(StandardCharsets.UTF_8));
    var encodedClaims =
        B64_URL.encodeToString(YamlUtil.dumpJson(claims).getBytes(StandardCharsets.UTF_8));
    var signingInput = encodedHeader + "." + encodedClaims;
    try {
      var sig = Signature.getInstance("SHA256withECDSAinP1363Format");
      sig.initSign(privateKey);
      sig.update(signingInput.getBytes(StandardCharsets.US_ASCII));
      var signatureBytes = sig.sign();
      if (signatureBytes.length != ES256_SIGNATURE_BYTES) {
        throw new IllegalStateException(
            "Unexpected ES256 signature length: " + signatureBytes.length);
      }
      return signingInput + "." + B64_URL.encodeToString(signatureBytes);
    } catch (GeneralSecurityException e) {
      throw new IllegalStateException("Failed to sign APNs ES256 JWT.", e);
    }
  }

  private static ECPrivateKey requireP256Key(PrivateKey key) {
    Objects.requireNonNull(key, "privateKey");
    if (!(key instanceof ECPrivateKey ecKey)) {
      throw new IllegalArgumentException("APNs private key must be an EC private key.");
    }
    var params = ecKey.getParams();
    if (params == null
        || !params.getCurve().equals(P256_SPEC.getCurve())
        || !params.getGenerator().equals(P256_SPEC.getGenerator())
        || !params.getOrder().equals(P256_SPEC.getOrder())
        || params.getCofactor() != P256_SPEC.getCofactor()) {
      throw new IllegalArgumentException(
          "APNs .p8 private key must use the NIST P-256 (secp256r1) curve.");
    }
    return ecKey;
  }

  private static ECParameterSpec loadP256Spec() {
    try {
      var params = AlgorithmParameters.getInstance("EC");
      params.init(new ECGenParameterSpec("secp256r1"));
      return params.getParameterSpec(ECParameterSpec.class);
    } catch (GeneralSecurityException e) {
      throw new ExceptionInInitializerError(e);
    }
  }

  private static void warnIfOverlyPermissive(Path keyPath) {
    try {
      var perms = Files.getPosixFilePermissions(keyPath);
      if (perms.contains(PosixFilePermission.GROUP_READ)
          || perms.contains(PosixFilePermission.OTHERS_READ)) {
        System.err.println(
            "  [apns] WARNING: key file "
                + keyPath
                + " is readable by group/others; recommend chmod 600.");
      }
    } catch (IOException | UnsupportedOperationException ignored) {
      // Non-POSIX filesystem or unreadable metadata; readString below will surface real I/O errors.
    }
  }
}
