package com.kiwi.tracker.sync.persistence;

import com.kiwi.tracker.sync.api.dto.SyncDtos.LastSightingDto;
import com.kiwi.tracker.sync.api.dto.SyncDtos.SightingSourceMode;
import com.kiwi.tracker.sync.api.dto.SyncDtos.TrackerResponse;
import io.quarkus.hibernate.orm.panache.PanacheEntityBase;
import jakarta.persistence.Column;
import jakarta.persistence.Entity;
import jakarta.persistence.EnumType;
import jakarta.persistence.Enumerated;
import jakarta.persistence.Id;
import jakarta.persistence.Table;
import java.time.Instant;
import java.util.Arrays;
import java.util.List;
import java.util.UUID;

@Entity
@Table(name = "trackers")
public class TrackerEntity extends PanacheEntityBase {

    @Id
    @Column(name = "id", nullable = false)
    public UUID id;

    @Column(name = "label", nullable = false, length = 80)
    public String label;

    @Column(name = "model_code", nullable = false, length = 48)
    public String modelCode;

    @Column(name = "company_id_hex", nullable = false, length = 8)
    public String companyIdHex;

    @Column(name = "payload_type_hex", length = 6)
    public String payloadTypeHex;

    @Column(name = "service_uuids_csv", nullable = false, length = 256)
    public String serviceUuidsCsv;

    @Column(name = "calibrated_tx_power_1m", nullable = false)
    public double calibratedTxPowerAt1m;

    @Column(name = "last_latitude")
    public Double lastLatitude;

    @Column(name = "last_longitude")
    public Double lastLongitude;

    @Column(name = "last_altitude_meters")
    public Double lastAltitudeMeters;

    @Column(name = "last_distance_meters")
    public Double lastDistanceMeters;

    @Column(name = "last_confidence")
    public Double lastConfidence;

    @Enumerated(EnumType.STRING)
    @Column(name = "last_source_mode", length = 32)
    public SightingSourceMode lastSourceMode;

    @Column(name = "last_recorded_at")
    public Instant lastRecordedAt;

    @Column(name = "updated_at", nullable = false)
    public Instant updatedAt;

    public TrackerResponse toDto() {
        List<String> services = (serviceUuidsCsv == null || serviceUuidsCsv.isBlank())
                ? List.of()
                : Arrays.stream(serviceUuidsCsv.split(",")).map(String::trim).filter(s -> !s.isEmpty()).toList();

        LastSightingDto sighting = null;
        if (lastLatitude != null && lastLongitude != null && lastConfidence != null && lastRecordedAt != null) {
            sighting = new LastSightingDto(
                    lastLatitude,
                    lastLongitude,
                    lastAltitudeMeters,
                    lastDistanceMeters,
                    lastConfidence,
                    lastSourceMode != null ? lastSourceMode : SightingSourceMode.AR_PRECISION_LOCK,
                    lastRecordedAt
            );
        }

        return new TrackerResponse(
                id,
                label,
                modelCode,
                companyIdHex,
                payloadTypeHex,
                services,
                calibratedTxPowerAt1m,
                sighting,
                updatedAt
        );
    }
}
