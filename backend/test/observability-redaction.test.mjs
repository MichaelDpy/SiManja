import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createObservability, instrumentCallable } from '../functions/src/observability.js';

const sensitive = 'private@example.test password=secret token=jwt uid=private /users/private prompt=saldo';

test('C10: logging is a strict projection with no user/SDK text', () => {
  const logs = [];
  const telemetry = createObservability({ emit: (severity, payload) => logs.push({ severity, ...payload }) });
  const context = telemetry.begin('requestAccountDeletion');
  context.error(Object.assign(new Error(sensitive), { code: 'permission-denied', name: sensitive, details: { token: sensitive } }));
  context.error({ code: sensitive, message: sensitive, uid: sensitive });
  context.result({ uid: sensitive, outcome: sensitive, stage: sensitive, reason: sensitive });
  context.accepted();
  assert.equal(logs[0].severity, 'warn');
  assert.equal(logs[0].code, 'permission-denied');
  assert.equal(logs[1].severity, 'error');
  assert.equal(logs[1].code, 'unknown');
  assert.equal(logs[2].outcome, 'unknown');
  assert.equal(logs[2].stage, 'unknown');
  for (const event of logs) {
    assert.match(event.correlationId, /^diag_[a-f0-9]{32}$/);
    assert.equal(event.correlationId, context.correlationId);
    assert.ok(!JSON.stringify(event).includes(sensitive));
    for (const key of ['uid', 'email', 'password', 'token', 'message', 'stack', 'details', 'requestId']) {
      assert.equal(Object.hasOwn(event, key), false);
    }
  }
  assert.notEqual(telemetry.begin('cancelAccountDeletion').correlationId, context.correlationId);
  assert.equal(telemetry.begin(sensitive).correlationId.startsWith('diag_'), true);
});

test('C10: disabled/broken transport never prevents a handler result', async () => {
  let emitted = 0;
  for (const telemetry of [
    createObservability({ enabled: () => false, emit: () => { emitted++; } }),
    createObservability({ emit: () => { throw new Error(sensitive); } }),
  ]) {
    const handler = instrumentCallable('requestAccountDeletion', async (_request, context) => {
      context.accepted();
      return { created: true };
    }, { telemetry, mapError: () => assert.fail('success must remain success') });
    assert.deepEqual(await handler({ data: { correlationId: sensitive } }), { created: true });
  }
  assert.equal(emitted, 0);
});

test('C10: failure response and safe log share a server-generated correlation', async () => {
  const logs = [];
  const telemetry = createObservability({ emit: (_severity, payload) => logs.push(payload) });
  const original = Object.assign(new Error(sensitive), { code: 'internal' });
  const handler = instrumentCallable('requestAccountDeletion', async () => { throw original; }, {
    telemetry,
    mapError: (error, correlationId) => {
      assert.equal(error, original);
      return Object.assign(new Error('Permintaan belum dapat diproses.'), { correlationId });
    },
  });
  await assert.rejects(handler({ data: { correlationId: sensitive } }), (error) => {
    assert.equal(error.correlationId, logs[0].correlationId);
    assert.match(error.correlationId, /^diag_[a-f0-9]{32}$/);
    assert.ok(!error.message.includes(sensitive));
    return true;
  });
});

test('C10: event objects do not retain mutable error/context objects', () => {
  const logs = [];
  const context = createObservability({ emit: (_severity, payload) => logs.push(payload) }).begin('sweepAccountDeletions');
  const error = { code: 'unavailable', message: sensitive };
  context.error(error);
  error.code = sensitive;
  assert.equal(logs[0].code, 'unavailable');
  assert.equal(Object.hasOwn(logs[0], 'error'), false);
});

test('C10: worker failures trigger error severity while normal progress stays info', () => {
  const logs = [];
  const telemetry = createObservability({ emit: (severity, payload) => logs.push({severity, ...payload}) });
  const context = telemetry.begin('sweepAccountDeletions');
  context.result({outcome: 'failed', stage: 'auth', reason: 'auth-user-remaining'});
  context.result({outcome: 'completed', stage: 'done'});
  assert.equal(logs[0].severity, 'error');
  assert.equal(logs[0].reason, 'auth-user-remaining');
  assert.equal(logs[1].severity, 'info');
  assert.equal(logs[1].outcome, 'completed');
});

test('C10: hostile error/result getters cannot break the logging boundary', () => {
  const events = [];
  const context = createObservability({emit: (_severity, payload) => events.push(payload)}).begin('sweepAccountDeletions');
  const hostile = Object.defineProperty({}, 'code', {get() { throw new Error(sensitive); }});
  assert.doesNotThrow(() => context.error(hostile));
  assert.doesNotThrow(() => context.result(Object.defineProperty({}, 'stage', {get() { throw new Error(sensitive); }})));
  assert.equal(events.length, 2);
  assert.ok(!JSON.stringify(events).includes(sensitive));
});

test('C11: rate/kill-switch logs retain safe reasons without creating outage alerts for a pause', () => {
  const events=[];
  const context=createObservability({emit:(severity,payload)=>events.push({severity,...payload})}).begin('requestAccountDeletion');
  context.error({code:'resource-exhausted',reason:'usage-rate-limit',uid:sensitive,retryAfterMs:123});
  context.error({code:'unavailable',reason:'usage-disabled'});
  context.error({code:'unavailable',reason:'usage-store-unavailable'});
  assert.deepEqual(events.map((e)=>e.severity),['warn','warn','error']);
  assert.deepEqual(events.map((e)=>e.reason),['usage-rate-limit','usage-disabled','usage-store-unavailable']);
  assert.ok(!JSON.stringify(events).includes(sensitive));
});
