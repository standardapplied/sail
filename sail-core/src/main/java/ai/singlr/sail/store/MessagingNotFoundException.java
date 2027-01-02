/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.store;

/**
 * Raised when a channel, thread, person or inbox item does not exist or is not visible to the
 * caller, using one message per kind so an unauthorised caller cannot distinguish refusal from
 * absence.
 */
public final class MessagingNotFoundException extends RuntimeException {

  private final String field;
  private final String remedy;

  private MessagingNotFoundException(String message) {
    this(message, null, null);
  }

  private MessagingNotFoundException(String message, String field, String remedy) {
    super(message);
    this.field = field;
    this.remedy = remedy;
  }

  public String getField() {
    return field;
  }

  public String getRemedy() {
    return remedy;
  }

  /** Returns a copy of this not-found refusal addressed to {@code field} with {@code remedy}. */
  public MessagingNotFoundException withField(String field, String remedy) {
    return new MessagingNotFoundException(getMessage(), field, remedy);
  }

  public static MessagingNotFoundException channel() {
    return new MessagingNotFoundException("Channel not found.");
  }

  public static MessagingNotFoundException thread() {
    return new MessagingNotFoundException("Thread not found.");
  }

  public static MessagingNotFoundException person() {
    return new MessagingNotFoundException("Person not found.");
  }

  public static MessagingNotFoundException steps() {
    return new MessagingNotFoundException("That message is not an agent's steps in this thread.");
  }

  public static MessagingNotFoundException stepsGone() {
    return new MessagingNotFoundException("The detail of these steps is no longer kept.");
  }

  /** No live session named {@code session} is the caller's in {@code where}. */
  public static MessagingNotFoundException session(String session, String where) {
    return new MessagingNotFoundException(
        "No live session '" + session + "' of yours in " + where + ".");
  }

  public static MessagingNotFoundException inboxItem() {
    return new MessagingNotFoundException("That item is not in your inbox.");
  }

  public static MessagingNotFoundException ask() {
    return new MessagingNotFoundException("That message is not an agent's ask in this thread.");
  }

  public static MessagingNotFoundException routine() {
    return new MessagingNotFoundException("Agent not found.");
  }

  public static MessagingNotFoundException trigger() {
    return new MessagingNotFoundException("Trigger not found.");
  }

  public static MessagingNotFoundException artifact() {
    return new MessagingNotFoundException("Artifact not found.");
  }

  public static MessagingNotFoundException trace() {
    return new MessagingNotFoundException("Trace not found.");
  }

  public static MessagingNotFoundException skill() {
    return new MessagingNotFoundException("Skill not found.");
  }

  public static MessagingNotFoundException runner() {
    return new MessagingNotFoundException("Runner not found.");
  }

  public static MessagingNotFoundException threadAgent() {
    return new MessagingNotFoundException("That agent is not in this thread.");
  }

  public static MessagingNotFoundException agent(String harness) {
    return new MessagingNotFoundException("No agent named '" + harness + "'.");
  }

  public static MessagingNotFoundException signInFlow() {
    return new MessagingNotFoundException(
        "That sign-in has expired or ended. Start a new sign-in.");
  }

  public static MessagingNotFoundException stream() {
    return new MessagingNotFoundException("Stream not found.");
  }

  public static MessagingNotFoundException grant() {
    return new MessagingNotFoundException("Grant not found.");
  }

  public static MessagingNotFoundException connector() {
    return new MessagingNotFoundException("Connector not found.");
  }

  public static MessagingNotFoundException oauthApp() {
    return new MessagingNotFoundException("OAuth app is not configured for this provider.");
  }

  public static MessagingNotFoundException knowledgeFile() {
    return new MessagingNotFoundException("Knowledge file not found.");
  }

  public static MessagingNotFoundException knowledgeRevision() {
    return new MessagingNotFoundException("Knowledge revision not found.");
  }

  public static MessagingNotFoundException template(String slug) {
    return new MessagingNotFoundException("Template '" + slug + "' was not found.");
  }
}
