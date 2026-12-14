import assert from 'node:assert/strict';
import test from 'node:test';

import {
  activeCustomerSession, checkStagingDeletionReturn, isStagingAccountDeletionEnabled, isStagingEmailSignInEnabled,
  openStagingDeletionPage, stagingAuthStorageKey, stagingDeletionOwner,
} from '../apps/mobile/src/customerAuth.ts';

const staging = 'https://ylmsejecbgavymaqscjt.supabase.co';
const emailSession = {
  user: { id: 'c67a09c3-027e-4b2c-8f95-dafe92a95375', email: 'test@example.invalid' },
  access_token: 'fixture',
  expires_at: 2_100_000_000,
};
const now = 2_000_000_000_000;
const returnKey = 'zooget.staging-account-deletion.return-owner';
const owner = emailSession.user.id;
const otherOwner = 'd67a09c3-027e-4b2c-8f95-dafe92a95375';
const deletionSession = {
  ...emailSession,
  refresh_token: 'refresh-fixture',
  user: {
    ...emailSession.user,
    email: 'zooget-deletion-0123456789abcdef@example.com',
    email_confirmed_at: '2026-12-14T00:00:00Z',
    app_metadata: { provider: 'email', zooget_deletion_rehearsal: true },
  },
};

function storageFixture(saved = deletionSession) {
  const values = new Map(saved ? [[stagingAuthStorageKey, JSON.stringify(saved)]] : []);
  return {
    values,
    storage: {
      getItem: async (key) => values.get(key) ?? null,
      setItem: async (key, value) => { values.set(key, value); },
      removeItem: async (key) => { values.delete(key); },
    },
  };
}

function unexpectedAuthCall() {
  assert.fail('Unexpected auth request');
}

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

test('Expo deletion requires native opt-in, the exact staging project, and an enrolled email fixture', () => {
  assert.equal(isStagingAccountDeletionEnabled(staging, true, true, true), true);
  assert.equal(isStagingAccountDeletionEnabled(staging, false, true, true), false);
  assert.equal(isStagingAccountDeletionEnabled(staging, true, false, true), false);
  assert.equal(isStagingAccountDeletionEnabled(staging, true, true, false), false);
  assert.equal(isStagingAccountDeletionEnabled(`${staging}.example.invalid`, true, true, true), false);
  assert.equal(stagingDeletionOwner(deletionSession), owner);
  for (const change of [
    { email: 'zooget-deletion-0123456789abcdef@example.com\n' },
    { email: 'zooget-deletion-0123456789abcdef@example.invalid' },
    { email_confirmed_at: undefined }, { phone: '919999999999' }, { is_anonymous: true },
    { app_metadata: { provider: 'email' }, user_metadata: { zooget_deletion_rehearsal: true } },
    { app_metadata: { provider: 'phone', zooget_deletion_rehearsal: true } },
  ]) {
    assert.equal(stagingDeletionOwner({ ...deletionSession, user: { ...deletionSession.user, ...change } }), null);
  }
});

test('Expo writes the owner before opening the fixed website and rolls it back on an open failure', async () => {
  const { storage, values } = storageFixture();
  const result = await openStagingDeletionPage(storage, owner, 'ta', async (url) => {
    assert.equal(url, 'https://zoo-get.vercel.app/account/delete#ta');
    assert.equal(values.get(returnKey), owner);
    throw new Error('Could not open browser');
  });
  assert.equal(result, 'unavailable');
  assert.equal(values.has(returnKey), false);

  // An earlier open failure must not erase a replacement marker.
  await openStagingDeletionPage(storage, owner, 'en', async () => {
    values.set(returnKey, otherOwner);
    throw new Error('Could not open browser');
  });
  assert.equal(values.get(returnKey), otherOwner);
});

test('Expo forces a refresh on a cold browser return even when its access token has not expired', async () => {
  const { storage, values } = storageFixture();
  await openStagingDeletionPage(storage, owner, 'en', async () => {});
  const refreshed = { ...deletionSession, access_token: 'rotated-token' };
  const auth = {
    refreshSession: async () => {
      assert.equal(values.get(returnKey), owner);
      return { data: { session: refreshed }, error: null };
    },
    signOut: unexpectedAuthCall,
  };
  assert.deepEqual(await checkStagingDeletionReturn(storage, auth, null), { kind: 'session', session: refreshed });
  assert.equal(values.has(returnKey), false);
  assert.deepEqual(await checkStagingDeletionReturn(storage, auth, null), { kind: 'none' });
});

test('Expo retains the return marker and cached session on a transient error or an invalid refresh response', async () => {
  const { storage, values } = storageFixture();
  values.set(returnKey, owner);
  const nextResults = [
    { data: { session: null }, error: { code: 'refresh_token_not_found', status: 503 } },
    { data: { session: null }, error: null },
    { data: { session: { ...deletionSession, user: { ...deletionSession.user, id: otherOwner } } }, error: null },
  ];
  for (const result of nextResults) {
    const auth = { refreshSession: async () => result, signOut: unexpectedAuthCall };
    assert.deepEqual(await checkStagingDeletionReturn(storage, auth, owner), { kind: 'retry' });
    assert.equal(values.get(returnKey), owner);
    assert.deepEqual(JSON.parse(values.get(stagingAuthStorageKey)), deletionSession);
  }
});

test('Expo clears a revoked local session even when the access token is live and remote logout fails', async () => {
  const { storage, values } = storageFixture();
  values.set(returnKey, owner);
  const auth = {
    refreshSession: async () => ({ data: { session: null }, error: { code: 'refresh_token_not_found', status: 400 } }),
    signOut: async (params) => {
      assert.deepEqual(params, { scope: 'local' });
      assert.equal(values.get(returnKey), owner);
      assert.equal(values.has(stagingAuthStorageKey), true);
      values.delete(stagingAuthStorageKey);
      return { error: { status: 503 } };
    },
  };
  assert.deepEqual(await checkStagingDeletionReturn(storage, auth, owner), { kind: 'session', session: null });
  assert.equal(values.has(returnKey), false);
});

test('Expo releases a stale marker if no session remains or a newer account owns the stored session', async () => {
  const newerSession = { ...emailSession, user: { ...emailSession.user, id: otherOwner } };
  for (const current of [null, newerSession]) {
    for (const expectedOwner of [null, owner]) {
      const { storage, values } = storageFixture(current);
      values.set(returnKey, owner);
      const auth = { refreshSession: unexpectedAuthCall, signOut: unexpectedAuthCall };
      assert.deepEqual(await checkStagingDeletionReturn(storage, auth, expectedOwner), { kind: 'session', session: current });
      assert.deepEqual(JSON.parse(values.get(stagingAuthStorageKey) ?? 'null'), current);
      assert.equal(values.has(returnKey), false);
    }
  }
});

test('Expo does not sign out a replacement account saved while the previous refresh was pending', async () => {
  const { storage, values } = storageFixture();
  values.set(returnKey, owner);
  const replacement = { ...emailSession, user: { ...emailSession.user, id: otherOwner } };
  const auth = {
    refreshSession: async () => {
      values.set(stagingAuthStorageKey, JSON.stringify(replacement));
      return { data: { session: null }, error: { code: 'session_not_found', status: 403 } };
    },
    signOut: unexpectedAuthCall,
  };
  assert.deepEqual(await checkStagingDeletionReturn(storage, auth, owner), { kind: 'retry' });
  assert.deepEqual(await checkStagingDeletionReturn(storage, auth, owner), { kind: 'session', session: replacement });
  assert.equal(values.has(returnKey), false);
});
