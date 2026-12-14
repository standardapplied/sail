/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.identity;

import ai.singlr.sail.common.Strings;
import ai.singlr.sail.store.AuthSessionStore;
import ai.singlr.sail.store.FdeStore;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Supplier;

/**
 * The role a credential that names an FDE acts with: one rule for every door — an API token, a
 * passkey session, the host CLI, the SSH gateway and the terminal. This box's operator, the FDE its
 * handle names, is admin, because they hold root on it. Every other FDE acts with the role the
 * roster gives it. Either way the credential's own role caps it, so no credential acts beyond what
 * it was minted with. An FDE the roster marks disabled is refused, and so is one it does not know,
 * unless it is the operator. A credential that names no FDE acts with the role of the box's FDE.
 * {@link #principal} is the one way in.
 */
public final class RoleRule {

  private final Supplier<String> boxHandle;
  private final FdeStore roster;

  public RoleRule(Supplier<String> boxHandle, FdeStore roster) {
    this.boxHandle = Objects.requireNonNull(boxHandle, "boxHandle");
    this.roster = roster;
  }

  /** What a door's credential code found: whom the credential names and the lane it came in by. */
  public sealed interface Credential {

    /**
     * A person's own credential naming FDE {@code handle}, with their full role, on {@code lane}:
     * the SSH gateway's key, or a login session the door validated and read its FDE for.
     */
    static Credential person(String handle, Actor.Lane lane) {
      return new Person(handle, Role.ADMIN, lane);
    }

    /** An API token bound to FDE {@code handle}, minted with the role {@code minted} names. */
    static Credential token(String handle, String minted) {
      return new Person(handle, Role.fromAttribute(minted), Actor.Lane.API);
    }

    /** The box's own person with their full role, on the CLI lane of its root. */
    static Credential box() {
      return new Box(Role.ADMIN, Actor.Lane.CLI);
    }

    /** The host CLI's API token, minted with the role {@code minted} names: the box's person. */
    static Credential hostToken(String minted) {
      return new Box(Role.fromAttribute(minted), Actor.Lane.API);
    }

    /**
     * An API token bound to no FDE, minted with the role {@code minted} names: it acts as no one,
     * with the role and scope of the box's FDE, and so is never the owner of anything.
     */
    static Credential machine(String minted) {
      return new Machine(Role.fromAttribute(minted));
    }

    /** FDE {@code handle}, whose role {@code cap} caps. */
    record Person(String handle, Role cap, Actor.Lane lane) implements Credential {}

    /** The box's FDE, whose role {@code cap} caps. */
    record Box(Role cap, Actor.Lane lane) implements Credential {}

    /** No FDE, acting with the box's FDE's role, which {@code cap} caps. */
    record Machine(Role cap) implements Credential {}
  }

  /** The FDE a login session was opened for, and the principal it acts as; empty if refused. */
  public record Session(FdeStore.Fde fde, Optional<Actor> principal) {}

  /** What login session {@code token} stands for on {@code lane}. */
  public Optional<Session> session(AuthSessionStore sessions, String token, Actor.Lane lane) {
    return session(sessions.validate(token), lane);
  }

  /** What the validated login session {@code validated} stands for on {@code lane}. */
  public Optional<Session> session(
      Optional<AuthSessionStore.SessionInfo> validated, Actor.Lane lane) {
    return validated
        .flatMap(
            session -> Optional.ofNullable(roster).flatMap(known -> known.byId(session.fdeId())))
        .map(fde -> new Session(fde, principal(Credential.person(fde.handle(), lane))));
  }

  /**
   * The principal {@code credential} stands for: its handle, its role capped by what the credential
   * was minted with, its lane, and its scope; empty when the credential is refused.
   */
  public Optional<Actor> principal(Credential credential) {
    return switch (Objects.requireNonNull(credential, "credential")) {
      case Credential.Person(var handle, var cap, var lane) ->
          Strings.isBlank(handle) ? Optional.empty() : actingFor(handle, handle, cap, lane, null);
      case Credential.Box(var cap, var lane) ->
          actingFor(null, boxFde().orElse(null), cap, lane, null);
      case Credential.Machine(var cap) -> actingFor(null, null, cap, Actor.Lane.API, null);
    };
  }

  private Optional<Actor> actingFor(
      String person, String handle, Role cap, Actor.Lane lane, String owner) {
    var unbound = Strings.isBlank(person);
    var role = unbound ? roleOfUnbound(cap) : roleOf(person, cap);
    var scope = scopeOf(unbound ? boxFde().orElse(null) : person);
    return role.map(granted -> new Actor(handle, granted, lane, owner).withScope(scope));
  }

  private Optional<Role> roleOf(String handle, Role cap) {
    if (Strings.isBlank(handle)) {
      return Optional.empty();
    }
    var fde = roster == null ? Optional.<FdeStore.Fde>empty() : roster.byHandle(handle);
    if (fde.isPresent() && !fde.get().active()) {
      return Optional.empty();
    }
    if (isOperator(handle)) {
      return Optional.of(Role.ADMIN.cappedBy(cap));
    }
    return fde.map(found -> Role.fromAttribute(found.role()).cappedBy(cap));
  }

  private ProjectScope scopeOf(String handle) {
    return roster == null || Strings.isBlank(handle) || isOperator(handle)
        ? ProjectScope.all()
        : roster.scopeOf(handle);
  }

  private Optional<Role> roleOfUnbound(Role cap) {
    var fde = boxFde();
    return fde.isPresent() ? roleOf(fde.get(), cap) : Optional.of(cap);
  }

  /** Whether {@code handle} is a person removed from every project this box holds. */
  public boolean withdrawn(String handle) {
    return roster != null && roster.withdrawn(handle);
  }

  /** The FDE this box is, named by its operator handle; empty when unset. */
  public Optional<String> boxFde() {
    var handle = boxHandle.get();
    return Strings.isBlank(handle) ? Optional.empty() : Optional.of(handle.strip());
  }

  private boolean isOperator(String handle) {
    return boxFde().filter(handle::equals).isPresent();
  }
}
