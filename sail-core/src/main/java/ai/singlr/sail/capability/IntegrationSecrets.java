/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

import ai.singlr.sail.common.Secrets;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.config.YamlUtil;
import ai.singlr.sail.engine.SailPaths;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileAlreadyExistsException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.nio.file.attribute.PosixFilePermissions;
import java.security.GeneralSecurityException;
import java.security.SecureRandom;
import java.util.EnumSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.TreeMap;
import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/**
 * AES-256-GCM encryption for MCP integration secrets backed by a 32-byte key file ({@code
 * ~/.sail/secrets.key}, mode {@code 0600}, auto-generated on first use).
 */
public final class IntegrationSecrets {

  private static final byte FORMAT_VERSION = 1;
  private static final int KEY_BYTES = 32;
  private static final int IV_BYTES = 12;
  private static final int TAG_BITS = 128;
  private static final String CIPHER_ALGORITHM = "AES/GCM/NoPadding";
  private static final SecureRandom RANDOM = new SecureRandom();

  private final Path keyPath;
  private volatile SecretKeySpec cachedKey;

  private IntegrationSecrets(Path keyPath) {
    this.keyPath = Objects.requireNonNull(keyPath, "keyPath");
  }

  /** Default instance backed by {@code ~/.sail/secrets.key}. */
  public static IntegrationSecrets defaultKey() {
    return new IntegrationSecrets(SailPaths.sailDir().resolve("secrets.key"));
  }

  /** Instance backed by an explicit key file path (for isolated tests). */
  public static IntegrationSecrets at(Path keyPath) {
    return new IntegrationSecrets(keyPath);
  }

  /** Encrypts {@code secrets} as a versioned AES-256-GCM blob, or {@code null} when empty. */
  public byte[] encrypt(Map<String, String> secrets) {
    if (secrets == null || secrets.isEmpty()) {
      return null;
    }
    var sorted = new TreeMap<String, String>(secrets);
    var plaintext = YamlUtil.dumpJson(new LinkedHashMap<>(sorted)).getBytes(StandardCharsets.UTF_8);
    var iv = new byte[IV_BYTES];
    RANDOM.nextBytes(iv);
    try {
      var cipher = Cipher.getInstance(CIPHER_ALGORITHM);
      cipher.init(Cipher.ENCRYPT_MODE, loadOrCreateKey(), new GCMParameterSpec(TAG_BITS, iv));
      var ciphertext = cipher.doFinal(plaintext);
      var out = ByteBuffer.allocate(1 + IV_BYTES + ciphertext.length);
      out.put(FORMAT_VERSION);
      out.put(iv);
      out.put(ciphertext);
      return out.array();
    } catch (GeneralSecurityException e) {
      throw new IllegalStateException("Failed to encrypt integration secrets.", e);
    }
  }

  /**
   * Decrypts a versioned AES-256-GCM blob into a string map, or empty when {@code blob} is null.
   */
  public Map<String, String> decrypt(byte[] blob) {
    if (blob == null || blob.length == 0) {
      return Map.of();
    }
    if (blob.length < 1 + IV_BYTES + (TAG_BITS / 8) || blob[0] != FORMAT_VERSION) {
      throw new IllegalStateException("Corrupt or unsupported integration secrets payload.");
    }
    var iv = new byte[IV_BYTES];
    System.arraycopy(blob, 1, iv, 0, IV_BYTES);
    var ciphertextLength = blob.length - 1 - IV_BYTES;
    var ciphertext = new byte[ciphertextLength];
    System.arraycopy(blob, 1 + IV_BYTES, ciphertext, 0, ciphertextLength);
    try {
      var cipher = Cipher.getInstance(CIPHER_ALGORITHM);
      cipher.init(Cipher.DECRYPT_MODE, loadOrCreateKey(), new GCMParameterSpec(TAG_BITS, iv));
      var plaintext = cipher.doFinal(ciphertext);
      var parsed = YamlUtil.parseMap(new String(plaintext, StandardCharsets.UTF_8));
      var result = new LinkedHashMap<String, String>();
      parsed.forEach((k, v) -> result.put(k, v == null ? "" : v.toString()));
      return Map.copyOf(result);
    } catch (GeneralSecurityException e) {
      throw new IllegalStateException("Failed to decrypt integration secrets.", e);
    }
  }

  /** Returns the sorted key names stored inside {@code blob} without exposing any secret value. */
  public List<String> secretKeys(byte[] blob) {
    if (blob == null || blob.length == 0) {
      return List.of();
    }
    return decrypt(blob).keySet().stream().sorted().toList();
  }

  /**
   * Derives a 32-byte domain-separated subkey from the persistent host master key using
   * HMAC-SHA256, ensuring independent cryptographic domains without exposing the master AES key.
   */
  public byte[] deriveSubkey(String domain) {
    var safeDomain = Strings.requireNonBlank(domain, "Key derivation domain").strip();
    return Secrets.hmacSha256(
        loadOrCreateKey().getEncoded(), safeDomain.getBytes(StandardCharsets.UTF_8));
  }

  private SecretKeySpec loadOrCreateKey() {
    var existing = cachedKey;
    if (existing != null) {
      return existing;
    }
    synchronized (this) {
      if (cachedKey != null) {
        return cachedKey;
      }
      try {
        byte[] raw;
        if (Files.exists(keyPath)) {
          raw = Files.readAllBytes(keyPath);
          if (raw.length != KEY_BYTES) {
            throw new IllegalStateException(
                "Secrets key file " + keyPath + " must be exactly 32 bytes.");
          }
        } else {
          raw = createKeyFile();
        }
        cachedKey = new SecretKeySpec(raw, "AES");
        return cachedKey;
      } catch (IOException e) {
        throw new IllegalStateException("Failed to load secrets key at " + keyPath + ".", e);
      }
    }
  }

  private byte[] createKeyFile() throws IOException {
    var parent = keyPath.getParent();
    if (parent != null) {
      Files.createDirectories(parent);
    }
    var raw = new byte[KEY_BYTES];
    RANDOM.nextBytes(raw);
    var posix = keyPath.getFileSystem().supportedFileAttributeViews().contains("posix");
    var options = EnumSet.of(StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE);
    try (var channel =
        posix
            ? Files.newByteChannel(
                keyPath,
                options,
                PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")))
            : Files.newByteChannel(keyPath, options)) {
      var buf = ByteBuffer.wrap(raw);
      while (buf.hasRemaining()) {
        channel.write(buf);
      }
      return raw;
    } catch (FileAlreadyExistsException race) {
      var existing = Files.readAllBytes(keyPath);
      if (existing.length != KEY_BYTES) {
        throw new IllegalStateException(
            "Secrets key file " + keyPath + " must be exactly 32 bytes.");
      }
      return existing;
    }
  }
}
