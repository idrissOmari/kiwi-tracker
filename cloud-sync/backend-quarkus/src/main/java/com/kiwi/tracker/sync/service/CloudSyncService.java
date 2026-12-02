package com.kiwi.tracker.sync.service;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.kiwi.tracker.sync.api.dto.SyncDtos.CalibrationProfileResponse;
import com.kiwi.tracker.sync.api.dto.SyncDtos.CalibrationProfileUpsertRequest;
import com.kiwi.tracker.sync.api.dto.SyncDtos.SightingSourceMode;
import com.kiwi.tracker.sync.api.dto.SyncDtos.SightingUpsertRequest;
import com.kiwi.tracker.sync.api.dto.SyncDtos.TrackerRegistrationRequest;
import com.kiwi.tracker.sync.api.dto.SyncDtos.TrackerResponse;
import com.kiwi.tracker.sync.api.error.ProblemException;
import com.kiwi.tracker.sync.persistence.CalibrationProfileEntity;
import com.kiwi.tracker.sync.persistence.IdempotencyRecordEntity;
import com.kiwi.tracker.sync.persistence.TrackerEntity;
import io.quarkus.panache.common.Sort;
import io.quarkus.runtime.StartupEvent;
import jakarta.enterprise.context.ApplicationScoped;
import jakarta.enterprise.event.Observes;
import jakarta.inject.Inject;
import jakarta.transaction.Transactional;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Instant;
import java.util.HexFormat;
import java.util.List;
import java.util.UUID;
import java.util.function.Supplier;

@ApplicationScoped
public class CloudSyncService {

    public record MutationOutcome<T>(T body, boolean replayed) {}

    @Inject
    ObjectMapper objectMapper;

    @Transactional
    void seedDefaultCalibrationProfile(@Observes StartupEvent event) {
        if (CalibrationProfileEntity.findById("UGREEN-FINETRACK-V1") == null) {
            CalibrationProfileEntity profile = new CalibrationProfileEntity();
            profile.modelCode = "UGREEN-FINETRACK-V1";
            profile.displayName = "UGREEN FineTrack Indoor Standard";
            profile.txPowerAt1m = -59.0;
            profile.pathLossExponent = 2.6;
            profile.rfSigma = 4.5;
            profile.updatedAt = Instant.now();
            profile.persist();
        }
    }

    @Transactional
    public List<TrackerResponse> listTrackers() {
        return TrackerEntity.<TrackerEntity>listAll(Sort.descending("updatedAt"))
                .stream()
                .map(TrackerEntity::toDto)
                .toList();
    }

    @Transactional
    public MutationOutcome<TrackerResponse> registerTracker(String rawIdempotencyKey, TrackerRegistrationRequest req) {
        UUID idemKey = parseIdempotencyKey(rawIdempotencyKey);
        return executeIdempotent(idemKey, "POST:/api/v1/trackers", req, TrackerResponse.class, () -> {
            TrackerEntity entity = new TrackerEntity();
            entity.id = UUID.randomUUID();
            entity.label = req.label().trim();
            entity.modelCode = req.modelCode();
            entity.companyIdHex = req.companyIdHex().toUpperCase();
            entity.payloadTypeHex = req.payloadTypeHex();
            List<String> services = (req.serviceUuids() == null || req.serviceUuids().isEmpty())
                    ? List.of("FD44")
                    : req.serviceUuids();
            entity.serviceUuidsCsv = String.join(",", services);
            entity.calibratedTxPowerAt1m = req.calibratedTxPowerAt1m();
            entity.updatedAt = Instant.now();
            entity.persist();
            return entity.toDto();
        });
    }

    @Transactional
    public MutationOutcome<TrackerResponse> upsertSighting(
            UUID trackerId,
            String rawIdempotencyKey,
            SightingUpsertRequest req
    ) {
        UUID idemKey = parseIdempotencyKey(rawIdempotencyKey);
        String scope = "PUT:/api/v1/trackers/" + trackerId + "/last-sighting";
        return executeIdempotent(idemKey, scope, req, TrackerResponse.class, () -> {
            TrackerEntity entity = TrackerEntity.findById(trackerId);
            if (entity == null) {
                throw ProblemException.notFound("Aucun tracker enregistré avec l'identifiant " + trackerId + ".");
            }
            entity.lastLatitude = req.latitude();
            entity.lastLongitude = req.longitude();
            entity.lastAltitudeMeters = req.altitudeMeters();
            entity.lastDistanceMeters = req.distanceMeters();
            entity.lastConfidence = req.confidence();
            entity.lastSourceMode = req.sourceMode() != null ? req.sourceMode() : SightingSourceMode.AR_PRECISION_LOCK;
            entity.lastRecordedAt = req.recordedAt();
            entity.updatedAt = Instant.now();
            return entity.toDto();
        });
    }

