import { HttpErrorResponse } from '@angular/common/http';
import { computed, inject, Injectable, linkedSignal, signal } from '@angular/core';
import { firstValueFrom } from 'rxjs';
import { TrackerApiClient } from '../api/tracker-api.client';
import {
  CalibrationProfileResponse,
  CalibrationProfileUpsertRequest,
  ProblemDetails,
  SightingUpsertRequest,
  TrackerRegistrationRequest,
  TrackerResponse,
} from '../api/tracker-api.models';

export interface AttenuationSamplePoint {
  distanceMeters: number;
  expectedRssi: number;
  upperBandRssi: number;
  lowerBandRssi: number;
  svgX: number;
  svgY: number;
}

const DEFAULT_UGREEN_DRAFT: CalibrationProfileUpsertRequest = {
  displayName: 'UGREEN FineTrack Indoor Standard',
  txPowerAt1m: -59.0,
  pathLossExponent: 2.6,
  rfSigma: 4.5,
};

@Injectable({ providedIn: 'root' })
export class TrackerSyncStore {
  private readonly api = inject(TrackerApiClient);

  readonly trackers = signal<TrackerResponse[]>([]);
  readonly calibrationProfiles = signal<CalibrationProfileResponse[]>([]);
  readonly selectedModelCode = signal<string>('UGREEN-FINETRACK-V1');
  readonly isLoading = signal<boolean>(false);
  readonly isSaving = signal<boolean>(false);
  readonly lastProblem = signal<ProblemDetails | null>(null);

  readonly activeProfile = computed<CalibrationProfileResponse | null>(() => {
    const code = this.selectedModelCode();
    return this.calibrationProfiles().find((p) => p.modelCode === code) ?? this.calibrationProfiles()[0] ?? null;
  });

  readonly draftProfile = linkedSignal<CalibrationProfileResponse | null, CalibrationProfileUpsertRequest>({
    source: this.activeProfile,
    computation: (profile) =>
      profile
        ? {
            displayName: profile.displayName,
            txPowerAt1m: profile.txPowerAt1m,
            pathLossExponent: profile.pathLossExponent,
            rfSigma: profile.rfSigma,
          }
        : { ...DEFAULT_UGREEN_DRAFT },
  });

  readonly attenuationCurve = computed<AttenuationSamplePoint[]>(() => {
    const draft = this.draftProfile();
    const distances = [0.5, 1, 2, 3, 5, 8, 10, 12, 16, 20];
    return distances.map((d) => {
      const expected = draft.txPowerAt1m - 10 * draft.pathLossExponent * Math.log10(d);
      const svgX = 36 + ((d - 0.5) / 19.5) * 328;
      // Map [-105 dBm .. -35 dBm] into SVG Y [164 .. 16]
      const clamped = Math.max(-105, Math.min(-35, expected));
      const svgY = 164 - ((clamped - -105) / 70) * 148;
      return {
        distanceMeters: d,
        expectedRssi: Number(expected.toFixed(1)),
        upperBandRssi: Number((expected + draft.rfSigma).toFixed(1)),
        lowerBandRssi: Number((expected - draft.rfSigma).toFixed(1)),
        svgX: Number(svgX.toFixed(1)),
        svgY: Number(svgY.toFixed(1)),
      };
    });
  });

  readonly svgPolylinePoints = computed<string>(() =>
    this.attenuationCurve()
      .map((pt) => `${pt.svgX},${pt.svgY}`)
      .join(' ')
  );

  readonly closeRangeCount = computed<number>(
    () =>
      this.trackers().filter(
        (t) =>
          t.lastSighting != null &&
          (t.lastSighting.distanceMeters ?? 99) < 1.2 &&
          t.lastSighting.confidence >= 0.65
      ).length
  );

  clearProblem(): void {
    this.lastProblem.set(null);
  }

  updateDraftPatch(patch: Partial<CalibrationProfileUpsertRequest>): void {
    this.draftProfile.update((current) => ({ ...current, ...patch }));
  }

  async refreshAll(): Promise<void> {
    this.isLoading.set(true);
    this.lastProblem.set(null);
    try {
      const [trackers, profiles] = await Promise.all([
        firstValueFrom(this.api.listTrackers()),
        firstValueFrom(this.api.listCalibrationProfiles()),
      ]);
      this.trackers.set(trackers);
      this.calibrationProfiles.set(profiles);
    } catch (err) {
      this.captureProblem(err);
    } finally {
      this.isLoading.set(false);
    }
  }

  async registerTracker(request: TrackerRegistrationRequest): Promise<TrackerResponse | null> {
    this.isSaving.set(true);
    this.lastProblem.set(null);
    try {
      const created = await firstValueFrom(this.api.registerTracker(request));
      this.trackers.update((existing) => {
        const filtered = existing.filter((t) => t.id !== created.id);
        return [created, ...filtered];
      });
      return created;
    } catch (err) {
      this.captureProblem(err);
      return null;
    } finally {
      this.isSaving.set(false);
    }
  }

  async recordSighting(trackerId: string, request: SightingUpsertRequest): Promise<void> {
    this.isSaving.set(true);
    this.lastProblem.set(null);
    try {
      const updated = await firstValueFrom(this.api.upsertLastSighting(trackerId, request));
      this.trackers.update((list) => list.map((item) => (item.id === updated.id ? updated : item)));
    } catch (err) {
      this.captureProblem(err);
    } finally {
      this.isSaving.set(false);
    }
  }

  async saveActiveCalibrationProfile(): Promise<CalibrationProfileResponse | null> {
    const modelCode = this.selectedModelCode();
    const payload = this.draftProfile();
    this.isSaving.set(true);
    this.lastProblem.set(null);
    try {
      const saved = await firstValueFrom(this.api.upsertCalibrationProfile(modelCode, payload));
      this.calibrationProfiles.update((list) => {
        const exists = list.some((p) => p.modelCode === saved.modelCode);
        return exists ? list.map((p) => (p.modelCode === saved.modelCode ? saved : p)) : [...list, saved];
      });
      return saved;
    } catch (err) {
      this.captureProblem(err);
      return null;
    } finally {
      this.isSaving.set(false);
    }
  }

  private captureProblem(err: unknown): void {
    if (err instanceof HttpErrorResponse && err.error && typeof err.error === 'object' && 'title' in err.error) {
      this.lastProblem.set(err.error as ProblemDetails);
      return;
    }
    const status = err instanceof HttpErrorResponse ? err.status : 0;
    this.lastProblem.set({
      type: 'https://pulsefind.kiwi/problems/network-error',
      title: status === 0 ? 'Serveur Quarkus injoignable' : `Erreur HTTP ${status}`,
      status,
      detail:
        status === 0
          ? 'Démarrez cloud-sync/backend-quarkus (./mvnw quarkus:dev) pour synchroniser les données.'
          : 'Une erreur inattendue est survenue lors de la communication API.',
      instance: '/api/v1',
      traceId: 'local-client',
    });
  }
}
