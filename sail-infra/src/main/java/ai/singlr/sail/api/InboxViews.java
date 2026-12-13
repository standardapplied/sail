/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.InboxStore;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.Positioned;
import java.util.LinkedHashMap;

/**
 * The answers of the inbox calls. Each carries {@code inbox_open}, the caller's count of open items
 * as the answer's {@code Seq} has it, and a command answers what its own {@code inbox.*} event
 * carries.
 */
final class InboxViews {

  private InboxViews() {}

  static ApiResponse page(Positioned<InboxStore.InboxPage> positioned) {
    var page = positioned.value();
    var body = new LinkedHashMap<String, Object>();
    body.put("items", page.items().stream().map(MessagingObjects::inboxObject).toList());
    page.nextToken().ifPresent(next -> body.put("next", next));
    body.put("inbox_open", page.open());
    return MessagingViews.positioned(body, positioned.seq());
  }

  static ApiResponse snoozed(Positioned<InboxStore.Snoozed> positioned) {
    var snoozed = positioned.value();
    return MessagingViews.positioned(
        MessagingObjects.withInboxOpen(
            MessagingObjects.inboxObject(snoozed.item()), snoozed.open()),
        positioned.seq());
  }

  static ApiResponse done(Positioned<InboxStore.Done> positioned) {
    var done = positioned.value();
    return MessagingViews.positioned(
        MessagingObjects.withInboxOpen(MessagingObjects.inboxRemovedObject(done.id()), done.open()),
        positioned.seq());
  }
}
