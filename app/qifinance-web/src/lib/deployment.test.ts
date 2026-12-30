import assert from 'node:assert/strict';
import test from 'node:test';
import { apiBaseUrl, authRedirectUrl } from './deployment.ts';

const live = { hostname: 'finance.askcody.me', origin: 'https://finance.askcody.me' };
const local = { hostname: 'localhost', origin: 'http://localhost:3000' };

test('production API is the existing canonical QiAPI even with a stale build variable', () => {
  assert.equal(apiBaseUrl(true, 'https://api.qially.com'), 'https://api.askcody.me');
  assert.equal(apiBaseUrl(true), 'https://api.askcody.me');
});
test('production callback returns to the finance application, including with a stale variable', () => {
  assert.equal(authRedirectUrl(true, live), 'https://finance.askcody.me/');
  assert.equal(authRedirectUrl(true, live, 'https://fi.qially.com'), 'https://finance.askcody.me/');
});
test('local development keeps explicit local API and callback settings', () => {
  assert.equal(apiBaseUrl(false), 'http://localhost:8787');
  assert.equal(apiBaseUrl(false, 'http://localhost:8788'), 'http://localhost:8788');
  assert.equal(authRedirectUrl(false, local), 'http://localhost:3000/');
  assert.equal(authRedirectUrl(false, local, 'http://localhost:5173'), 'http://localhost:5173/');
});
