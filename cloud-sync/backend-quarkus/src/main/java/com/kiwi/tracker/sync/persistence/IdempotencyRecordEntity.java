package com.kiwi.tracker.sync.persistence;

import io.quarkus.hibernate.orm.panache.PanacheEntityBase;
import jakarta.persistence.Column;
import jakarta.persistence.Entity;
import jakarta.persistence.Id;
import jakarta.persistence.Table;
import java.time.Instant;
import java.util.UUID;

@Entity
@Table(name = "idempotency_records")
public class IdempotencyRecordEntity extends PanacheEntityBase {

    @Id
    @Column(name = "idempotency_key", nullable = false)
    public UUID idempotencyKey;

    @Column(name = "operation_scope", nullable = false, length = 128)
    public String operationScope;

    @Column(name = "request_hash", nullable = false, length = 64)
    public String requestHash;

    @Column(name = "response_json", nullable = false, length = 4096)
    public String responseJson;

    @Column(name = "created_at", nullable = false)
    public Instant createdAt;
}
