package com.kiwi.tracker.sync.api.error;

import com.kiwi.tracker.sync.api.dto.SyncDtos.ProblemDetails;
import com.kiwi.tracker.sync.api.dto.SyncDtos.ValidationFieldError;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.SpanContext;
import io.quarkus.security.ForbiddenException;
import io.quarkus.security.UnauthorizedException;
import jakarta.validation.ConstraintViolationException;
import jakarta.ws.rs.WebApplicationException;
import jakarta.ws.rs.core.Context;
import jakarta.ws.rs.core.HttpHeaders;
import jakarta.ws.rs.core.MediaType;
import jakarta.ws.rs.core.Response;
import jakarta.ws.rs.core.UriInfo;
import java.net.URI;
import java.util.List;
import java.util.UUID;
import org.jboss.resteasy.reactive.server.ServerExceptionMapper;

public class Rfc9457ExceptionMapper {

    public static final MediaType PROBLEM_JSON = new MediaType("application", "problem+json");
    private static final String PROBLEM_BASE_URI = "https://pulsefind.kiwi/problems/";

    @Context
    UriInfo uriInfo;

    @Context
    HttpHeaders httpHeaders;

    @ServerExceptionMapper
    public Response handleProblemException(ProblemException ex) {
        return buildProblemResponse(
                ex.typeSlug(),
                ex.title(),
                ex.status(),
                ex.getMessage(),
                null
        );
    }

    @ServerExceptionMapper
    public Response handleConstraintViolation(ConstraintViolationException ex) {
        List<ValidationFieldError> fieldErrors = ex.getConstraintViolations().stream()
                .map(v -> new ValidationFieldError(v.getPropertyPath().toString(), v.getMessage()))
                .toList();
        return buildProblemResponse(
                "validation-error",
                "Unprocessable Entity",
                422,
                "Les paramètres fournis ne respectent pas les contraintes physiques ou contractuelles.",
                fieldErrors
        );
    }

    @ServerExceptionMapper
    public Response handleUnauthorized(UnauthorizedException ex) {
        return buildProblemResponse(
                "unauthorized",
                "Unauthorized",
                Response.Status.UNAUTHORIZED.getStatusCode(),
                "Jeton OIDC/JWT Bearer requis ou signature invalide.",
                null
        );
    }

    @ServerExceptionMapper
    public Response handleForbidden(ForbiddenException ex) {
        return buildProblemResponse(
                "forbidden",
                "Forbidden",
                Response.Status.FORBIDDEN.getStatusCode(),
                "Droits insuffisants pour exécuter cette mutation.",
                null
        );
    }

    @ServerExceptionMapper
    public Response handleWebApplication(WebApplicationException ex) {
        int status = ex.getResponse() != null ? ex.getResponse().getStatus() : 400;
        String title = Response.Status.fromStatusCode(status) != null
                ? Response.Status.fromStatusCode(status).getReasonPhrase()
                : "HTTP Error";
        return buildProblemResponse(
                "http-" + status,
                title,
                status,
                ex.getMessage() != null ? ex.getMessage() : "Requête HTTP invalide.",
                null
        );
    }

    @ServerExceptionMapper
    public Response handleUnexpected(Throwable ex) {
        return buildProblemResponse(
                "internal-error",
                "Internal Server Error",
                Response.Status.INTERNAL_SERVER_ERROR.getStatusCode(),
                "Une erreur interne est survenue lors du traitement de la requête.",
                null
        );
    }

    private Response buildProblemResponse(
            String slug,
            String title,
            int status,
            String detail,
            List<ValidationFieldError> errors
    ) {
        String instance = uriInfo != null && uriInfo.getRequestUri() != null
                ? uriInfo.getRequestUri().getPath()
                : "/api/v1";
        String traceId = resolveTraceId();
        ProblemDetails payload = new ProblemDetails(
                URI.create(PROBLEM_BASE_URI + slug).toString(),
                title,
                status,
                detail,
                instance,
                traceId,
                errors
        );
        return Response.status(status)
                .type(PROBLEM_JSON)
                .entity(payload)
                .build();
    }

    private String resolveTraceId() {
        SpanContext spanContext = Span.current().getSpanContext();
        if (spanContext != null && spanContext.isValid()) {
            return spanContext.getTraceId();
        }
        if (httpHeaders != null) {
            String traceparent = httpHeaders.getHeaderString("traceparent");
            if (traceparent != null) {
                String[] parts = traceparent.split("-");
                if (parts.length == 4 && parts[1].length() == 32) {
                    return parts[1];
                }
            }
        }
        return UUID.randomUUID().toString().replace("-", "");
    }
}