    @Transactional
    public List<CalibrationProfileResponse> listCalibrationProfiles() {
        return CalibrationProfileEntity.<CalibrationProfileEntity>listAll(Sort.ascending("modelCode"))
                .stream()
                .map(CalibrationProfileEntity::toDto)
                .toList();
    }

    @Transactional
    public MutationOutcome<CalibrationProfileResponse> upsertCalibrationProfile(
            String modelCode,
            String rawIdempotencyKey,
            CalibrationProfileUpsertRequest req
    ) {
        if (modelCode == null || !modelCode.matches("^[A-Z0-9_-]{3,48}$")) {
            throw ProblemException.badRequest("Le code modèle doit respecter le motif ^[A-Z0-9_-]{3,48}$.");
        }
        UUID idemKey = parseIdempotencyKey(rawIdempotencyKey);
        String scope = "PUT:/api/v1/calibration-profiles/" + modelCode;
        return executeIdempotent(idemKey, scope, req, CalibrationProfileResponse.class, () -> {
            CalibrationProfileEntity entity = CalibrationProfileEntity.findById(modelCode);
            if (entity == null) {
                entity = new CalibrationProfileEntity();
                entity.modelCode = modelCode;
                entity.displayName = req.displayName().trim();
                entity.txPowerAt1m = req.txPowerAt1m();
                entity.pathLossExponent = req.pathLossExponent();
                entity.rfSigma = req.rfSigma();
                entity.updatedAt = Instant.now();
                entity.persist();
            } else {
                entity.displayName = req.displayName().trim();
                entity.txPowerAt1m = req.txPowerAt1m();
                entity.pathLossExponent = req.pathLossExponent();
                entity.rfSigma = req.rfSigma();
                entity.updatedAt = Instant.now();
            }
            return entity.toDto();
        });
    }

    private UUID parseIdempotencyKey(String headerValue) {
        if (headerValue == null || headerValue.isBlank()) {
            throw ProblemException.badRequest("L'en-tête obligatoire Idempotency-Key (UUID v4) est absent.");
        }
        try {
            return UUID.fromString(headerValue.trim());
        } catch (IllegalArgumentException ex) {
            throw ProblemException.badRequest("L'en-tête Idempotency-Key doit être un UUID valide.");
        }
    }

    private <T> MutationOutcome<T> executeIdempotent(
            UUID key,
            String operationScope,
            Object requestPayload,
            Class<T> responseType,
            Supplier<T> supplier
    ) {
        String requestHash = computeRequestHash(operationScope, requestPayload);
        IdempotencyRecordEntity existing = IdempotencyRecordEntity.findById(key);
        if (existing != null) {
            if (!existing.operationScope.equals(operationScope) || !existing.requestHash.equals(requestHash)) {
                throw ProblemException.idempotencyConflict(
                        "La clé Idempotency-Key " + key + " a déjà été utilisée avec des paramètres différents."
                );
            }
            try {
                T cached = objectMapper.readValue(existing.responseJson, responseType);
                return new MutationOutcome<>(cached, true);
            } catch (JsonProcessingException ex) {
                throw new IllegalStateException("Unable to deserialize cached idempotent response", ex);
            }
        }

        T freshResponse = supplier.get();
        try {
            IdempotencyRecordEntity record = new IdempotencyRecordEntity();
            record.idempotencyKey = key;
            record.operationScope = operationScope;
            record.requestHash = requestHash;
            record.responseJson = objectMapper.writeValueAsString(freshResponse);
            record.createdAt = Instant.now();
            record.persist();
        } catch (JsonProcessingException ex) {
            throw new IllegalStateException("Unable to serialize idempotent response", ex);
        }
        return new MutationOutcome<>(freshResponse, false);
    }

    private String computeRequestHash(String operationScope, Object payload) {
        try {
            String canonical = operationScope + "|" + objectMapper.writeValueAsString(payload);
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            byte[] hash = digest.digest(canonical.getBytes(StandardCharsets.UTF_8));
            return HexFormat.of().formatHex(hash);
        } catch (NoSuchAlgorithmException | JsonProcessingException ex) {
            throw new IllegalStateException("Failed to hash idempotent payload", ex);
        }
    }
}
