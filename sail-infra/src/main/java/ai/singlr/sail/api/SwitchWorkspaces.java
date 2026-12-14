/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.engine.BoxInstances;
import ai.singlr.sail.engine.ContainerState;
import ai.singlr.sail.engine.Workspaces;
import ai.singlr.sail.store.ComputerStore;
import ai.singlr.sail.store.FdeStore;
import ai.singlr.sail.store.SwitchStore;
import java.time.Instant;
import java.time.OffsetDateTime;
import java.time.format.DateTimeParseException;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Consumer;
import java.util.regex.Pattern;

/**
 * Every workspace made its owner's private thread by the switch (V8, rules 9 to 13), once ({@link
 * SwitchStore#convert}): a whole workspace labelled for an active person by their id, in a project
 * the switch made a channel, spec workspaces included, their spec label taken off first. An
 * ownerless one, a thread's own computer, a template and a copy are left as they are; so is one
 * whose owner is not active, or not a member of the channel. Nothing is done on one read alone: a
 * workspace is read again under its lock, and converted only when it is what the list said, so an
 * instance Incus lists with none of its keys while another change holds it, as it does, never
 * becomes another's thread; one that cannot be read whole yet waits for the next pass.
 */
final class SwitchWorkspaces {

  /** What one pass did to a workspace. */
  enum Step {
    /** Nothing, and nothing is left to do for it. */
    NONE,
    /** It became a thread. */
    MADE,
    /** Nothing yet: the next pass looks again. */
    WAITING
  }

  /** The words of Sail's note, the first message of a workspace's thread (rule 12). */
  static String note(String workspace) {
    return "Your workspace "
        + workspace
        + " from before channels. Its Terminal and Files are here.";
  }

  /** Sail's own stamp of when it made a workspace: milliseconds. */
  private static final Pattern MILLIS = Pattern.compile("[0-9]{1,18}");

  private final SwitchStore store;
  private final FdeStore fdes;
  private final SwitchBox box;
  private final Consumer<String> say;

  /**
   * @param say writes a line on the server's log
   */
  SwitchWorkspaces(SwitchStore store, FdeStore fdes, SwitchBox box, Consumer<String> say) {
    this.store = Objects.requireNonNull(store, "store");
    this.fdes = Objects.requireNonNull(fdes, "fdes");
    this.box = Objects.requireNonNull(box, "box");
    this.say = Objects.requireNonNull(say, "say");
  }

  /**
   * Converts what {@code listed}, one read of Incus, holds of the workspaces Incus made before the
   * database crossed into this release ({@code crossed}), by where each project stands ({@code
   * standings}), but the workspaces the switch converted before ({@code switched}): what it did to
   * each. One made since is a thread's to make, never the switch's.
   */
  List<Step> pass(
      List<BoxInstances.Instance> listed,
      Instant crossed,
      Map<String, SwitchChannels.Standing> standings,
      Set<SwitchStore.Switched> switched) {
    return listed.stream().map(instance -> step(instance, crossed, standings, switched)).toList();
  }

  private Step step(
      BoxInstances.Instance instance,
      Instant crossed,
      Map<String, SwitchChannels.Standing> standings,
      Set<SwitchStore.Switched> switched) {
    if (instance.config().isEmpty()) {
      say.accept(
          "Incus lists instance "
              + instance.name()
              + " with none of its keys, as it does while another change holds it: it is read"
              + " again at the next pass.");
      return Step.WAITING;
    }
    if (!(instance.kind() instanceof BoxInstances.Workspace(var project, var name, var whole))
        || instance.key(BoxInstances.THREAD_KEY).isPresent()
        || switched.contains(new SwitchStore.Switched(project, name))) {
      return Step.NONE;
    }
    var ownerId = instance.key(BoxInstances.OWNER_ID_KEY);
    if (ownerId.isEmpty()) {
      return Step.NONE;
    }
    var made = madeAt(instance);
    if (made.isEmpty()) {
      say.accept(
          "Incus does not say when workspace "
              + name
              + " of "
              + project
              + " was created: it is read again at the next pass.");
      return Step.WAITING;
    }
    if (!made.get().isBefore(crossed)) {
      return Step.NONE;
    }
    var owner = fdes.byId(ownerId.get()).filter(FdeStore.Fde::active);
    if (owner.isEmpty()) {
      say.accept(left(name, project) + "its owner is not an active person here.");
      return Step.NONE;
    }
    if (!whole) {
      say.accept(
          "Workspace "
              + name
              + " of "
              + project
              + " is not whole yet: it becomes its owner's thread once it is.");
      return Step.WAITING;
    }
    return switch (standings.get(project)) {
      case SwitchChannels.Channel channel -> converted(instance, owner.get(), channel);
      case SwitchChannels.Waiting waiting -> Step.WAITING;
      case SwitchChannels.Never never -> Step.NONE;
      case null -> {
        say.accept(left(name, project) + "its project is not in this box's catalog.");
        yield Step.NONE;
      }
    };
  }

