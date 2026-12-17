/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.pty;

import ai.singlr.sail.common.Remedy;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.ArrayList;

/** Wire codec for {@link Remedy} parts carried on {@code Err} and {@code TicketRefused} frames. */
final class PtyRemedyWire {

  private PtyRemedyWire() {}

  static void encode(PtyWire.Writer out, Remedy remedy) {
    out.i32(remedy.parts().size());
    for (var part : remedy.parts()) {
      switch (part) {
        case Remedy.Words words -> out.bool(false).string(words.text());
        case Remedy.Command command ->
            out.bool(true)
                .string(command.runs().name())
                .string(command.verb())
                .stringList(command.args());
      }
    }
  }

  static Remedy decode(ByteBuffer in) throws IOException {
    var count = PtyWire.bounded(in);
    var parts = new ArrayList<Remedy.Part>(count);
    for (var i = 0; i < count; i++) {
      var kind = in.get();
      parts.add(
          switch (kind) {
            case 0 -> new Remedy.Words(PtyWire.string(in));
            case 1 -> command(in);
            default ->
                throw new IOException("Corrupt pty frame: a refusal part of kind " + kind + ".");
          });
    }
    return new Remedy(parts);
  }

  private static Remedy.Command command(ByteBuffer in) throws IOException {
    var runs = PtyWire.string(in);
    var verb = PtyWire.string(in);
    var args = PtyWire.stringList(in);
    try {
      return new Remedy.Command(Remedy.Runs.valueOf(runs), verb, args);
    } catch (IllegalArgumentException corrupt) {
      throw new IOException(
          "Corrupt pty frame: a refusal names a command '" + verb + "' run by '" + runs + "'.");
    }
  }
}
