/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.FieldsRefused;
import ai.singlr.sail.common.Remedied;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.store.MessagingConflictException;
import ai.singlr.sail.store.MessagingNotFoundException;
import java.util.List;

public final class ApiException extends RuntimeException implements Remedied {

  private final Result.Failure<?> failure;
  private final Long retryAfterSeconds;

  public ApiException(ErrorCode errorCode, String message) {
    this(errorCode, message, Remedy.NONE, null);
  }

  public ApiException(ErrorCode errorCode, String message, String action) {
    this(errorCode, message, Result.words(action), null);
  }

  public ApiException(ErrorCode errorCode, String message, Throwable cause) {
    this(errorCode, message, Remedy.NONE, cause);
  }

  public ApiException(ErrorCode errorCode, String message, String action, Throwable cause) {
    this(errorCode, message, Result.words(action), cause);
  }

  public ApiException(ErrorCode errorCode, String message, Remedy remedy) {
    this(errorCode, message, remedy, null);
  }

  public ApiException(ErrorCode errorCode, String message, Remedy remedy, Throwable cause) {
    this(new Result.Failure<>(errorCode, message, remedy, null, cause), null);
  }

  private ApiException(Result.Failure<?> failure, Long retryAfterSeconds) {
    super(failure.errorMessage(), failure.cause());
    this.failure = failure;
    this.retryAfterSeconds = retryAfterSeconds;
  }

  /** A rate-limit refusal carrying the integer {@code Retry-After} delay in seconds. */
  public static ApiException rateLimited(String message, String action, long retryAfterSeconds) {
    return new ApiException(
        new Result.Failure<>(ErrorCode.RATE_LIMITED, message, Result.words(action), null, null),
        Math.max(1L, retryAfterSeconds));
  }

  /**
   * The answer for {@code failure}, a refusal from below the door: its reason and remedy as they
   * are, so neither is flattened to a sentence on the way out, and each field it names with the
   * sentence said under it.
   */
  public static ApiException of(ErrorCode errorCode, Exception failure) {
    return switch (failure) {
      case Remedied remedied ->
          new ApiException(errorCode, remedied.reason(), remedied.remedy(), failure);
      case FieldsRefused refused ->
          new ApiException(
              new Result.Failure<>(
                  errorCode,
                  refused.getMessage(),
                  Remedy.NONE,
                  refused.fields().entrySet().stream()
                      .map(
                          field ->
                              FieldError.of(
                                  field.getKey(), field.getValue(), refused.remedy(field.getKey())))
                      .toList(),
                  failure),
              null);
      default -> new ApiException(errorCode, failure.getMessage(), Remedy.NONE, failure);
    };
  }

  /**
   * The refusal {@code failure} answers with: its code, its reason, its remedy and the fields it
   * names, as they are.
   */
  public static ApiException of(Result.Failure<?> failure) {
    return new ApiException(failure, null);
  }

  /** A refusal carrying one field error beside its error code and message. */
  public static ApiException field(
      ErrorCode errorCode, String message, String field, String detail, Throwable cause) {
    return field(errorCode, message, field, detail, null, cause);
  }

  /** A refusal carrying one field error and optional remedy beside its error code and message. */
  public static ApiException field(
      ErrorCode errorCode,
      String message,
      String field,
      String detail,
      String remedy,
      Throwable cause) {
    return new ApiException(
        new Result.Failure<>(
            errorCode, message, Remedy.NONE, List.of(FieldError.of(field, detail, remedy)), cause),
        null);
  }

  /** Translates a store conflict into a {@code 409} carrying its field error and remedy, if any. */
  public static ApiException conflict(MessagingConflictException conflict) {
    return conflict.field() != null
        ? field(
            ErrorCode.CONFLICT,
            conflict.getMessage(),
            conflict.field(),
            conflict.getMessage(),
            conflict.remedy(),
            conflict)
        : new ApiException(ErrorCode.CONFLICT, conflict.getMessage(), conflict);
  }

  /**
   * Translates a store not-found into a {@code 404} carrying its field error and remedy, if any.
   */
  public static ApiException notFound(MessagingNotFoundException notFound) {
    return notFound.getField() != null
        ? field(
            ErrorCode.NOT_FOUND,
            notFound.getMessage(),
            notFound.getField(),
            notFound.getMessage(),
            notFound.getRemedy(),
            notFound)
        : new ApiException(ErrorCode.NOT_FOUND, notFound.getMessage(), notFound);
  }

  public Long retryAfterSeconds() {
    return retryAfterSeconds;
  }

  public int status() {
    return failure.errorCode().httpCode();
  }

  public ApiError error() {
    return ApiError.from(failure);
  }

  public Result.Failure<?> failure() {
    return failure;
  }

  @Override
  public String reason() {
    return failure.errorMessage();
  }

  @Override
  public Remedy remedy() {
    return failure.remedy();
  }

  @Override
  public String code() {
    return failure.errorCode().code();
  }
}
