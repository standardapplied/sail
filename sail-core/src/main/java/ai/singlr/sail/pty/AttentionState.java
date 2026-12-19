/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import java.util.LinkedHashMap;

/**
 * Dual-slot attention precedence state for {@link TermAttention}: bounded recency-ordered {@code
 * OSC 7501} status records plus one signal slot ({@code BEL}, {@code OSC 9}, {@code OSC 777}).
 */
final class AttentionState {

  static final int MAX_STATUS_RECORDS = 16;

  private final LinkedHashMap<String, PtyMessage.Attention> statusRecords = new LinkedHashMap<>();
  private PtyMessage.Attention signalAttention = PtyMessage.Attention.NONE;
  private volatile PtyMessage.Attention current = PtyMessage.Attention.NONE;

  AttentionState(PtyMessage.Attention initial) {
    var clean = AttentionText.sanitizeStored(initial);
    if (!clean.isEmpty()) {
      if (isStatusKind(clean.kind())) {
        statusRecords.put("", clean);
      } else {
        signalAttention = clean;
      }
      current = clean;
    }
  }

  PtyMessage.Attention current() {
    return current;
  }

  boolean clear() {
    statusRecords.clear();
    signalAttention = PtyMessage.Attention.NONE;
    if (current.isEmpty()) {
      return false;
    }
    current = PtyMessage.Attention.NONE;
    return true;
  }

  void raiseSignal(PtyMessage.Attention candidate, boolean shown) {
    if (shown) {
      return;
    }
    if (!signalAttention.isEmpty() && sameContent(signalAttention, candidate)) {
      return;
    }
    if (signalAttention.isEmpty() || rank(candidate.kind()) >= rank(signalAttention.kind())) {
      signalAttention = candidate;
    }
  }

  void setStatus(String id, PtyMessage.Attention attn, boolean shown) {
    if (shown) {
      return;
    }
    var existing = statusRecords.get(id);
    if (existing != null && sameContent(existing, attn)) {
      return;
    }
    if (existing != null) {
      statusRecords.remove(id);
    } else if (statusRecords.size() >= MAX_STATUS_RECORDS
        && !evictLowestOldest(rank(attn.kind()))) {
      return;
    }
    statusRecords.put(id, attn);
  }

  void clearStatus(String id, boolean all, boolean blockedOnly) {
    if (all) {
      statusRecords.clear();
    } else if (blockedOnly) {
      var prev = statusRecords.get(id);
      if (prev != null && "blocked".equals(prev.kind())) {
        statusRecords.remove(id);
      }
    } else {
      statusRecords.remove(id);
    }
  }

  void dropBlocked() {
    statusRecords.values().removeIf(entry -> "blocked".equals(entry.kind()));
  }

  PtyMessage.Attention recompute() {
    var best = signalAttention;
    for (var entry : statusRecords.values()) {
      if (beats(entry, best)) {
        best = entry;
      }
    }
    current = best;
    return best;
  }

  private boolean evictLowestOldest(int incomingRank) {
    String victim = null;
    var lowestRank = Integer.MAX_VALUE;
    for (var entry : statusRecords.entrySet()) {
      var r = rank(entry.getValue().kind());
      if (r < lowestRank) {
        lowestRank = r;
        victim = entry.getKey();
      }
    }
    if (victim == null || incomingRank < lowestRank) {
      return false;
    }
    statusRecords.remove(victim);
    return true;
  }

  private static boolean sameContent(PtyMessage.Attention a, PtyMessage.Attention b) {
    return a.kind().equals(b.kind())
        && a.why().equals(b.why())
        && a.title().equals(b.title())
        && a.body().equals(b.body());
  }

  private static boolean beats(PtyMessage.Attention candidate, PtyMessage.Attention incumbent) {
    if (incumbent.isEmpty()) {
      return !candidate.isEmpty();
    }
    var candRank = rank(candidate.kind());
    var incRank = rank(incumbent.kind());
    return candRank > incRank
        || candRank == incRank && candidate.atMillis() >= incumbent.atMillis();
  }

  private static int rank(String kind) {
    return switch (kind) {
      case "blocked" -> 5;
      case "error" -> 4;
      case "done" -> 3;
      case "notification" -> 2;
      case "bell" -> 1;
      default -> 0;
    };
  }

  private static boolean isStatusKind(String kind) {
    return "blocked".equals(kind) || "error".equals(kind) || "done".equals(kind);
  }
}
