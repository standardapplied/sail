/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.access.Refusal;
import ai.singlr.sail.store.ComputerStore;

/**
 * Why a thread's computer is not begun, in the words of the two who are told: its owner, who asked
 * ({@link #toOwner}), and everyone in the thread, when its agent's turn asked and cannot run
 * ({@link #inThread}), which never names what only the owner is told.
 */
sealed interface ComputerRefusal {

  /** The refusal of the owner's own request, as the route answers it. */
  RuntimeException toOwner();

  /** What the thread is told: {@code agent} cannot work in it, for {@code owner}'s computer. */
  String inThread(String agent, String owner);

  /** No project is the channel's, or its owner may not see the one there is. */
  record NoEnvironment() implements ComputerRefusal {
    @Override
    public RuntimeException toOwner() {
      return new ApiException(ErrorCode.CONFLICT, "This channel has no Environment yet.");
    }

    @Override
    public String inThread(String agent, String owner) {
      return agent
          + " cannot work in this thread yet: this channel has no Environment. The next message"
          + " here tries again.";
    }
  }

  /** Access refuses the owner a workspace of the channel's project ({@code refusal}). */
  record NotAllowed(Refusal refusal) implements ComputerRefusal {
    @Override
    public RuntimeException toOwner() {
      return Refusals.exception(refusal);
    }

    @Override
    public String inThread(String agent, String owner) {
      return agent
          + " cannot work in this thread: "
          + owner
          + " may not enter a workspace of this channel's Environment.";
    }
  }

  /** The channel's name and the computer's name are longer than Incus names an instance. */
  record NameTooLong() implements ComputerRefusal {
    @Override
    public RuntimeException toOwner() {
      return new ApiException(
          ErrorCode.CONFLICT,
          "This channel's name is too long for a thread's computer: Incus names an instance in at"
              + " most "
              + ComputerRules.MAX_INSTANCE_NAME
              + " characters.");
    }

    @Override
    public String inThread(String agent, String owner) {
      return agent
          + " cannot work in this thread: this channel's name is too long for a thread's computer.";
    }
  }

  /** The box makes no computer now ({@code words}): no Incus, or no ZFS pool. */
  record Unavailable(String words) implements ComputerRefusal {
    @Override
    public RuntimeException toOwner() {
      return new ApiException(ErrorCode.CONTAINER_ERROR, words);
    }

    @Override
    public String inThread(String agent, String owner) {
      return agent
          + " cannot work in this thread: this box makes no computer now. "
          + words
          + " The next message here tries again.";
    }
  }

  /** The channel's template has no version a computer is cloned from. */
  record NoTemplate() implements ComputerRefusal {
    @Override
    public RuntimeException toOwner() {
      return new ApiException(
          ErrorCode.CONFLICT,
          "This channel's template has no version yet: an admin builds it in Environment.");
    }

    @Override
    public String inThread(String agent, String owner) {
      return agent
          + " cannot work in this thread yet: this channel's template has no version, and an admin"
          + " builds it in Environment. The next message here tries again.";
    }
  }

  /** The owner has the most computers of their own running that a person has ({@code refused}). */
  record OverCap(ComputerStore.OverCap refused) implements ComputerRefusal {
    @Override
    public RuntimeException toOwner() {
      return refused;
    }

    /** Never the owner's threads by name: some may be hidden from those who read this one. */
    @Override
    public String inThread(String agent, String owner) {
      return agent
          + " cannot work in this thread yet: "
          + owner
          + " has "
          + ComputerStore.OverCap.computers(refused.running())
          + " running. It starts once one of them stops.";
    }
  }

  /** Another thread's computer of the project holds the name ({@code refused}). */
  record NameTaken(ComputerStore.NameTaken refused) implements ComputerRefusal {
    @Override
    public RuntimeException toOwner() {
      return refused;
    }

    @Override
    public String inThread(String agent, String owner) {
      return agent
          + " cannot work in this thread: another thread's computer is named "
          + refused.name()
          + ".";
    }
  }
}
