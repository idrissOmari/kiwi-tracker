package com.kiwi.tracker.sync;

import static io.restassured.RestAssured.given;
import static org.hamcrest.Matchers.containsString;
import static org.hamcrest.Matchers.equalTo;
import static org.hamcrest.Matchers.greaterThanOrEqualTo;
import static org.hamcrest.Matchers.notNullValue;

import io.quarkus.test.common.QuarkusTestResource;
import io.quarkus.test.junit.QuarkusTest;
import io.restassured.http.ContentType;
import java.time.Instant;
import java.util.Map;
import java.util.UUID;
import org.junit.jupiter.api.Test;

@QuarkusTest
@QuarkusTestResource(EphemeralJwtKeyResource.class)
class TrackerCloudSyncResourceTest {

    @Test
    void listsDefaultSeededCalibrationProfile() {
        given()
                .header("traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01")
                .when()
                .get("/api/v1/calibration-profiles")
                .then()
                .statusCode(200)
                .contentType(ContentType.JSON)
                .body("size()", greaterThanOrEqualTo(1))
                .body("[0].modelCode", equalTo("UGREEN-FINETRACK-V1"))
                .body("[0].txPowerAt1m", equalTo(-59.0f));
    }

    @Test
    void rejectsUnauthenticatedMutationsWithRfc9457ProblemDetails() {
        given()
                .contentType(ContentType.JSON)
                .header("Idempotency-Key", UUID.randomUUID().toString())
                .header("traceparent", "00-aaaa2f3577b34da6a3ce929d0e0ebbbb-00f067aa0ba902b7-01")
                .body(Map.of(
                        "label", "Clés Non Autorisées",
                        "modelCode", "UGREEN-FINETRACK-V1",
                        "companyIdHex", "0x004C",
                        "calibratedTxPowerAt1m", -59.0
                ))
                .when()
                .post("/api/v1/trackers")
                .then()
                .statusCode(401)
                .contentType(containsString("application/problem+json"))
                .body("type", equalTo("https://pulsefind.kiwi/problems/unauthorized"))
                .body("title", equalTo("Unauthorized"))
                .body("status", equalTo(401))
                .body("instance", equalTo("/api/v1/trackers"))
                .body("traceId", notNullValue());
    }

    @Test
    void registersTrackerIdempotentlyAndDetectsConflictingIdempotencyReuse() {
        String jwt = EphemeralJwtKeyResource.issueValidBearerToken("kiwi-owner");
        String idempotencyKey = UUID.randomUUID().toString();

        Map<String, Object> payload = Map.of(
                "label", "Sac à dos UGREEN",
                "modelCode", "UGREEN-FINETRACK-V1",
                "companyIdHex", "0x004C",
                "payloadTypeHex", "0x12",
                "calibratedTxPowerAt1m", -59.0
        );

        // 1. First POST creates resource (201 Created)
        String createdId = given()
                .auth().oauth2(jwt)
                .contentType(ContentType.JSON)
                .header("Idempotency-Key", idempotencyKey)
                .header("traceparent", "00-11112f3577b34da6a3ce929d0e0e2222-00f067aa0ba902b7-01")
                .body(payload)
                .when()
                .post("/api/v1/trackers")
                .then()
                .statusCode(201)
                .body("id", notNullValue())
                .body("label", equalTo("Sac à dos UGREEN"))
                .extract()
                .path("id");

        // 2. Exact retry with same Idempotency-Key replays cached body (200 OK, same UUID)
        given()
                .auth().oauth2(jwt)
                .contentType(ContentType.JSON)
                .header("Idempotency-Key", idempotencyKey)
                .body(payload)
                .when()
                .post("/api/v1/trackers")
                .then()
                .statusCode(200)
                .body("id", equalTo(createdId));

        // 3. Reusing the same Idempotency-Key with mutated payload returns 409 ProblemDetails
        given()
                .auth().oauth2(jwt)
                .contentType(ContentType.JSON)
                .header("Idempotency-Key", idempotencyKey)
                .body(Map.of(
                        "label", "Autre Tracker Différent",
                        "modelCode", "UGREEN-FINETRACK-V1",
                        "companyIdHex", "0x004C",
                        "calibratedTxPowerAt1m", -61.0
                ))
                .when()
                .post("/api/v1/trackers")
                .then()
                .statusCode(409)
                .contentType(containsString("application/problem+json"))
                .body("type", equalTo("https://pulsefind.kiwi/problems/idempotency-conflict"))
                .body("status", equalTo(409));

        // 4. Synchronize hybrid GPS/AR sighting via PUT /last-sighting
        given()
                .auth().oauth2(jwt)
                .contentType(ContentType.JSON)
                .header("Idempotency-Key", UUID.randomUUID().toString())
                .body(Map.of(
                        "latitude", 48.8566,
                        "longitude", 2.3522,
                        "distanceMeters", 1.15,
                        "confidence", 0.84,
                        "sourceMode", "AR_PRECISION_LOCK",
                        "recordedAt", Instant.parse("2026-12-02T22:30:00Z").toString()
                ))
                .when()
                .put("/api/v1/trackers/{id}/last-sighting", createdId)
                .then()
                .statusCode(200)
                .body("lastSighting.latitude", equalTo(48.8566f))
                .body("lastSighting.confidence", equalTo(0.84f))
                .body("lastSighting.sourceMode", equalTo("AR_PRECISION_LOCK"));
    }

    @Test
    void returnsRfc9457ValidationProblemOnOutOfBoundsCalibrationProfile() {
        String jwt = EphemeralJwtKeyResource.issueValidBearerToken("rf-engineer");

        given()
                .auth().oauth2(jwt)
                .contentType(ContentType.JSON)
                .header("Idempotency-Key", UUID.randomUUID().toString())
                .body(Map.of(
                        "displayName", "Profil RF Invalide",
                        "txPowerAt1m", 12.0,
                        "pathLossExponent", 2.6,
                        "rfSigma", 4.5
                ))
                .when()
                .put("/api/v1/calibration-profiles/UGREEN-FINETRACK-V1")
                .then()
                .statusCode(422)
                .contentType(containsString("application/problem+json"))
                .body("type", equalTo("https://pulsefind.kiwi/problems/validation-error"))
                .body("status", equalTo(422))
                .body("errors.size()", greaterThanOrEqualTo(1))
                .body("traceId", notNullValue());
    }
}
