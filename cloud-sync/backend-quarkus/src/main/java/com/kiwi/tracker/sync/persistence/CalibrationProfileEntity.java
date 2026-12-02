package com.kiwi.tracker.sync.persistence;

import com.kiwi.tracker.sync.api.dto.SyncDtos.CalibrationProfileResponse;
import io.quarkus.hibernate.orm.panache.PanacheEntityBase;
import jakarta.persistence.Column;
import jakarta.persistence.Entity;
import jakarta.persistence.Id;
import jakarta.persistence.Table;
import java.time.Instant;

@Entity
@Table(name = "calibration_profiles")
public class CalibrationProfileEntity extends PanacheEntityBase {

    @Id
    @Column(name = "model_code", nullable = false, length = 48)
    public String modelCode;

    @Column(name = "display_name", nullable = false, length = 80)
    public String displayName;

    @Column(name = "tx_power_at_1m", nullable = false)
    public double txPowerAt1m;

    @Column(name = "path_loss_exponent", nullable = false)
    public double pathLossExponent;

    @Column(name = "rf_sigma", nullable = false)
    public double rfSigma;

    @Column(name = "updated_at", nullable = false)
    public Instant updatedAt;

    public CalibrationProfileResponse toDto() {
        return new CalibrationProfileResponse(
                modelCode,
                displayName,
                txPowerAt1m,
                pathLossExponent,
                rfSigma,
                updatedAt
        );
    }
}
