package com.kiwi.tracker.sync.api.resource;

import com.kiwi.tracker.sync.api.dto.SyncDtos.SightingUpsertRequest;
import com.kiwi.tracker.sync.api.dto.SyncDtos.TrackerRegistrationRequest;
import com.kiwi.tracker.sync.api.dto.SyncDtos.TrackerResponse;
import com.kiwi.tracker.sync.service.CloudSyncService;
import com.kiwi.tracker.sync.service.CloudSyncService.MutationOutcome;
import io.quarkus.security.Authenticated;
import io.smallrye.common.annotation.RunOnVirtualThread;
import jakarta.inject.Inject;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotNull;
import jakarta.ws.rs.Consumes;
import jakarta.ws.rs.GET;
import jakarta.ws.rs.HeaderParam;
import jakarta.ws.rs.POST;
import jakarta.ws.rs.PUT;
import jakarta.ws.rs.Path;
import jakarta.ws.rs.PathParam;
import jakarta.ws.rs.Produces;
import jakarta.ws.rs.core.MediaType;
import jakarta.ws.rs.core.Response;
import java.util.List;
import java.util.UUID;
import org.jboss.resteasy.reactive.RestResponse;

@Path("/api/v1/trackers")
@Produces(MediaType.APPLICATION_JSON)
@Consumes(MediaType.APPLICATION_JSON)
@RunOnVirtualThread
public class TrackerResource {

    @Inject
    CloudSyncService syncService;

    @GET
    public List<TrackerResponse> listTrackers() {
        return syncService.listTrackers();
    }

    @POST
    @Authenticated
    public RestResponse<TrackerResponse> registerTracker(
            @HeaderParam("Idempotency-Key") String idempotencyKey,
            @Valid @NotNull TrackerRegistrationRequest request
    ) {
        MutationOutcome<TrackerResponse> outcome = syncService.registerTracker(idempotencyKey, request);
        Response.Status status = outcome.replayed() ? Response.Status.OK : Response.Status.CREATED;
        return RestResponse.status(status, outcome.body());
    }

    @PUT
    @Path("/{trackerId}/last-sighting")
    @Authenticated
    public RestResponse<TrackerResponse> upsertLastSighting(
            @PathParam("trackerId") UUID trackerId,
            @HeaderParam("Idempotency-Key") String idempotencyKey,
            @Valid @NotNull SightingUpsertRequest request
    ) {
        MutationOutcome<TrackerResponse> outcome = syncService.upsertSighting(trackerId, idempotencyKey, request);
        return RestResponse.ok(outcome.body());
    }
}
