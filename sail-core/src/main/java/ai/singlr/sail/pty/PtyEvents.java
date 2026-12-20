/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

/**
 * The record-class facts a session emits — started, attached, ended, typed in — with the existing
 * source discipline: observational only, nothing here drives run or spec state. Each fact carries
 * the session's {@link PtySession.Origin}, so a room-bound session's room travels with it.
 *
 * <p>Emission is fail-open on both sides of this seam: {@link PtySession} swallows whatever an
 * implementation throws, and an implementation is still expected to swallow (and measure) its own
 * failures — a session must never die or stall because an event could not be recorded.
 */
public interface PtyEvents {

  PtyEvents NONE =
      new PtyEvents() {
        @Override
        public void sessionStarted(PtySession.Origin origin) {}

        @Override
        public void sessionAttached(PtySession.Origin origin, String fde) {}

        @Override
        public void sessionEnded(PtySession.Origin origin, String reason) {}
      };

  void sessionStarted(PtySession.Origin origin);

  void sessionAttached(PtySession.Origin origin, String fde);

  /**
   * Called synchronously on the session's gather thread after the child process has exited and its
   * end reason is known, strictly before {@link PtyMessage.SessionEnded} is enqueued to attached
   * subscribers. Used by {@code sign_in} sessions to finish durable host-side credential capture
   * and emit {@code agent_auth.changed} before clients see {@code SessionEnded}.
   */
  default void beforeSessionEnded(PtySession.Origin origin, String reason) {}

  void sessionEnded(PtySession.Origin origin, String reason);

  /**
   * {@code person}, the connection's principal and a person on a person's own lane, had input
   * accepted in the room-bound session of {@code origin} during the current minute: told at most
   * once a minute per connection, never with what was typed (M7).
   */
  default void typed(PtySession.Origin origin, String person) {}

  /**
   * The count of shown (non-parked) attachments on {@code origin} changed (via attach, detach, or
   * {@link PtyMessage.Presence}). Never called on no-op presence updates or parked-only attaches
   * and detaches.
   */
  default void attachmentChanged(PtySession.Origin origin) {}

  /**
   * The foreground program in {@code origin} changed (e.g. a user started or exited an agent inside
   * a shell). Never called when the probed foreground program is unchanged.
   */
  default void programChanged(PtySession.Origin origin) {}

  /**
   * The unread attention state of {@code origin} changed due to terminal output (raised, upgraded,
   * or cleared by program status, prompt mark, or reset). Attention cleared by a shown attach or
   * {@link PtyMessage.Presence} transition is already announced by {@link #attachmentChanged}.
   */
  default void attentionChanged(PtySession.Origin origin) {}
}
