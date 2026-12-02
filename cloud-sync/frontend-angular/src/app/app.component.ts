import { ChangeDetectionStrategy, Component, inject, OnInit, signal } from '@angular/core';
import { AuthTokenStore } from './api/cloud-sync.interceptor';
import { TrackerResponse } from './api/tracker-api.models';
import { CalibrationBenchComponent } from './components/calibration-bench.component';
import { TrackerSyncStore } from './state/tracker-sync.store';

@Component({
  selector: 'pf-root',
  standalone: true,
  imports: [CalibrationBenchComponent],
  changeDetection: ChangeDetectionStrategy.OnPush,
  template: `
    <main class="bench-shell">
      <header class="bench-header">
        <div>
          <h1>PulseFind AR — Synchronisation & Étalonnage Radio</h1>
          <p class="bench-subtitle">
            Inventaire des balises Find My enregistrées, dernières positions GPS/AR connues et paramètres Log-Distance partagés avec l'application iOS.
          </p>
        </div>

        <div style="display: flex; gap: 10px; align-items: center; flex-wrap: wrap;">
          <input
            type="password"
            aria-label="Jeton OIDC Bearer"
            placeholder="Jeton OIDC JWT (mutations)"
            [value]="authStore.bearerToken()"
            (input)="onTokenInput($event)"
            style="padding: 8px 12px; border: 1px solid var(--hairline); border-radius: 6px; width: 230px;"
          />
          <button type="button" class="btn-outline" (click)="store.refreshAll()">
            Actualiser
          </button>
        </div>
      </header>

      @if (store.lastProblem(); as problem) {
        <aside class="problem-banner" role="alert">
          <div style="display: flex; justify-content: space-between; align-items: baseline; gap: 12px;">
            <strong style="color: var(--fault-crimson);">
              {{ problem.title }} (HTTP {{ problem.status }})
            </strong>
            <button type="button" class="btn-outline" style="padding: 3px 9px;" (click)="store.clearProblem()">
              Fermer
            </button>
          </div>
          <p style="margin: 6px 0 4px; font-size: 0.9rem;">{{ problem.detail }}</p>
          <span class="tabular" style="font-size: 0.78rem; color: var(--ink-muted);">
            instance={{ problem.instance }} | traceId={{ problem.traceId }}
          </span>
        </aside>
      }

      <div class="bench-grid">
        <section class="instrument-pane" aria-labelledby="trackers-heading">
          <div style="display: flex; justify-content: space-between; align-items: baseline; margin-bottom: 14px;">
            <h2 id="trackers-heading">Trackers enregistrés ({{ store.trackers().length }})</h2>
            <span class="tabular" style="font-size: 0.84rem; color: var(--lock-emerald); font-weight: 600;">
              À portée immédiate (&lt; 1,2 m) : {{ store.closeRangeCount() }}
            </span>
          </div>

          <form
            (submit)="onRegisterSubmit($event)"
            style="display: flex; gap: 10px; flex-wrap: wrap; padding-bottom: 18px; margin-bottom: 18px; border-bottom: 1px solid var(--hairline);"
          >
            <input
              type="text"
              aria-label="Nom du nouveau tracker"
              placeholder="Nom (ex. Trousseau Clés UGREEN)"
              [value]="newTrackerLabel()"
              (input)="onNewLabelInput($event)"
              style="flex: 1 1 210px; padding: 8px 11px; border: 1px solid var(--hairline); border-radius: 6px;"
            />
            <button type="submit" class="btn-primary" [disabled]="store.isSaving() || !newTrackerLabel().trim()">
              Enregistrer le tracker
            </button>
          </form>

          @if (store.trackers().length === 0) {
            <p style="color: var(--ink-muted); font-size: 0.92rem; margin: 12px 0;">
              Aucun tracker synchronisé pour le moment. Enregistrez votre premier tracker UGREEN FineTrack ci-dessus ou depuis l'enrôlement de proximité iOS.
            </p>
          } @else {
            <div style="display: flex; flex-direction: column; gap: 12px;">
              @for (tracker of store.trackers(); track tracker.id) {
                <article
                  style="border: 1px solid var(--hairline); border-radius: 8px; padding: 14px 16px;"
                >
                  <div style="display: flex; justify-content: space-between; align-items: baseline; gap: 12px;">
                    <strong>{{ tracker.label }}</strong>
                    <span class="tabular" style="font-size: 0.8rem; color: var(--ink-muted);">
                      {{ tracker.companyIdHex }} / {{ tracker.modelCode }} ({{ tracker.calibratedTxPowerAt1m }} dBm)
                    </span>
                  </div>

                  @if (tracker.lastSighting; as sighting) {
                    <div
                      class="tabular"
                      style="margin-top: 8px; font-size: 0.84rem; color: var(--ink-primary); display: flex; flex-wrap: wrap; gap: 14px;"
                    >
                      <span>GPS {{ sighting.latitude.toFixed(5) }}, {{ sighting.longitude.toFixed(5) }}</span>
                      <span>Mode {{ sighting.sourceMode }}</span>
                      <span>Confiance {{ (sighting.confidence * 100).toFixed(0) }} %</span>
                      @if (sighting.distanceMeters != null) {
                        <span>Distance {{ sighting.distanceMeters.toFixed(2) }} m</span>
                      }
                    </div>
                  } @else {
                    <p style="margin: 8px 0 0; font-size: 0.84rem; color: var(--ink-muted);">
                      Aucune position GPS/AR remontée pour ce tracker.
                    </p>
                  }

                  <div style="margin-top: 10px;">
                    <button
                      type="button"
                      class="btn-outline"
                      (click)="pushSampleSighting(tracker)"
                    >
                      Simuler un relevé AR Paris (48.8566, 2.3522)
                    </button>
                  </div>
                </article>
              }
            </div>
          }
        </section>

        <pf-calibration-bench
          [modelCode]="store.selectedModelCode()"
          [draft]="store.draftProfile()"
          [curvePoints]="store.attenuationCurve()"
          [polylinePoints]="store.svgPolylinePoints()"
          [saving]="store.isSaving()"
          (draftPatch)="store.updateDraftPatch($event)"
          (saveProfile)="store.saveActiveCalibrationProfile()"
        />
      </div>
    </main>
  `,
})
export class AppComponent implements OnInit {
  protected readonly store = inject(TrackerSyncStore);
  protected readonly authStore = inject(AuthTokenStore);
  protected readonly newTrackerLabel = signal<string>('');