  /**
   * Converts {@code listed} under its lock, read again there: left for the next pass when the lock
   * is another's, or it is not what the list said.
   */
  private Step converted(
      BoxInstances.Instance listed, FdeStore.Fde owner, SwitchChannels.Channel channel) {
    var step = new AtomicReference<>(Step.WAITING);
    try {
      box.underLock(listed.name(), now -> step.set(converted(listed, now, owner, channel)));
    } catch (InterruptedException interrupted) {
      Thread.currentThread().interrupt();
    } catch (Exception failed) {
      say.accept(
          "Workspace " + listed.name() + " is left for the next pass: " + failed.getMessage());
    }
    return step.get();
  }

  private Step converted(
      BoxInstances.Instance listed,
      Optional<BoxInstances.Instance> now,
      FdeStore.Fde owner,
      SwitchChannels.Channel channel)
      throws Exception {
    if (now.isEmpty() || !same(listed, now.get())) {
      return Step.WAITING;
    }
    var workspace = (BoxInstances.Workspace) listed.kind();
    var conversion =
        new SwitchStore.Conversion(
            workspace.project(),
            workspace.workspace(),
            owner.id(),
            workspace.workspace(),
            note(workspace.workspace()),
            now.get().state() instanceof ContainerState.Running
                ? ComputerStore.State.RUNNING
                : ComputerStore.State.STOPPED);
    var refused = store.refusal(conversion);
    if (refused.isPresent()) {
      return outcome(refused.get(), conversion, owner, channel);
    }
    if (now.get().key(BoxInstances.SPEC_KEY).isPresent()) {
      box.unspec(listed.name());
    }
    return outcome(store.convert(conversion).outcome(), conversion, owner, channel);
  }

  private Step outcome(
      SwitchStore.Outcome outcome,
      SwitchStore.Conversion conversion,
      FdeStore.Fde owner,
      SwitchChannels.Channel channel) {
    return switch (outcome) {
      case MADE -> {
        say.accept(
            "Workspace "
                + conversion.workspace()
                + " of "
                + conversion.project()
                + " is now a private thread of "
                + owner.handle()
                + " in channel "
                + channel.name()
                + ".");
        yield Step.MADE;
      }
      case SWITCHED -> Step.NONE;
      case NO_CHANNEL -> Step.WAITING;
      case NOT_A_MEMBER -> {
        say.accept(
            left(conversion.workspace(), conversion.project())
                + "its owner "
                + owner.handle()
                + " is not a member of channel "
                + channel.name()
                + ".");
        yield Step.NONE;
      }
    };
  }

  /**
   * Whether {@code now}, read under its lock, is the workspace {@code listed} said: the same
   * workspace, as whole, made at the same time (not deleted and made again under its name), of the
   * same owner, and still no thread's own computer.
   */
  private static boolean same(BoxInstances.Instance listed, BoxInstances.Instance now) {
    return now.kind().equals(listed.kind())
        && madeAt(now).equals(madeAt(listed))
        && now.key(BoxInstances.OWNER_ID_KEY).equals(listed.key(BoxInstances.OWNER_ID_KEY))
        && now.key(BoxInstances.THREAD_KEY).isEmpty();
  }

  /**
   * When {@code instance} was made: Sail's own stamp, in milliseconds, which every workspace Sail
   * made carries ({@link Workspaces#CREATED_KEY}), else when Incus says it created it; empty when
   * neither says anything it reads.
   */
  static Optional<Instant> madeAt(BoxInstances.Instance instance) {
    var stamped = instance.key(Workspaces.CREATED_KEY).filter(MILLIS.asMatchPredicate());
    if (stamped.isPresent()) {
      return Optional.of(Instant.ofEpochMilli(Long.parseLong(stamped.get())));
    }
    try {
      return Optional.ofNullable(instance.createdAt())
          .map(at -> OffsetDateTime.parse(at).toInstant());
    } catch (DateTimeParseException unread) {
      return Optional.empty();
    }
  }

  private static String left(String workspace, String project) {
    return "Workspace " + workspace + " of " + project + " stays as it is: ";
  }
}
