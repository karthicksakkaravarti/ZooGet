import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { readFile, realpath, stat } from 'node:fs/promises';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { promisify } from 'node:util';

const exec = promisify(execFile);
const database = 'zooget_checkout_http';
const seed = 'zooget_recovery_seed';
const terminal = 'zooget_http_sql_complete';
export const hub = 'ramanathapuram-city-center';
export const rice = '49200000-0000-4000-8000-000000000001';
export const dal = '49200000-0000-4000-8000-000000000002';
export const lastUnit = '49200000-0000-4000-8000-000000000003';
export const amountPaise = 5900;
export const coordinates = { p_latitude: 9.5, p_longitude: 78.5 };

const rpc = {
  storefront_catalog_v5: ['anon', true, { p_hub_slug: 'text' }],
  check_serviceability_v1: ['anon', true, { p_latitude: 'float8', p_longitude: 'float8' }],
  reserve_checkout_v2: ['authenticated', true, {
    p_latitude: 'float8', p_longitude: 'float8', p_items: 'jsonb', p_request_id: 'uuid',
    p_address_line: 'text', p_landmark: 'text'
  }],
  release_checkout_v1: ['authenticated', false, { p_reservation_id: 'uuid' }],
  customer_orders_v3: ['authenticated', true, {}],
  staging_razorpay_checkout_attempt_v1: ['service_role', true, {
    p_user_id: 'uuid', p_reservation_id: 'uuid', p_prepare: 'boolean'
  }],
  bind_checkout_payment_v1: ['service_role', true, {
    p_user_id: 'uuid', p_reservation_id: 'uuid', p_provider_order_id: 'text', p_amount_paise: 'bigint', p_currency: 'text'
  }],
  record_staging_razorpay_capture_v1: ['service_role', true, {
    p_provider_order_id: 'text', p_provider_payment_id: 'text', p_amount_paise: 'bigint', p_currency: 'text'
  }],
  enqueue_staging_razorpay_capture_v1: ['service_role', false, {
    p_provider_order_id: 'text', p_provider_payment_id: 'text', p_amount_paise: 'bigint', p_currency: 'text'
  }]
};

const absolutePath = /^\/[!-~ ]+$/; // A filesystem path, never a libpq host or connection string.
const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const encodedJson = value => Buffer.from(JSON.stringify(value)).toString('hex');

function sqlSession(program, args, env) {
  const process = spawn(program, args, { env, stdio: ['pipe', 'pipe', 'pipe'] });
  const completed = new Promise(resolve => process.once('close', resolve));
  const lines = createInterface({ input: process.stdout });
  let command, failure;
  let errors = '';
  process.stderr.on('data', bytes => { errors = (errors + bytes).slice(-480); });
  function fail(error) {
    failure ??= error;
    command?.reject(failure);
    command = undefined;
  }
  process.on('error', fail);
  process.stdin.on('error', fail);
  process.on('close', code => fail(new Error(`Private psql exited (${code}) ${errors.trim()}`)));
  lines.on('line', line => {
    if (line === terminal) {
      const done = command;
      command = undefined;
      try {
        done.resolve(JSON.parse(done.rows.join('\n')));
      } catch (error) {
        done.reject(error);
      }
    } else if (command) {
      command.rows.push(line);
    }
  });
  return {
    query(sql) {
      if (failure) return Promise.reject(failure);
      assert.ok(!command, 'Only one transaction may run per database session');
      return new Promise((resolve, reject) => {
        command = { resolve, reject, rows: [] };
        process.stdin.write(`${sql}\n\\echo ${terminal}\n`);
      });
    },
    async close() {
      process.stdin.end();
      await completed;
    }
  };
}