  ngOnInit(): void {
    void this.store.refreshAll();
  }

  protected onTokenInput(event: Event): void {
    const inputEl = event.target as HTMLInputElement;
    this.authStore.setToken(inputEl.value);
  }

  protected onNewLabelInput(event: Event): void {
    const inputEl = event.target as HTMLInputElement;
    this.newTrackerLabel.set(inputEl.value);
  }

  protected async onRegisterSubmit(event: Event): Promise<void> {
    event.preventDefault();
    const label = this.newTrackerLabel().trim();
    if (!label) return;
    const created = await this.store.registerTracker({
      label,
      modelCode: this.store.selectedModelCode(),
      companyIdHex: '0x004C',
      payloadTypeHex: '0x12',
      serviceUuids: ['FD44'],
      calibratedTxPowerAt1m: this.store.draftProfile().txPowerAt1m,
    });
    if (created) {
      this.newTrackerLabel.set('');
    }
  }

  protected async pushSampleSighting(tracker: TrackerResponse): Promise<void> {
    await this.store.recordSighting(tracker.id, {
      latitude: 48.8566,
      longitude: 2.3522,
      distanceMeters: 0.95,
      confidence: 0.86,
      sourceMode: 'AR_PRECISION_LOCK',
      recordedAt: new Date().toISOString(),
    });
  }
}
