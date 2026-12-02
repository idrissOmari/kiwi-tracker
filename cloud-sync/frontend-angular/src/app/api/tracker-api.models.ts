export type SightingSourceMode = 'GPS_MACRO' | 'BLE_CALIBRATION' | 'AR_PRECISION_LOCK';

export interface TrackerRegistrationRequest {
  label: string;
  modelCode: string;
  companyIdHex: string;
  payloadTypeHex?: string | null;
  serviceUuids?: string[];
  calibratedTxPowerAt1m: number;
}

export interface SightingUpsertRequest {
  latitude: number;
  longitude: number;
  altitudeMeters?: number | null;
  distanceMeters?: number | null;
  confidence: number;
  sourceMode?: SightingSourceMode;
  recordedAt: string;
}

export interface LastSighting {
  latitude: number;
  longitude: number;
  altitudeMeters?: number | null;
  distanceMeters?: number | null;
  confidence: number;
  sourceMode: SightingSourceMode;
  recordedAt: string;
}

export interface TrackerResponse {
  id: string;
  label: string;
  modelCode: string;
  companyIdHex: string;
  payloadTypeHex?: string | null;
  serviceUuids: string[];
  calibratedTxPowerAt1m: number;
  lastSighting?: LastSighting | null;
  updatedAt: string;
}

export interface CalibrationProfileUpsertRequest {
  displayName: string;
  txPowerAt1m: number;
  pathLossExponent: number;
  rfSigma: number;
}

export interface CalibrationProfileResponse {
  modelCode: string;
  displayName: string;
  txPowerAt1m: number;
  pathLossExponent: number;
  rfSigma: number;
  updatedAt: string;
}

export interface ValidationFieldError {
  field: string;
  message: string;
}

/** RFC 9457 Problem Details (application/problem+json) */
export interface ProblemDetails {
  type: string;
  title: string;
  status: number;
  detail: string;
  instance: string;
  traceId: string;
  errors?: ValidationFieldError[];
}