export async function connectFixture({ binaries, socketDir, port, buyers, observe }) {
  assert.ok(absolutePath.test(binaries) && absolutePath.test(socketDir), 'Use absolute binary and Unix socket directories');
  const directory = await realpath(socketDir);
  const socketParent = await stat(directory);
  assert.ok(socketParent.isDirectory() && socketParent.uid === process.getuid() && !(socketParent.mode & 0o077),
    'Expected a private Unix socket directory owned by the current OS user');
  assert.ok((await stat(join(directory, `.s.PGSQL.${port}`))).isSocket(), 'No private database socket at that port');

  const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('PG')));
  Object.assign(env, { PGCONNECT_TIMEOUT: '5', PGTZ: 'UTC', PGOPTIONS: '-c statement_timeout=8000 -c standard_conforming_strings=on' });
  const args = ['--host', directory, '--port', String(port), '--username', 'postgres', '--no-password'];
  const psql = ['-XqAt', ...args, '-v', 'ON_ERROR_STOP=1'];
  async function invoke(tool, options) {
    return exec(join(binaries, tool), options, { env, timeout: 20_000, maxBuffer: 2_000_000 });
  }
  async function query(db, sql) {
    const { stdout } = await invoke('psql', [...psql, '--dbname', db, '--command', sql]);
    return stdout.trim();
  }
  assert.equal(await query(seed, `
    select current_user = 'postgres' and inet_server_addr() is null
      and current_setting('listen_addresses') = ''
      and current_setting('server_version_num')::int between 170000 and 179999
      and not zooget_private.production_pilot_is_designated()
      and not exists (select 1 from pg_extension where extname in ('pg_cron', 'pg_net', 'wrappers'))
      and not exists (select 1 from auth.users)
      and not exists (select 1 from storage.objects)
      and not exists (select 1 from zooget_private.checkout_reservations)
      and not exists (select 1 from zooget_private.checkout_payments);
  `), 't', 'Expected pristine PostgreSQL 17 migration fixture with TCP and outbound jobs disabled');

  // If this exact database already exists, createdb fails before this run can perform any cleanup.
  await invoke('createdb', [...args, '--maintenance-db', 'postgres', '--template', seed, database]);
  const sessions = [];
  const available = [];
  const waiting = [];
  const stock = { [rice]: buyers.length + 1, [dal]: 2 * buyers.length + 1, [lastUnit]: 1 };
  async function close() {
    await Promise.all(sessions.map(session => session.close()));
    await invoke('dropdb', [...args, '--maintenance-db', 'postgres', database]);
  }
  try {
    const source = await readFile(new URL('./checkout-concurrency-seed.sql', import.meta.url), 'utf8');
    assert.ok(buyers.every(buyer => uuid.test(buyer.id)));
    const fixture = source.replace("'zooget_checkout_concurrency'", `'${database}'`)
      .replace('/* test customers */', buyers.map(({ id }) => `('${id}')`).join(','))
      .replace('/* test stock */', `('${rice}',2500,${stock[rice]}),('${dal}',1700,${stock[dal]}),('${lastUnit}',900,1)`);
    assert.ok(!fixture.includes('/* test '), 'Fixture placeholders must all be expanded');
    await query(database, fixture);
    const ledger = await readFile(new URL('./checkout-concurrency-ledger.sql', import.meta.url), 'utf8');
    for (let i = 0; i < 8; i++) {
      sessions.push(sqlSession(join(binaries, 'psql'), [...psql, '--dbname', database], env));
    }
    await Promise.all(sessions.map(session => session.query('select to_jsonb(true);').then(result => assert.equal(result, true))));
    available.push(...sessions);
    async function pooled(step, sql) {
      const start = performance.now();
      const session = available.pop() ?? await new Promise(resolve => waiting.push(resolve));
      try {
        return await session.query(sql);
      } finally {
        observe(step, performance.now() - start);
        if (waiting.length) waiting.shift()(session);
        else available.push(session);
      }
    }
    return {
      close, stock,
      rpc(name, role, params, customer) {
        assert.ok(Object.hasOwn(rpc, name), 'Unexpected local RPC');
        const [allowedRole, rows, fields] = rpc[name];
        assert.equal(role, allowedRole, 'Unexpected local RPC role');
        assert.deepEqual(Object.keys(params).sort(), Object.keys(fields).sort(), 'Unexpected local RPC argument keys');
        assert.ok(role !== 'authenticated' || uuid.test(customer), 'Expected isolated buyer identity');
        const payload = `convert_from(decode('${encodedJson(params)}', 'hex'), 'UTF8')::jsonb`;
        const values = Object.entries(fields).map(([field, type]) =>
          `(${payload} ${type === 'jsonb' ? '->' : '->>'} '${field}')::${type}`);
        const call = `public.${name}(${values.join(', ')})`;
        const identity = customer ? `set local request.jwt.claim.sub = '${customer}';` : '';
        return pooled(name, `begin; set local role ${role}; ${identity}
          select ${rows ? `coalesce(jsonb_agg(r), '[]'::jsonb) from (select * from ${call}) r` : `to_jsonb(${call})`}; commit;`);
      },
      processQueue() {
        return pooled('process_webhook_queue', 'select zooget_private.process_staging_razorpay_webhook_queue_v1(10);');
      },
      async ledger() {
        const result = JSON.parse(await query(database, ledger));
        result.queue = JSON.parse(await query(database, `
          select jsonb_build_object(
            'active', (select count(*) from pgmq.q_zooget_staging_razorpay_capture),
            'archived', (select count(*) from pgmq.a_zooget_staging_razorpay_capture),
            'inbox', (select coalesce(jsonb_object_agg(provider_payment_id, state), '{}'::jsonb)
              from zooget_private.staging_razorpay_webhook_inbox)
          );
        `));
        return result;
      }
    };
  } catch (error) {
    await close();
    throw error;
  }
}
