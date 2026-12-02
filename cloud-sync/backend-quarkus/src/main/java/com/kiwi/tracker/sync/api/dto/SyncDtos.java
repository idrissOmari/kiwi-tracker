package com.kiwi.tracker.sync.api.dto;

import com.fasterxml.jackson.annotation.JsonInclude;
import jakarta.validation.constraints.DecimalMax;
import jakarta.validation.constraints.DecimalMin;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Pattern;
import jakarta.validation.constraints.Size;
import java.time.Instant;
import java.util.List;
import java.util.UUID;

public final class SyncDtos {

    private SyncDtos() {}

    public enum SightingSourceMode {
        GPS_MACRO,
        BLE_CALIBRATION,
        AR_PRECISION_LOCK
    }

    public record TrackerRegistrationRequest(
            @NotBlank @Size(min = 1, max = 80) String label,
            @NotBlank @Pattern(regexp = "^[A-Z0-9_-]{3,48}$") String modelCode,
            @NotBlank @Pattern(regexp = "^0x[0-9A-Fa-f]{4}$") String companyIdHex,
            @Pattern(regexp = "^0x[0-9A-Fa-f]{2}$") String payloadTypeHex,
            List<String> serviceUuids,
            @NotNull @DecimalMin("-90.0") @DecimalMax("-20.0") Double calibratedTxPowerAt1m
    ) {}

    public record SightingUpsertRequest(
            @NotNull @DecimalMin("-90.0") @DecimalMax("90.0") Double latitude,
            @NotNull @DecimalMin("-180.0") @DecimalMax("180.0") Double longitude,
            Double altitudeMeters,
            @DecimalMin("0.0") Double distanceMeters,
            @NotNull @DecimalMin("0.0") @DecimalMax("1.0") Double confidence,
            SightingSourceMode sourceMode,
            @NotNull Instant recordedAt
    ) {}

    public record LastSightingDto(
            double latitude,
            double longitude,
            Double altitudeMeters,
            Double distanceMeters,
            double confidence,
            SightingSourceMode sourceMode,
            Instant recordedAt
    ) {}

    public record TrackerResponse(
            UUID id,
            String label,
            String modelCode,
            String companyIdHex,
            String payloadTypeHex,
            List<String> serviceUuids,
            double calibratedTxPowerAt1m,
            LastSightingDto lastSighting,
            Instant updatedAt
    ) {}

    public record CalibrationProfileUpsertRequest(
            @NotBlank @Size(min = 2, max = 80) String displayName,
            @NotNull @DecimalMin("-90.0") @DecimalMax("-20.0") Double txPowerAt1m,
            @NotNull @DecimalMin("1.5") @DecimalMax("5.0") Double pathLossExponent,
            @NotNull @DecimalMin("1.0") @DecimalMax("12.0") Double rfSigma
    ) {}

    public record CalibrationProfileResponse(
            String modelCode,
            String displayName,
            double txPowerAt1m,
            double pathLossExponent,
            double rfSigma,
            Instant updatedAt
    ) {}

    public record ValidationFieldError(
            String field,
            String message
    ) {}

    @JsonInclude(JsonInclude.Include.NON_NULL)
    public record ProblemDetails(
            String type,
            String title,
            int status,
            String detail,
            String instance,
            String traceId,
            List<ValidationFieldError> errors
    ) {}
}
