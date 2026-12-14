/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.capability;

import java.net.InetAddress;
import java.net.UnknownHostException;

/** Checks IPv4 and IPv6 addresses against SSRF-blocked private, loopback, and special ranges. */
final class BlockedAddresses {

  private BlockedAddresses() {}

  static boolean isBlocked(InetAddress addr) {
    if (addr.isAnyLocalAddress()
        || addr.isLoopbackAddress()
        || addr.isLinkLocalAddress()
        || addr.isSiteLocalAddress()
        || addr.isMulticastAddress()) {
      return true;
    }
    var bytes = addr.getAddress();
    if (bytes.length == 4) {
      return isBlockedV4(bytes[0] & 0xFF, bytes[1] & 0xFF);
    }
    return bytes.length == 16 && isBlockedV6(bytes);
  }

  private static boolean isBlockedV4(int b0, int b1) {
    return b0 == 0
        || b0 == 127
        || b0 == 10
        || b0 >= 240
        || (b0 == 100 && (b1 & 0xC0) == 64)
        || (b0 == 169 && b1 == 254)
        || (b0 == 172 && b1 >= 16 && b1 <= 31)
        || (b0 == 192 && b1 == 168)
        || (b0 == 198 && (b1 == 18 || b1 == 19));
  }

  private static boolean isBlockedV6(byte[] bytes) {
    var b0 = bytes[0] & 0xFF;
    var b1 = bytes[1] & 0xFF;
    if ((b0 & 0xFE) == 0xFC || (b0 == 0x20 && b1 == 0x02) || isNat64Prefix(bytes)) {
      return true;
    }
    return isIpv4MappedOrCompatible(bytes);
  }

  private static boolean isNat64Prefix(byte[] bytes) {
    return (bytes[0] & 0xFF) == 0x00
        && (bytes[1] & 0xFF) == 0x64
        && (bytes[2] & 0xFF) == 0xFF
        && (bytes[3] & 0xFF) == 0x9B
        && allZero(bytes, 4, 12);
  }

  private static boolean isIpv4MappedOrCompatible(byte[] bytes) {
    if (!allZero(bytes, 0, 10)) {
      return false;
    }
    if (bytes[10] == 0 && bytes[11] == 0) {
      return true;
    }
    if ((bytes[10] & 0xFF) != 0xFF || (bytes[11] & 0xFF) != 0xFF) {
      return false;
    }
    try {
      return isBlocked(
          InetAddress.getByAddress(new byte[] {bytes[12], bytes[13], bytes[14], bytes[15]}));
    } catch (UnknownHostException e) {
      return true;
    }
  }

  private static boolean allZero(byte[] bytes, int from, int to) {
    for (var i = from; i < to; i++) {
      if (bytes[i] != 0) {
        return false;
      }
    }
    return true;
  }
}
