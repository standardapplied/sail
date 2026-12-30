/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import ai.singlr.sail.common.Strings;
import java.util.LinkedHashMap;
import java.util.Map;

public record FieldError(String field, String message, String remedy) implements Mappable {

  public FieldError {
    remedy = Strings.isBlank(remedy) ? null : remedy.trim();
  }

  public FieldError(String field, String message) {
    this(field, message, null);
  }

  public static FieldError of(String field, String message) {
    return new FieldError(field, message, null);
  }

  public static FieldError of(String field, String message, String remedy) {
    return new FieldError(field, message, remedy);
  }

  @Override
  public Map<String, Object> toMap() {
    var m = new LinkedHashMap<String, Object>();
    m.put("field", field);
    m.put("message", message);
    if (remedy != null) {
      m.put("remedy", remedy);
    }
    return m;
  }
}
