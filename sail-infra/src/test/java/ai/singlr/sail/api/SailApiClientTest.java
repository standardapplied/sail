/*
 * Copyright (c) 2026 Standard Applied Intelligence Labs
 * SPDX-License-Identifier: MIT
 */

package ai.singlr.sail.api;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

class SailApiClientTest {

  @TempDir Path tempDir;

  private ApiTestServer fixture;
  private SailApiClient client;
  private Path missingConfig;

  @BeforeEach
  void setUp() throws Exception {
    fixture = ApiTestServer.start(tempDir, new TestOperations());
    client = new SailApiClient("http://127.0.0.1:" + fixture.port(), fixture.token());
    missingConfig = tempDir.resolve("missing-config.yaml");
  }

  @AfterEach
  void tearDown() {
    if (client != null) client.close();
    if (fixture != null) fixture.close();
  }

  @Test
  void getHealth() throws IOException {
    var result = client.get("/v1/health");
    assertEquals("ok", result.get("status"));
  }

  @Test
  void getProjects() throws IOException {
    var result = client.get("/v1/projects");
    assertNotNull(result.get("projects"));
  }

  @Test
  void postCreateProject() throws IOException {
    var body = new LinkedHashMap<String, Object>();
    body.put("name", "acme");
    var result = client.post("/v1/projects", body);
    assertNotNull(result.get("definition"));
  }

  @Test
  void putProjectSection() throws IOException {
    var body = new LinkedHashMap<String, Object>();
    body.put("value", "ubuntu:24.04");
    var result = client.put("/v1/projects/acme/definition/image", body);
    assertNotNull(result.get("definition"));
  }

  @Test
  void deleteWorkspace() throws IOException {
    var result = client.delete("/v1/projects/acme/workspaces/try");
    assertEquals("deleted", result.get("change"));
  }

  @Test
  void invalidTokenThrowsIOException() {
    try (var badClient = new SailApiClient("http://127.0.0.1:" + fixture.port(), "wrong-token")) {
      assertThrows(IOException.class, () -> badClient.get("/v1/projects"));
    }
  }

  @Test
  void trailingSlashInBaseUrlIsHandled() throws IOException {
    try (var slashClient =
        new SailApiClient("http://127.0.0.1:" + fixture.port() + "/", fixture.token())) {
      var result = slashClient.get("/v1/health");
      assertEquals("ok", result.get("status"));
    }
  }

  @Test
  void fromConfigThrowsWithoutToken() {
    assertThrows(IOException.class, () -> SailApiClient.fromConfig(missingConfig));
  }

  @Test
  void fromConfigSucceedsWithSystemProperties() throws IOException {
    System.setProperty("SAIL_SERVER", "http://127.0.0.1:" + fixture.port());
    System.setProperty("SAIL_TOKEN", fixture.token());
    try (var fromConfig = SailApiClient.fromConfig(missingConfig)) {
      var result = fromConfig.get("/v1/health");
      assertEquals("ok", result.get("status"));
    } finally {
      System.clearProperty("SAIL_SERVER");
      System.clearProperty("SAIL_TOKEN");
    }
  }

  @Test
  void notFoundReturnsGenericMessageWhenNoErrorField() throws Exception {
    var ops =
        new TestOperations() {
          @Override
          public Result<ProjectResponse> project(String name) {
            return Result.failure(ErrorCode.NOT_FOUND, "Not found.");
          }
        };
    var subDir = Files.createDirectories(tempDir.resolve("not-found"));
    try (var noErrorFixture = ApiTestServer.start(subDir, ops);
        var testClient =
            new SailApiClient(
                "http://127.0.0.1:" + noErrorFixture.port(), noErrorFixture.token())) {
      var ex = assertThrows(IOException.class, () -> testClient.get("/v1/projects/missing"));
      assertTrue(ex.getMessage().contains("Not found"));
    }
  }

  @Test
  void interruptedRequestThrowsIoExceptionAndPreservesInterruptFlag() {
    Thread.currentThread().interrupt();
    try {
      assertThrows(IOException.class, () -> client.get("/v1/health"));
      assertTrue(Thread.currentThread().isInterrupted());
    } finally {
      Thread.interrupted();
    }
  }

  @Test
  void closeIsIdempotent() {
    client.close();
    client.close();
    client = null;
  }
}
