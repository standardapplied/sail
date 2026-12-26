/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Ids;
import ai.singlr.sail.common.Strings;
import java.time.Duration;
import java.util.regex.Pattern;

/** Bounds and edge validators for channels, threads, members and messages. */
public final class MessagingLimits {

  public static final int PAGE_DEFAULT = 50;
  public static final int PAGE_MAX = 100;
  public static final Pattern CHANNEL_NAME = Pattern.compile("[a-z0-9][a-z0-9-]{0,63}");
  public static final int TITLE_MAX = 200;
  public static final int TEXT_MAX = 16_000;
  public static final int THREAD_PREVIEW_MAX = 280;
  public static final int DOING_MAX = 80;
  public static final int ASK_SUMMARY_MAX = 120;
  public static final Pattern CLIENT_ID = Pattern.compile("[A-Za-z0-9._-]{1,64}");
  public static final int MEMBERS_MAX = 1_000;

  /** The most people one answer lists as addable to a channel: the first by id. */
  public static final int CANDIDATES_MAX = 1_000;

  public static final int MENTIONS_MAX = 20;
  public static final int STREAM_PAGE = 500;
  public static final int STREAM_QUEUE_MAX = 1_024;
  public static final int STREAM_WORDS_MAX = 64;
  public static final int STREAM_FOCUS_MAX = 8;
  public static final int WORDS_TEXT_MAX = 16_000;
  public static final int TURN_TEXT_MAX = 200_000;
  public static final int AGENT_TEXT_MAX = 200_000;
  public static final int TURN_WAITING_MAX = 500;
  public static final int TURN_ITEMS_MAX = 20_000;
  public static final int DETAIL_MAX = 2 * ChatStore.MAX_PAYLOAD_CHARS;
  public static final int STREAMS_PER_PERSON_MAX = 32;
  public static final int STREAMS_MAX = 10_000;
  public static final Duration STREAM_HEARTBEAT = Duration.ofSeconds(15);
  public static final Duration STREAM_WINDOW = Duration.ofDays(7);
  public static final int STREAM_TRIM_BATCH = 1_000;
  public static final String TASK_NEEDS_NOBODY = "nobody";
  public static final int TASK_WAITS_MAX = 20;

  /** The bound of an agent's claim, renewed while it works; a person's claim has none. */
  public static final Duration TASK_CLAIM_LAPSE = Duration.ofHours(24);

  public static final int TASK_LAPSE_BATCH = 100;
  public static final Duration TASK_LAPSE_PASS = Duration.ofMinutes(1);
  public static final long TASK_LIMIT_CENTS_MIN = 1L;
  public static final long TASK_LIMIT_CENTS_MAX = 10_000_000L;
  public static final long TASK_LIMIT_SECONDS_MIN = 1L;
  public static final long TASK_LIMIT_SECONDS_MAX = 2_592_000L;
  public static final int INBOX_WAKE_BATCH = 100;
  public static final Duration INBOX_WAKE_PASS = Duration.ofMinutes(1);
  public static final Duration INBOX_DONE_RETENTION = Duration.ofDays(30);
  public static final int INBOX_DONE_MAX = 200;

  /** Matches {@code fdes.id} ({@code fde_<hex>} or canonical UUIDs for future agent members). */
  public static final Pattern PERSON_ID = Pattern.compile("[A-Za-z0-9][A-Za-z0-9_-]{0,63}");

  private MessagingLimits() {}

  public static String requireChannelId(String channelId) {
    return requireUuid(channelId, "Channel id");
  }

  public static String requireThreadId(String threadId) {
    return requireUuid(threadId, "Thread id");
  }

  public static String requireInboxItemId(String itemId) {
    return requireUuid(itemId, "Inbox item id");
  }

  public static String requireClaimToken(String token) {
    return requireUuid(token, "Claim token");
  }

  public static ThreadMessages.ReplyWhen requireReplyWhen(ThreadMessages.ReplyWhen when) {
    if (when == null) {
      throw new IllegalArgumentException("Reply when is required.");
    }
    return when;
  }

  public static String requireOptionalDetail(String detailJson) {
    if (detailJson != null && detailJson.length() > DETAIL_MAX) {
      throw new IllegalArgumentException("Message detail exceeds maximum length.");
    }
    return detailJson;
  }

  public static long requireLimitCents(long cents) {
    if (cents < TASK_LIMIT_CENTS_MIN || cents > TASK_LIMIT_CENTS_MAX) {
      throw new IllegalArgumentException(
          "Task limit usd must be greater than 0 and at most 100000.");
    }
    return cents;
  }

  public static long requireLimitSeconds(long seconds) {
    if (seconds < TASK_LIMIT_SECONDS_MIN || seconds > TASK_LIMIT_SECONDS_MAX) {
      throw new IllegalArgumentException(
          "Task limit seconds must be between 1 and " + TASK_LIMIT_SECONDS_MAX + ".");
    }
    return seconds;
  }

