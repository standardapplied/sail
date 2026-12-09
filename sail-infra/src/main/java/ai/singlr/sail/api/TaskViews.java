/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.DateTimeUtils;
import ai.singlr.sail.store.Created;
import ai.singlr.sail.store.MessagingObjects;
import ai.singlr.sail.store.Positioned;
import ai.singlr.sail.store.TaskBoard;
import ai.singlr.sail.store.TaskStore;
import ai.singlr.sail.store.ThreadStore;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * The answers of the task calls and the board, each the thread as its caller sees it. A claim's
 * token and when it lapses are answered to the claimant here and are in no thread, task or event.
 */
final class TaskViews {

  private TaskViews() {}

  static ApiResponse put(Created<ThreadStore.Thread> result) {
    return MessagingViews.created(MessagingObjects.threadObject(result.value(), true), result);
  }

  static ApiResponse claimed(TaskStore.Claimed claimed) {
    var body = MessagingObjects.threadObject(claimed.thread(), true);
    body.put("claim_token", claimed.token());
    body.put("claim_lapses_at", DateTimeUtils.format(claimed.lapsesAt()));
    return MessagingViews.at(
        claimed.created() ? ApiResponse.created(body) : ApiResponse.ok(body), claimed.seq());
  }

  static ApiResponse renewed(TaskStore.Claimed renewed) {
    var body = MessagingObjects.threadObject(renewed.thread(), true);
    body.put("claim_lapses_at", DateTimeUtils.format(renewed.lapsesAt()));
    return MessagingViews.positioned(body, renewed.seq());
  }

  static ApiResponse board(Positioned<TaskBoard.BoardPage> positioned) {
    var page = positioned.value();
    var body = new LinkedHashMap<String, Object>();
    body.put("cards", page.cards().stream().map(TaskViews::card).toList());
    page.nextToken().ifPresent(next -> body.put("next", next));
    return MessagingViews.positioned(body, positioned.seq());
  }

  private static Map<String, Object> card(TaskBoard.Card card) {
    var item = new LinkedHashMap<String, Object>();
    item.put("thread", MessagingObjects.threadObject(card.thread(), true));
    item.put("blocked_by", card.blockedBy());
    return item;
  }
}
