/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.engine;

import ai.singlr.sail.api.ApiException;
import ai.singlr.sail.api.ErrorCode;
import ai.singlr.sail.common.Remedy;
import ai.singlr.sail.common.Strings;
import ai.singlr.sail.identity.Actor;
import ai.singlr.sail.identity.RoleRule;
import ai.singlr.sail.store.FdeStore;

/** The operator of this box's root CLI, resolved in one place for every command that acts as it. */
public final class CliOperator {

  private CliOperator() {}

  /** The operator this box's handle and roster name; a null roster is none kept yet. */
  public static Actor of(String handle, FdeStore roster) {
    var roles = new RoleRule(() -> handle, roster);
    return roles.principal(RoleRule.Credential.box()).orElseThrow(() -> refusal(roles));
  }

  public static ApiException refusal(RoleRule roles) {
    return unplaced(roles.boxFde().orElse(null));
  }

  public static ApiException unplaced(String handle) {
    if (Strings.isBlank(handle)) {
      return new ApiException(
          ErrorCode.CONFLICT,
          "This box names no FDE of its own, so it cannot tell what you may do.",
          Remedy.of("Name it with '", Remedy.sail("host config set handle", "<you>"), "'."));
    }
    return new ApiException(
        ErrorCode.CONFLICT,
        "This box does not know its FDE's role ('"
            + handle
            + "'), so it cannot tell what you may do.",
        Remedy.of("Re-enable or enroll '", handle, "' on this box."));
  }
}
