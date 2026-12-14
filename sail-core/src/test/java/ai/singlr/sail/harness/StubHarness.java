/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.harness;

import ai.singlr.sail.common.Remedy;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.OptionalInt;

/**
 * A harness that is none of the ones sail ships, for proving what holds of any harness: it has a
 * name and the port its login needs forwarded (or none), and answers everything else plainly.
 */
public record StubHarness(String yamlName, OptionalInt loginTunnelPort) implements Harness {

  public StubHarness {
    Objects.requireNonNull(loginTunnelPort, "loginTunnelPort");
  }

  /** A harness named {@code yamlName} logging in through {@code loginTunnelPort}. */
  public static StubHarness loggingInThrough(String yamlName, OptionalInt loginTunnelPort) {
    return new StubHarness(yamlName, loginTunnelPort);
  }

  @Override
  public String binaryName() {
    return yamlName;
  }

  @Override
  public String displayName() {
    return yamlName;
  }

  @Override
  public String installCommand() {
    return "install " + yamlName;
  }

  @Override
  public String skillsDir() {
    return "." + yamlName + "/skills/";
  }

  @Override
  public List<Mode> modes() {
    return List.of(new Mode("default", "Its own", "Uses its default mode.", "", false));
  }

  @Override
  public List<LoginKind> loginKinds() {
    return List.of(
        new LoginKind(
            "api-key",
            yamlName.toUpperCase().replace('-', '_') + "_KEY",
            "key",
            Remedy.NONE,
            new LinkedHashMap<>()));
  }

  @Override
  public SignIn signIn() {
    return new SignIn(
        "Your account",
        Remedy.of("Sign in inside"),
        Remedy.NONE,
        "stub login",
        "stub status",
        1,
        Remedy.of("Sign in here."),
        List.of("stub.example"));
  }

  @Override
  public Optional<String> interactiveTip() {
    return Optional.empty();
  }
}
