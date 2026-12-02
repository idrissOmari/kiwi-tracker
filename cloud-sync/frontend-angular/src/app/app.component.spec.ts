import { provideHttpClient, withInterceptors } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { provideZonelessChangeDetection } from '@angular/core';
import { TestBed } from '@angular/core/testing';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { cloudSyncHttpInterceptor } from './api/cloud-sync.interceptor';
import { AppComponent } from './app.component';

describe('AppComponent (Standalone Zoneless Dashboard)', () => {
  let httpMock: HttpTestingController;

  beforeEach(async () => {
    await TestBed.configureTestingModule({
      imports: [AppComponent],
      providers: [
        provideZonelessChangeDetection(),
        provideHttpClient(withInterceptors([cloudSyncHttpInterceptor])),
        provideHttpClientTesting(),
      ],
    }).compileComponents();
    httpMock = TestBed.inject(HttpTestingController);
  });

  afterEach(() => {
    httpMock.verify();
  });

  it('renders the tracker list and interactive SVG calibration bench without Zone.js', async () => {
    const fixture = TestBed.createComponent(AppComponent);
    fixture.detectChanges();

    httpMock.expectOne('/api/v1/trackers').flush([]);
    httpMock.expectOne('/api/v1/calibration-profiles').flush([
      {
        modelCode: 'UGREEN-FINETRACK-V1',
        displayName: 'UGREEN FineTrack Indoor Standard',
        txPowerAt1m: -59.0,
        pathLossExponent: 2.6,
        rfSigma: 4.5,
        updatedAt: '2026-12-02T22:00:00Z',
      },
    ]);

    await fixture.whenStable();
    fixture.detectChanges();

    const element = fixture.nativeElement as HTMLElement;
    expect(element.querySelector('h1')?.textContent).toContain('PulseFind AR');
    expect(element.querySelector('svg polyline')).not.toBeNull();
    expect(element.textContent).toContain('RSSI(d) = -59 - 10 × 2.6 × log10(d)');
  });
});
