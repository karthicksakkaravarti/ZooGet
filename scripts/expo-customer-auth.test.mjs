import assert from 'node:assert/strict';
import test from 'node:test';

import { activeCustomerSession, isStagingEmailSignInEnabled } from '../apps/mobile/src/customerAuth.ts';

const staging = 'https://ylmsejecbgavymaqscjt.supabase.co';
const emailSession = {
  user: { id: 'c67a09c3-027e-4b2c-8f95-dafe92a95375', email: 'test@example.invalid' },
  access_token: 'fixture',
  expires_at: 2_100_000_000,
};
const now = 2_000_000_000_000;

test('Expo email sign-in requires explicit opt-in and the exact staging project', () => {
  assert.equal(isStagingEmailSignInEnabled(staging, true), true);
  assert.equal(isStagingEmailSignInEnabled(`${staging}/`, true), true);
  assert.equal(isStagingEmailSignInEnabled(staging, false), false);
  assert.equal(isStagingEmailSignInEnabled(`${staging}/another-path`, true), false);
  assert.equal(isStagingEmailSignInEnabled(`${staging}.example.invalid`, true), false);
});

test('Expo connected sessions require a valid owner, lifetime, and sign-in channel', () => {
  assert.equal(activeCustomerSession(emailSession, true, now), emailSession);
  assert.equal(activeCustomerSession(emailSession, false, now), null);

  const phoneSession = { ...emailSession, user: { id: emailSession.user.id, phone: '919999999999' } };
  assert.equal(activeCustomerSession(phoneSession, false, now), phoneSession);
  assert.equal(activeCustomerSession(phoneSession, true, now), null);

  assert.equal(activeCustomerSession(null, true, now), null);
  assert.equal(activeCustomerSession({ ...emailSession, access_token: '' }, true, now), null);
  assert.equal(activeCustomerSession({ ...emailSession, expires_at: now / 1_000 }, true, now), null);
  assert.equal(activeCustomerSession({ ...emailSession, user: { ...emailSession.user, id: 'wrong-owner' } }, true, now), null);
});
