import { provideHttpClient, withInterceptors } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { provideZonelessChangeDetection } from '@angular/core';
import { TestBed } from '@angular/core/testing';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { cloudSyncHttpInterceptor } from '../api/cloud-sync.interceptor';
import { ProblemDetails } from '../api/tracker-api.models';
import { TrackerSyncStore } from './tracker-sync.store';

describe('TrackerSyncStore (Signals + linkedSignal + RFC 9457)', () => {
  let store: TrackerSyncStore;
  let httpMock: HttpTestingController;

  beforeEach(() => {
    TestBed.configureTestingModule({
      providers: [
        provideZonelessChangeDetection(),
        provideHttpClient(withInterceptors([cloudSyncHttpInterceptor])),
        provideHttpClientTesting(),
      ],
    });
    store = TestBed.inject(TrackerSyncStore);
    httpMock = TestBed.inject(HttpTestingController);
  });

  afterEach(() => {
    httpMock.verify();
  });

  it('computes Log-Distance attenuation curve reactively when TxPower or n changes', () => {
    const initialAt1m = store.attenuationCurve().find((p) => p.distanceMeters === 1);
    expect(initialAt1m?.expectedRssi).toBe(-59.0);

    store.updateDraftPatch({ txPowerAt1m: -55.0, pathLossExponent: 3.0 });
    const updatedAt10m = store.attenuationCurve().find((p) => p.distanceMeters === 10);
    // -55 - 10 * 3.0 * log10(10) = -85.0 dBm
    expect(updatedAt10m?.expectedRssi).toBe(-85.0);
  });

  it('loads trackers and syncs linkedSignal draftProfile from backend profile', async () => {
    const promise = store.refreshAll();

    httpMock.expectOne('/api/v1/trackers').flush([
      {
        id: '550e8400-e29b-41d4-a716-446655440000',
        label: 'Sac UGREEN',
        modelCode: 'UGREEN-FINETRACK-V1',
        companyIdHex: '0x004C',
        payloadTypeHex: '0x12',
        serviceUuids: ['FD44'],
        calibratedTxPowerAt1m: -59.0,
        lastSighting: {
          latitude: 48.8566,
          longitude: 2.3522,
          distanceMeters: 0.85,
          confidence: 0.91,
          sourceMode: 'AR_PRECISION_LOCK',
          recordedAt: '2026-12-02T22:00:00Z',
        },
        updatedAt: '2026-12-02T22:00:00Z',
      },
    ]);

    httpMock.expectOne('/api/v1/calibration-profiles').flush([
      {
        modelCode: 'UGREEN-FINETRACK-V1',
        displayName: 'Profil Salon Béton',
        txPowerAt1m: -61.0,
        pathLossExponent: 2.9,
        rfSigma: 5.0,
        updatedAt: '2026-12-02T22:00:00Z',
      },
    ]);

    await promise;

    expect(store.trackers().length).toBe(1);
    expect(store.closeRangeCount()).toBe(1);
    expect(store.draftProfile().txPowerAt1m).toBe(-61.0);
    expect(store.draftProfile().pathLossExponent).toBe(2.9);
  });

  it('captures RFC 9457 ProblemDetails on 401/422 API errors', async () => {
    const savePromise = store.saveActiveCalibrationProfile();

    const req = httpMock.expectOne('/api/v1/calibration-profiles/UGREEN-FINETRACK-V1');
    const rfc9457Body: ProblemDetails = {
      type: 'https://pulsefind.kiwi/problems/unauthorized',
      title: 'Unauthorized',
      status: 401,
      detail: 'Jeton OIDC/JWT Bearer requis ou signature invalide.',
      instance: '/api/v1/calibration-profiles/UGREEN-FINETRACK-V1',
      traceId: '4bf92f3577b34da6a3ce929d0e0e4736',
    };
    req.flush(rfc9457Body, { status: 401, statusText: 'Unauthorized' });

    const result = await savePromise;
    expect(result).toBeNull();
    expect(store.lastProblem()?.status).toBe(401);
    expect(store.lastProblem()?.traceId).toBe('4bf92f3577b34da6a3ce929d0e0e4736');
  });
});
