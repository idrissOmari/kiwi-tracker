import { HttpInterceptorFn } from '@angular/common/http';
import { inject, Injectable, signal } from '@angular/core';

@Injectable({ providedIn: 'root' })
export class AuthTokenStore {
  readonly bearerToken = signal<string>('');

  setToken(token: string): void {
    this.bearerToken.set(token.trim());
  }
}

function randomHex(byteLength: number): string {
  const bytes = new Uint8Array(byteLength);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
}

export function buildW3CTraceparent(): string {
  return `00-${randomHex(16)}-${randomHex(8)}-01`;
}

const MUTATION_METHODS = new Set(['POST', 'PUT', 'PATCH', 'DELETE']);

export const cloudSyncHttpInterceptor: HttpInterceptorFn = (req, next) => {
  const authStore = inject(AuthTokenStore);
  const token = authStore.bearerToken();

  let headers = req.headers;
  if (!headers.has('traceparent')) {
    headers = headers.set('traceparent', buildW3CTraceparent());
  }

  if (token.length > 0 && !headers.has('Authorization')) {
    headers = headers.set('Authorization', `Bearer ${token}`);
  }

  if (MUTATION_METHODS.has(req.method.toUpperCase()) && !headers.has('Idempotency-Key')) {
    headers = headers.set('Idempotency-Key', crypto.randomUUID());
  }

  return next(req.clone({ headers }));
};
