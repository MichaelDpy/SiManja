import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  UsageError, planUsage, validateUsageInput, assertUsageEnabled,
  deletionWorkerEnabled, USAGE_POLICIES,
} from '../functions/src/usage-limits.js';
import { enforceUsage, consumeUsage, usageDocumentId } from '../functions/src/usage-quota.js';

const operation = 'requestAccountDeletion';
const now = 60_000 * 123;
const isError = (code, reason) => (error) => {
  assert.equal(error.code, code);
  assert.equal(error.reason, reason);
  return error instanceof UsageError;
};

test('C11: admits the allowance, rejects replay storms, resets only at the next window', () => {
  let state;
  for (let i = 0; i < USAGE_POLICIES[operation].limit; i++) state = planUsage(state, operation, now);
  assert.throws(() => planUsage(state, operation, now + 100), (error) => {
    assert.equal(error.retryAfterMs, 59_900);
    return isError('resource-exhausted', 'usage-rate-limit')(error);
  });
  assert.equal(planUsage(state, operation, now + 60_000).count, 1);
  assert.throws(() => planUsage(state, operation, now - 60_000), isError('unavailable', 'usage-state-invalid'));
  const priorHigherAllowance = {...state, count: 100};
  assert.throws(() => planUsage(priorHigherAllowance, operation, now), isError('resource-exhausted','usage-rate-limit'));
  assert.equal(planUsage(priorHigherAllowance, operation, now+60_000).count,1);
});

test('C11: malformed stored quota and clock do not reset the allowance', () => {
  for (const state of [{}, {count: -1}, {count: 1e100}, {...planUsage(null, operation, now), count: 0},
    {...planUsage(null, operation, now), operation: 'cancelAccountDeletion'}]) {
    assert.throws(() => planUsage(state, operation, now), isError('unavailable', 'usage-state-invalid'));
  }
  for (const time of [NaN, Infinity, -1, 1.5]) {
    assert.throws(() => planUsage(null, operation, time), isError('unavailable', 'usage-clock-invalid'));
  }
});

test('C11: exact payload shape and existing request ID bound, no arbitrary body', () => {
  validateUsageInput(operation, {requestId: 'req_valid123'});
  validateUsageInput('getAccountDeletionStatus', null);
  validateUsageInput('cancelAccountDeletion', {});
  for (const data of [[], 'text', 42, {uid:'target'}, {requestId: 'req_valid123', prompt: 'private'}, new Date()]) {
    assert.throws(() => validateUsageInput(operation, data), isError('invalid-argument', 'invalid-payload'));
  }
  for (const requestId of ['x', 'a'.repeat(65), {}, null]) {
    assert.throws(() => validateUsageInput(operation, {requestId}), (error) => error.reason === 'invalid-request-id');
  }
  assert.throws(() => validateUsageInput('toString', {}), isError('invalid-argument', 'invalid-operation'));
});

test('C11: auth/input/kill switch reject before any database or business work', async () => {
  let io = 0;
  const db = {collection() { io++; throw new Error('unexpected I/O'); }};
  for (const data of [{}, {requestId: 'req_valid123'}]) {
    await assert.rejects(enforceUsage(db, {data}, operation), (error) => error.code === 'unauthenticated');
  }
  await assert.rejects(enforceUsage(db, {auth:{uid:'user'},data:{uid:'target'}}, operation), isError('invalid-argument', 'invalid-payload'));
  await assert.rejects(enforceUsage(db, {auth:{uid:'user'},data:{requestId:'req_valid123'}}, operation,
    {env:{SIMANJA_DELETION_REQUESTS_ENABLED:'false'}}), isError('unavailable', 'usage-disabled'));
  assert.equal(io, 0);
  assert.doesNotThrow(() => assertUsageEnabled('cancelAccountDeletion', {SIMANJA_DELETION_REQUESTS_ENABLED:'false'}));
  assert.doesNotThrow(() => assertUsageEnabled('getAccountDeletionStatus', {SIMANJA_DELETION_REQUESTS_ENABLED:'false'}));
});

test('C11: worker switch and invalid flag fail closed without clearing job state', () => {
  assert.equal(deletionWorkerEnabled({}), true);
  assert.equal(deletionWorkerEnabled({SIMANJA_DELETION_WORKER_ENABLED:'false'}), false);
  assert.throws(() => deletionWorkerEnabled({SIMANJA_DELETION_WORKER_ENABLED:'typo'}), isError('unavailable', 'usage-config-invalid'));
  assert.throws(() => assertUsageEnabled(operation, {SIMANJA_DELETION_REQUESTS_ENABLED:'0'}), isError('unavailable', 'usage-config-invalid'));
});

test('C11: storage failure fails closed with bounded transaction attempts and no raw exception', async () => {
  const secret = 'private@example.test token=private';
  const db = { collection: () => ({doc: () => ({})}), runTransaction: async (_action, options) => {
    assert.equal(options.maxAttempts, 3);
    throw new Error(secret);
  }};
  await assert.rejects(consumeUsage(db, 'user', operation), (error) => {
    assert.ok(!error.message.includes(secret));
    return isError('unavailable', 'usage-store-unavailable')(error);
  });
  assert.notEqual(usageDocumentId('A', operation), usageDocumentId('B', operation));
  assert.notEqual(usageDocumentId('A', operation), usageDocumentId('A', 'cancelAccountDeletion'));
  assert.match(usageDocumentId('private@example.test', operation), /^[a-f0-9]{64}$/);
});

test('B3: aiChat menolak requestId/conversationId bukan string', () => {
  const base = { requestId: 'req_1', conversationId: 'c-1', prompt: 'hi', disclosureVersion: 'v1', history: [] };
  const { requestId, ...noId } = base;
  for (const bad of [noId, { ...base, requestId: ['abc'] }, { ...base, requestId: { toString: () => 'abc' } },
    { ...base, conversationId: ['c1'] }]) {
    assert.throws(() => validateUsageInput('aiChat', bad), (e) => e.code === 'invalid-argument');
  }
  validateUsageInput('aiChat', { ...base });
});
