/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

import ai.singlr.sail.config.YamlUtil;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/** Every event the stores told, with whom it was for, as an inbox test reads them. */
final class InboxHeard implements StreamLog.Listener {

  record Told(StreamLog.Event event, StreamLog.Audience audience) {}

  private final List<Told> heard = new ArrayList<>();

  @Override
  public void appended(StreamLog.Event event, StreamLog.Audience audience) {
    heard.add(new Told(event, audience));
  }

  void clear() {
    heard.clear();
  }

  /** Every event for {@code personId}'s devices alone. */
  List<Told> toPerson(String personId) {
    return heard.stream().filter(each -> personId.equals(each.audience().personId())).toList();
  }

  /** Every {@code inbox.*} event for {@code personId}. */
  List<Told> inbox(String personId) {
    return toPerson(personId).stream()
        .filter(each -> each.event().type().wire().startsWith("inbox."))
        .toList();
  }

  List<StreamLog.EventType> types(String personId) {
    return inbox(personId).stream().map(each -> each.event().type()).toList();
  }

  @SuppressWarnings("unchecked")
  static Map<String, Object> object(Told each) {
    return (Map<String, Object>) YamlUtil.parseMap(each.event().payload()).get("object");
  }
}
