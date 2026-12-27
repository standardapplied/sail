/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.common.Strings;
import java.nio.charset.StandardCharsets;
import java.util.Base64;
import java.util.List;
import java.util.Optional;

/**
 * Self-contained Base64URL keyset cursor codec for {@link KnowledgeTree} and {@link
 * KnowledgeListing}. Encodes {@code (scope, channelId, path, id)} directly so pagination resumes
 * cleanly even if the file at the cursor position is deleted or renamed away.
 */
record KnowledgeListCursor(KnowledgePath.Scope scope, String channelId, String path, String id) {

  private static final String VERSION = "k1";
  private static final int MAX_ID_LENGTH = 128;

  static KnowledgeTypes.ListPage toPage(List<KnowledgeTypes.KnowledgeFile> collected, int limit) {
    var hasMore = collected.size() > limit;
    var pageItems = hasMore ? collected.subList(0, limit) : collected;
    var nextCursor = hasMore ? Optional.of(encode(pageItems.getLast())) : Optional.<String>empty();
    return new KnowledgeTypes.ListPage(pageItems, nextCursor);
  }

  static String encode(KnowledgeTypes.KnowledgeFile file) {
    return encode(
        file.scope(), file.channelId() == null ? "" : file.channelId(), file.path(), file.id());
  }

  static Optional<KnowledgeListCursor> decode(String raw) {
    if (Strings.isBlank(raw)) {
      return Optional.empty();
    }
    var trimmed = raw.trim();
    try {
      var decoded = new String(Base64.getUrlDecoder().decode(trimmed), StandardCharsets.UTF_8);
      var parts = decoded.split("\n", -1);
      if (parts.length != 5 || !VERSION.equals(parts[0])) {
        return Optional.empty();
      }
      var scope = KnowledgePath.Scope.parse(parts[1]);
      var channelId = parts[2];
      var path = KnowledgePath.validatePath(parts[3]);
      var id = parts[4];
      if ((scope == KnowledgePath.Scope.CHANNEL) != !channelId.isEmpty()
          || channelId.length() > MAX_ID_LENGTH
          || Strings.isBlank(id)
          || id.length() > MAX_ID_LENGTH
          || !encode(scope, channelId, path, id).equals(trimmed)) {
        return Optional.empty();
      }
      return Optional.of(new KnowledgeListCursor(scope, channelId, path, id));
    } catch (IllegalArgumentException bad) {
      return Optional.empty();
    }
  }

  static KnowledgeListCursor decodeFor(
      String rawCursor,
      KnowledgePath.Scope requestedScope,
      String requestedChannel,
      String prefix) {
    var decodedOpt = decode(rawCursor);
    if (decodedOpt.isEmpty()) {
      return null;
    }
    var decoded = decodedOpt.get();
    if (requestedScope != null && decoded.scope() != requestedScope) {
      return null;
    }
    if (!requestedChannel.isEmpty() && !decoded.channelId().equals(requestedChannel)) {
      return null;
    }
    if (!prefix.isEmpty()
        && !decoded.path().equals(prefix)
        && !decoded.path().startsWith(prefix + "/")) {
      return null;
    }
    return decoded;
  }

  private static String encode(
      KnowledgePath.Scope scope, String channelId, String path, String id) {
    var payload = VERSION + "\n" + scope.wire() + "\n" + channelId + "\n" + path + "\n" + id;
    return Base64.getUrlEncoder()
        .withoutPadding()
        .encodeToString(payload.getBytes(StandardCharsets.UTF_8));
  }
}
