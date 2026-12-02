package com.kiwi.tracker.sync.api.resource;

import com.kiwi.tracker.sync.api.dto.SyncDtos.CalibrationProfileResponse;
import com.kiwi.tracker.sync.api.dto.SyncDtos.CalibrationProfileUpsertRequest;
import com.kiwi.tracker.sync.service.CloudSyncService;
import io.quarkus.security.Authenticated;
import io.smallrye.common.annotation.RunOnVirtualThread;
import jakarta.inject.Inject;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotNull;
import jakarta.ws.rs.Consumes;
import jakarta.ws.rs.GET;
import jakarta.ws.rs.HeaderParam;
import jakarta.ws.rs.PUT;
import jakarta.ws.rs.Path;
import jakarta.ws.rs.PathParam;
import jakarta.ws.rs.Produces;
import jakarta.ws.rs.core.MediaType;
import java.util.List;
import org.jboss.resteasy.reactive.RestResponse;

@Path("/api/v1/calibration-profiles")
@Produces(MediaType.APPLICATION_JSON)
@Consumes(MediaType.APPLICATION_JSON)
@RunOnVirtualThread
public class CalibrationProfileResource {

    @Inject
    CloudSyncService syncService;

    @GET
    public List<CalibrationProfileResponse> listCalibrationProfiles() {
        return syncService.listCalibrationProfiles();
    }

    @PUT
    @Path("/{modelCode}")
    @Authenticated
    public RestResponse<CalibrationProfileResponse> upsertCalibrationProfile(
            @PathParam("modelCode") String modelCode,
            @HeaderParam("Idempotency-Key") String idempotencyKey,
            @Valid @NotNull CalibrationProfileUpsertRequest request
    ) {
        var outcome = syncService.upsertCalibrationProfile(modelCode, idempotencyKey, request);
        return RestResponse.ok(outcome.body());
    }
}
