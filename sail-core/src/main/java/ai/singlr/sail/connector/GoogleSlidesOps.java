/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.connector;

import ai.singlr.sail.connector.ConnectorTypes.ConnectorRecord;
import java.net.URI;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Google Slides v1 read and create operations for {@link GoogleWorkspaceProvider}. */
final class GoogleSlidesOps {

  private static final String SLIDES_API = "https://slides.googleapis.com/v1/presentations";
  private static final int MAX_SLIDES = 50;
  private static final int MAX_SLIDE_BODY = 8 * 1024;

  private GoogleSlidesOps() {}

  static void validateSlidesRead(Map<String, Object> args) {
    ConnectorArgs.requireId(args, "presentation_id");
  }

  static void validateSlidesCreate(Map<String, Object> args) {
    ConnectorArgs.requireSingleLine(args, "title", 256);
    parseSlideSpecs(args);
  }

  static Map<String, Object> slidesRead(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var presentationId = ConnectorArgs.requireId(args, "presentation_id");
    var url = SLIDES_API + "/" + ConnectorArgs.encodePathSegment(presentationId);
    var res = api.jsonCall(connector, "GET", URI.create(url), Map.of(), null);
    var slideSummaries = new ArrayList<Map<String, Object>>();
    if (res.get("slides") instanceof List<?> rawSlides) {
      var idx = 1;
      for (var item : rawSlides) {
        if (item instanceof Map<?, ?> slide) {
          slideSummaries.add(GoogleSlidesText.summarizeSlide(idx++, slide));
        }
      }
    }
    var out = new LinkedHashMap<String, Object>();
    out.put("presentation_id", res.getOrDefault("presentationId", presentationId));
    if (res.get("title") != null) {
      out.put("title", res.get("title"));
    }
    out.put("slide_count", slideSummaries.size());
    out.put("slides", slideSummaries);
    out.put(
        "web_url",
        "https://docs.google.com/presentation/d/"
            + ConnectorArgs.encodePathSegment(presentationId)
            + "/edit");
    return out;
  }

  static Map<String, Object> slidesCreate(
      OAuthApiClient api, ConnectorRecord connector, Map<String, Object> args) {
    var title = ConnectorArgs.requireSingleLine(args, "title", 256);
    var specs = parseSlideSpecs(args);
    var created =
        api.jsonCall(connector, "POST", URI.create(SLIDES_API), Map.of(), Map.of("title", title));
    var presentationId =
        created.get("presentationId") instanceof String id && !id.isBlank()
            ? ConnectorArgs.validateId("presentationId", id)
            : null;
    if (presentationId == null) {
      throw new IllegalStateException("Google Slides API did not return a valid presentationId.");
    }
    var slideCount = 1;
    if (!specs.isEmpty()) {
      var requests = buildCreateSlideRequests(created, specs);
      var batchUrl =
          SLIDES_API + "/" + ConnectorArgs.encodePathSegment(presentationId) + ":batchUpdate";
      api.jsonCall(connector, "POST", URI.create(batchUrl), Map.of(), Map.of("requests", requests));
      slideCount = specs.size();
    }
    var out = new LinkedHashMap<String, Object>();
    out.put("presentation_id", presentationId);
    out.put("title", created.getOrDefault("title", title));
    out.put("slide_count", slideCount);
    out.put(
        "web_url",
        "https://docs.google.com/presentation/d/"
            + ConnectorArgs.encodePathSegment(presentationId)
            + "/edit");
    return out;
  }

  private record SlideSpec(String title, String body) {}

  private static List<SlideSpec> parseSlideSpecs(Map<String, Object> args) {
    if (args == null || args.get("slides") == null) {
      return List.of();
    }
    if (!(args.get("slides") instanceof List<?> rawList)) {
      throw new IllegalArgumentException(
          "Argument 'slides' must be an array of {title, body} objects.");
    }
    if (rawList.size() > MAX_SLIDES) {
      throw new IllegalArgumentException(
          "Argument 'slides' exceeds maximum of " + MAX_SLIDES + " slides.");
    }
    var specs = new ArrayList<SlideSpec>(rawList.size());
    for (var item : rawList) {
      if (!(item instanceof Map<?, ?> rawMap)) {
        throw new IllegalArgumentException("Every entry in 'slides' must be an object.");
      }
      @SuppressWarnings("unchecked")
      var map = (Map<String, Object>) rawMap;
      var slideTitle = ConnectorArgs.optionalSingleLine(map, "title", 256);
      var slideBody = ConnectorArgs.optionalString(map, "body", MAX_SLIDE_BODY);
      if (slideTitle == null && slideBody == null) {
        throw new IllegalArgumentException(
            "Each slide entry must specify at least 'title' or 'body'.");
      }
      specs.add(new SlideSpec(slideTitle, slideBody));
    }
    return specs;
  }

  private static List<Map<String, Object>> buildCreateSlideRequests(
      Map<String, Object> created, List<SlideSpec> specs) {
    var requests = new ArrayList<Map<String, Object>>();
    if (created.get("slides") instanceof List<?> initialSlides
        && !initialSlides.isEmpty()
        && initialSlides.getFirst() instanceof Map<?, ?> first
        && first.get("objectId") instanceof String defaultSlideId
        && !defaultSlideId.isBlank()) {
      requests.add(Map.of("deleteObject", Map.of("objectId", defaultSlideId)));
    }
    for (var i = 0; i < specs.size(); i++) {
      var spec = specs.get(i);
      var slideId = "sail_slide_" + i;
      var titleId = "sail_title_" + i;
      var bodyId = "sail_body_" + i;
      var layout = spec.body() == null ? "TITLE_ONLY" : "TITLE_AND_BODY";
      var mappings = new ArrayList<Map<String, Object>>();
      mappings.add(
          Map.of("layoutPlaceholder", Map.of("type", "TITLE", "index", 0), "objectId", titleId));
      if (spec.body() != null) {
        mappings.add(
            Map.of("layoutPlaceholder", Map.of("type", "BODY", "index", 0), "objectId", bodyId));
      }
      requests.add(
          Map.of(
              "createSlide",
              Map.of(
                  "objectId", slideId,
                  "insertionIndex", i,
                  "slideLayoutReference", Map.of("predefinedLayout", layout),
                  "placeholderIdMappings", mappings)));
      if (spec.title() != null) {
        requests.add(Map.of("insertText", Map.of("objectId", titleId, "text", spec.title())));
      }
      if (spec.body() != null) {
        requests.add(Map.of("insertText", Map.of("objectId", bodyId, "text", spec.body())));
      }
    }
    return requests;
  }
}
