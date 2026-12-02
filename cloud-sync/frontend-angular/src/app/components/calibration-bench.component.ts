import { ChangeDetectionStrategy, Component, input, output } from '@angular/core';
import { CalibrationProfileUpsertRequest } from '../api/tracker-api.models';
import { AttenuationSamplePoint } from '../state/tracker-sync.store';

@Component({
  selector: 'pf-calibration-bench',
  standalone: true,
  changeDetection: ChangeDetectionStrategy.OnPush,
  template: `
    <section class="instrument-pane" aria-labelledby="rf-bench-heading">
      <h2 id="rf-bench-heading">Banc d'étalonnage radio indoor ({{ modelCode() }})</h2>
      <p style="margin: 0 0 16px; color: var(--ink-muted); font-size: 0.9rem;">
        Ajustez la courbe Log-Distance utilisée par le filtre particulaire 3D iOS pour convertir le RSSI lissé en vraisemblance spatiale.
      </p>

      <figure style="margin: 0 0 18px; border: 1px solid var(--hairline); border-radius: 8px; padding: 12px; background: #f8fafb;">
        <svg viewBox="0 0 380 186" width="100%" height="186" role="img" aria-label="Courbe d'atténuation RSSI de 0,5 m à 20 m">
          <line x1="36" y1="16" x2="36" y2="164" stroke="#cbd5e1" stroke-width="1" />
          <line x1="36" y1="164" x2="364" y2="164" stroke="#cbd5e1" stroke-width="1" />
          <text x="6" y="24" font-size="10" fill="#4b616c" class="tabular">-35</text>
          <text x="6" y="94" font-size="10" fill="#4b616c" class="tabular">-70</text>
          <text x="2" y="164" font-size="10" fill="#4b616c" class="tabular">-105</text>
          <text x="36" y="180" font-size="10" fill="#4b616c" class="tabular">0.5m</text>
          <text x="190" y="180" font-size="10" fill="#4b616c" class="tabular">10m</text>
          <text x="342" y="180" font-size="10" fill="#4b616c" class="tabular">20m</text>

          <polyline
            fill="none"
            stroke="#0e6ba8"
            stroke-width="2.5"
            [attr.points]="polylinePoints()"
          />

          @for (pt of curvePoints(); track pt.distanceMeters) {
            <circle [attr.cx]="pt.svgX" [attr.cy]="pt.svgY" r="3.2" fill="#0e6ba8" />
          }
        </svg>
        <figcaption class="tabular" style="font-size: 0.8rem; color: var(--ink-muted); margin-top: 4px;">
          RSSI(d) = {{ draft().txPowerAt1m }} - 10 × {{ draft().pathLossExponent }} × log10(d) ± {{ draft().rfSigma }} dBm
        </figcaption>
      </figure>

      <div class="field-row">
        <label for="profile-name-input">Nom du profil</label>
        <input
          id="profile-name-input"
          type="text"
          [value]="draft().displayName"
          (input)="onTextChange($event)"
        />
      </div>

      <div class="field-row">
        <label for="tx-power-slider">
          <span>Puissance à 1 mètre (TxPower)</span>
          <span class="tabular">{{ draft().txPowerAt1m }} dBm</span>
        </label>
        <input
          id="tx-power-slider"
          type="range"
          min="-80"
          max="-40"
          step="0.5"
          [value]="draft().txPowerAt1m"
          (input)="onNumberChange('txPowerAt1m', $event)"
        />
      </div>

      <div class="field-row">
        <label for="path-loss-slider">
          <span>Exposant d'atténuation indoor (n)</span>
          <span class="tabular">{{ draft().pathLossExponent }}</span>
        </label>
        <input
          id="path-loss-slider"
          type="range"
          min="1.8"
          max="4.2"
          step="0.1"
          [value]="draft().pathLossExponent"
          (input)="onNumberChange('pathLossExponent', $event)"
        />
      </div>

      <div class="field-row">
        <label for="rf-sigma-slider">
          <span>Écart-type multipath (rfSigma)</span>
          <span class="tabular">{{ draft().rfSigma }} dBm</span>
        </label>
        <input
          id="rf-sigma-slider"
          type="range"
          min="1.5"
          max="9.0"
          step="0.5"
          [value]="draft().rfSigma"
          (input)="onNumberChange('rfSigma', $event)"
        />
      </div>

      <button
        type="button"
        class="btn-primary"
        style="width: 100%; margin-top: 6px;"
        [disabled]="saving()"
        (click)="saveProfile.emit()"
      >
        {{ saving() ? 'Synchronisation en cours…' : 'Enregistrer le profil radio' }}
      </button>
    </section>
  `,
})
export class CalibrationBenchComponent {
  readonly modelCode = input.required<string>();
  readonly draft = input.required<CalibrationProfileUpsertRequest>();
  readonly curvePoints = input.required<AttenuationSamplePoint[]>();
  readonly polylinePoints = input.required<string>();
  readonly saving = input<boolean>(false);

  readonly draftPatch = output<Partial<CalibrationProfileUpsertRequest>>();
  readonly saveProfile = output<void>();

  protected onTextChange(event: Event): void {
    const target = event.target as HTMLInputElement;
    this.draftPatch.emit({ displayName: target.value });
  }

  protected onNumberChange(
    field: 'txPowerAt1m' | 'pathLossExponent' | 'rfSigma',
    event: Event
  ): void {
    const target = event.target as HTMLInputElement;
    const parsed = Number(target.value);
    if (!Number.isNaN(parsed)) {
      this.draftPatch.emit({ [field]: parsed });
    }
  }
}
