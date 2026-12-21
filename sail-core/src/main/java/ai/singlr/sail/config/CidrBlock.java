/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.config;

import java.net.Inet6Address;
import java.net.InetAddress;

/** Single parsed IPv4 or IPv6 CIDR prefix matcher, normalizing IPv4-mapped IPv6 addresses. */
record CidrBlock(byte[] network, int prefixBits) {

  boolean matches(InetAddress peer) {
    var candidate = normalizeBytes(peer);
    if (candidate.length != network.length) {
      return false;
    }
    var fullBytes = prefixBits / 8;
    for (var i = 0; i < fullBytes; i++) {
      if (candidate[i] != network[i]) {
        return false;
      }
    }
    var remBits = prefixBits % 8;
    if (remBits == 0) {
      return true;
    }
    var mask = (0xFF << (8 - remBits)) & 0xFF;
    return (candidate[fullBytes] & mask) == (network[fullBytes] & mask);
  }

  static CidrBlock parse(String entry) {
    var slash = entry.indexOf('/');
    var ipText = slash >= 0 ? entry.substring(0, slash).strip() : entry;
    InetAddress address;
    try {
      address = InetAddress.ofLiteral(ipText);
    } catch (IllegalArgumentException e) {
      throw new IllegalArgumentException(
          "Invalid trusted proxy entry '"
              + entry
              + "'. Expected an IP or CIDR such as 127.0.0.1/8 or ::1/128.",
          e);
    }
    var bytes = normalizeBytes(address);
    var maxBits = bytes.length * 8;
    var prefixBits = slash < 0 ? maxBits : parsePrefix(entry, entry.substring(slash + 1), maxBits);
    return new CidrBlock(bytes, prefixBits);
  }

  private static int parsePrefix(String entry, String prefixText, int maxBits) {
    var trimmed = prefixText.strip();
    if (trimmed.isEmpty() || !trimmed.chars().allMatch(c -> c >= '0' && c <= '9')) {
      throw new IllegalArgumentException("Invalid CIDR prefix in trusted proxy '" + entry + "'.");
    }
    int prefixBits;
    try {
      prefixBits = Integer.parseInt(trimmed);
    } catch (NumberFormatException e) {
      throw new IllegalArgumentException(
          "Invalid CIDR prefix in trusted proxy '" + entry + "'.", e);
    }
    if (prefixBits < 0 || prefixBits > maxBits) {
      throw new IllegalArgumentException(
          "CIDR prefix out of range in trusted proxy '"
              + entry
              + "'; expected 0.."
              + maxBits
              + ".");
    }
    return prefixBits;
  }

  private static byte[] normalizeBytes(InetAddress address) {
    var bytes = address.getAddress();
    if (address instanceof Inet6Address && isMappedIpv4(bytes)) {
      var v4 = new byte[4];
      System.arraycopy(bytes, 12, v4, 0, 4);
      return v4;
    }
    return bytes;
  }

  private static boolean isMappedIpv4(byte[] bytes) {
    if (bytes.length != 16) {
      return false;
    }
    for (var i = 0; i < 10; i++) {
      if (bytes[i] != 0) {
        return false;
      }
    }
    return bytes[10] == (byte) 0xff && bytes[11] == (byte) 0xff;
  }
}
