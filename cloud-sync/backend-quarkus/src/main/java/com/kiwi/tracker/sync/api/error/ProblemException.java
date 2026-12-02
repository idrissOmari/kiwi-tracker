package com.kiwi.tracker.sync.api.error;

public class ProblemException extends RuntimeException {
    private final int status;
    private final String typeSlug;
    private final String title;

    public ProblemException(int status, String typeSlug, String title, String detail) {
        super(detail);
        this.status = status;
        this.typeSlug = typeSlug;
        this.title = title;
    }

    public int status() {
        return status;
    }

    public String typeSlug() {
        return typeSlug;
    }

    public String title() {
        return title;
    }

    public static ProblemException badRequest(String detail) {
        return new ProblemException(400, "bad-request", "Bad Request", detail);
    }

    public static ProblemException notFound(String detail) {
        return new ProblemException(404, "resource-not-found", "Not Found", detail);
    }

    public static ProblemException idempotencyConflict(String detail) {
        return new ProblemException(409, "idempotency-conflict", "Conflict", detail);
    }
}