  public static String requirePersonId(String personId, String field) {
    if (personId == null || !PERSON_ID.matcher(personId).matches()) {
      throw new IllegalArgumentException(
          field
              + " must be 1 to 64 letters, digits, underscores or hyphens starting with a letter or"
              + " digit.");
    }
    return personId;
  }

  public static String requireChannelName(String name) {
    if (name == null || !CHANNEL_NAME.matcher(name).matches()) {
      throw new IllegalArgumentException(
          "Channel name must be 1 to 64 lowercase letters, digits or hyphens starting with a letter"
              + " or digit.");
    }
    return name;
  }

  public static String requireTitle(String title) {
    if (title == null) {
      return "";
    }
    requireNoNul(title, "Thread title");
    if (title.length() > TITLE_MAX) {
      throw new IllegalArgumentException(
          "Thread title must be at most " + TITLE_MAX + " characters.");
    }
    return title;
  }

  public static String requireText(String text) {
    if (Strings.isBlank(text)) {
      throw new IllegalArgumentException("Message text must not be blank.");
    }
    requireNoNul(text, "Message text");
    if (text.length() > TEXT_MAX) {
      throw new IllegalArgumentException(
          "Message text must be at most " + TEXT_MAX + " characters.");
    }
    return text;
  }

  public static String requireClientId(String clientId) {
    if (clientId == null || !CLIENT_ID.matcher(clientId).matches()) {
      throw new IllegalArgumentException(
          "Client id must be 1 to 64 letters, digits, dots, underscores or hyphens.");
    }
    return clientId;
  }

  public static String requireTurnId(String turnId) {
    if (turnId == null || !CLIENT_ID.matcher(turnId).matches()) {
      throw new IllegalArgumentException(
          "Turn id must be 1 to 64 letters, digits, dots, underscores or hyphens.");
    }
    return turnId;
  }

  public static int requirePageLimit(Integer limit) {
    if (limit == null) {
      return PAGE_DEFAULT;
    }
    if (limit < 1 || limit > PAGE_MAX) {
      throw new IllegalArgumentException("Page limit must be between 1 and " + PAGE_MAX + ".");
    }
    return limit;
  }

  public static long requirePositiveSeq(long seq, String field) {
    if (seq < 1) {
      throw new IllegalArgumentException(field + " must be at least 1.");
    }
    return seq;
  }

  public static void requireMemberCapacity(long activeCount) {
    if (activeCount >= MEMBERS_MAX) {
      throw new IllegalArgumentException(
          "Channel members must not exceed " + MEMBERS_MAX + " active members.");
    }
  }

  public static String preview(String text) {
    return Strings.clip(text, THREAD_PREVIEW_MAX);
  }

  /**
   * Flattens whitespace and control characters into single spaces and clips to {@code maxChars},
   * returning {@code null} when nothing printable remains.
   */
  public static String clipOneLine(String text, int maxChars) {
    if (text == null || text.isEmpty() || maxChars <= 0) {
      return null;
    }
    var out = new StringBuilder(Math.min(text.length(), maxChars));
    var needSpace = false;
    for (var i = 0; i < text.length(); i++) {
      var ch = text.charAt(i);
      if (Character.isWhitespace(ch) || Character.isISOControl(ch)) {
        if (!out.isEmpty()) {
          needSpace = true;
        }
        continue;
      }
      if (needSpace) {
        out.append(' ');
        needSpace = false;
      }
      out.append(ch);
      if (out.length() > maxChars) {
        break;
      }
    }
    if (out.isEmpty()) {
      return null;
    }
    return truncateChars(out.toString(), maxChars);
  }

  /**
   * {@code text} itself when its length is at most {@code maxChars}, otherwise its prefix of at
   * most {@code maxChars} characters, never ending inside a surrogate pair.
   */
  public static String truncateChars(String text, int maxChars) {
    if (text.length() <= maxChars) {
      return text;
    }
    var end = maxChars;
    if (end > 0
        && Character.isHighSurrogate(text.charAt(end - 1))
        && Character.isLowSurrogate(text.charAt(end))) {
      end--;
    }
    return text.substring(0, end);
  }

  /** SQLite hands text back as a C string: what follows a NUL would be stored and never read. */
  private static void requireNoNul(String text, String field) {
    if (text.indexOf('\0') >= 0) {
      throw new IllegalArgumentException(field + " must not hold a NUL character.");
    }
  }

  private static String requireUuid(String id, String field) {
    try {
      return Ids.requireUuid(id);
    } catch (IllegalArgumentException e) {
      throw new IllegalArgumentException(field + " must be a canonical UUID.", e);
    }
  }
}
