import { HttpClient, provideHttpClient, withInterceptors } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { provideZonelessChangeDetection } from '@angular/core';
import { TestBed } from '@angular/core/testing';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { AuthTokenStore, cloudSyncHttpInterceptor } from './cloud-sync.interceptor';

describe('cloudSyncHttpInterceptor', () => {
  let http: HttpClient;
  let httpMock: HttpTestingController;
  let authStore: AuthTokenStore;

  beforeEach(() => {
    TestBed.configureTestingModule({
      providers: [
        provideZonelessChangeDetection(),
        provideHttpClient(withInterceptors([cloudSyncHttpInterceptor])),
        provideHttpClientTesting(),
      ],
    });
    http = TestBed.inject(HttpClient);
    httpMock = TestBed.inject(HttpTestingController);
    authStore = TestBed.inject(AuthTokenStore);
  });

  afterEach(() => {
    httpMock.verify();
  });

  it('injects W3C traceparent on GET without adding Idempotency-Key', () => {
    http.get('/api/v1/trackers').subscribe();

    const req = httpMock.expectOne('/api/v1/trackers');
    expect(req.request.headers.get('traceparent')).toMatch(/^00-[0-9a-f]{32}-[0-9a-f]{16}-01$/);
    expect(req.request.headers.has('Idempotency-Key')).toBe(false);
    expect(req.request.headers.has('Authorization')).toBe(false);
    req.flush([]);
  });

  it('injects Authorization Bearer and UUID Idempotency-Key on POST and PUT mutations', () => {
    authStore.setToken('eyJhbGciOiJSUzI1NiJ9.test.sig');
    http.post('/api/v1/trackers', { label: 'Clés' }).subscribe();

    const req = httpMock.expectOne('/api/v1/trackers');
    expect(req.request.headers.get('Authorization')).toBe('Bearer eyJhbGciOiJSUzI1NiJ9.test.sig');
    expect(req.request.headers.get('Idempotency-Key')).toMatch(
      /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
    );
    expect(req.request.headers.get('traceparent')).toMatch(/^00-[0-9a-f]{32}-[0-9a-f]{16}-01$/);
    req.flush({});
  });
});
