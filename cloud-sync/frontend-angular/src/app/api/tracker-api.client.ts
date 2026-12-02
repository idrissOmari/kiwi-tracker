import { HttpClient } from '@angular/common/http';
import { inject, Injectable } from '@angular/core';
import { Observable } from 'rxjs';
import {
  CalibrationProfileResponse,
  CalibrationProfileUpsertRequest,
  SightingUpsertRequest,
  TrackerRegistrationRequest,
  TrackerResponse,
} from './tracker-api.models';

@Injectable({ providedIn: 'root' })
export class TrackerApiClient {
  private readonly http = inject(HttpClient);
  private readonly baseUrl = '/api/v1';

  listTrackers(): Observable<TrackerResponse[]> {
    return this.http.get<TrackerResponse[]>(`${this.baseUrl}/trackers`);
  }

  registerTracker(payload: TrackerRegistrationRequest): Observable<TrackerResponse> {
    return this.http.post<TrackerResponse>(`${this.baseUrl}/trackers`, payload);
  }

  upsertLastSighting(trackerId: string, payload: SightingUpsertRequest): Observable<TrackerResponse> {
    return this.http.put<TrackerResponse>(
      `${this.baseUrl}/trackers/${encodeURIComponent(trackerId)}/last-sighting`,
      payload
    );
  }

  listCalibrationProfiles(): Observable<CalibrationProfileResponse[]> {
    return this.http.get<CalibrationProfileResponse[]>(`${this.baseUrl}/calibration-profiles`);
  }

  upsertCalibrationProfile(
    modelCode: string,
    payload: CalibrationProfileUpsertRequest
  ): Observable<CalibrationProfileResponse> {
    return this.http.put<CalibrationProfileResponse>(
      `${this.baseUrl}/calibration-profiles/${encodeURIComponent(modelCode)}`,
      payload
    );
  }
}
