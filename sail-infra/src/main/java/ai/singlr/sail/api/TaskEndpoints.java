/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.store.TaskBoard;
import ai.singlr.sail.store.TaskStore;
import com.sun.net.httpserver.HttpExchange;
import java.io.IOException;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/**
 * HTTP handlers for tasks and the channel board, invoked through {@link MessagingEndpoints#invoke}
 * so every route shares the single person resolution and refusal ladder.
 */
final class TaskEndpoints {

  private static final Set<String> BOARD_QUERY = Set.of("before", "limit");
  private static final Set<String> TASKS_QUERY = Set.of("before", "limit", "mine");

  private final TaskStore tasks;
  private final TaskBoard taskBoard;

  TaskEndpoints(TaskStore tasks, TaskBoard taskBoard) {
    this.tasks = Objects.requireNonNull(tasks, "tasks");
    this.taskBoard = Objects.requireNonNull(taskBoard, "taskBoard");
  }

  ApiResponse put(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    var change = TaskRequest.putTask(JsonBody.readMap(exchange));
    return TaskViews.put(tasks.put(personId, params.get("thread"), change));
  }

  ApiResponse remove(String personId, HttpExchange exchange, Map<String, String> params) {
    return MessagingViews.thread(tasks.remove(personId, params.get("thread")));
  }

  ApiResponse claim(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var body = TaskRequest.claim(JsonBody.readMap(exchange));
    return TaskViews.claimed(
        tasks.claim(
            personId,
            params.get("thread"),
            body.clientId(),
            body.takeOver(),
            TaskStore.Claimer.PERSON));
  }

  ApiResponse renew(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var token = TaskRequest.claimToken(JsonBody.readMap(exchange));
    return TaskViews.renewed(tasks.renew(personId, params.get("thread"), token));
  }

  ApiResponse release(String personId, HttpExchange exchange, Map<String, String> params)
      throws IOException {
    MessagingRequest.rejectUnknownQuery(ApiExchange.query(exchange.getRequestURI()), Set.of());
    var token = TaskRequest.claimToken(JsonBody.readMap(exchange));
    return MessagingViews.thread(tasks.release(personId, params.get("thread"), token));
  }

  ApiResponse board(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, BOARD_QUERY);
    return TaskViews.board(
        taskBoard.page(
            personId,
            params.get("channel"),
            MessagingRequest.before(query),
            MessagingRequest.limit(query)));
  }

  ApiResponse tasks(String personId, HttpExchange exchange, Map<String, String> params) {
    var query = ApiExchange.query(exchange.getRequestURI());
    MessagingRequest.rejectUnknownQuery(query, TASKS_QUERY);
    return TaskViews.tasks(
        taskBoard.tasks(
            personId,
            MessagingRequest.before(query),
            MessagingRequest.limit(query),
            TaskRequest.mine(query)));
  }
}
