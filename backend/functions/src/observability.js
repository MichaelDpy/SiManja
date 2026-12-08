import { randomBytes } from 'node:crypto';

const operations = new Set([
  'getAccountDeletionStatus', 'requestAccountDeletion',
  'cancelAccountDeletion', 'sweepAccountDeletions', 'sendAiChatMessage',
]);
const codes = new Set([
  'cancelled', 'unknown', 'invalid-argument', 'deadline-exceeded', 'not-found',
  'already-exists', 'permission-denied', 'resource-exhausted',
  'failed-precondition', 'aborted', 'out-of-range', 'unimplemented', 'internal',
  'unavailable', 'data-loss', 'unauthenticated', 'user-not-found',
]);
const outcomes = new Set([
  'yielded', 'completed', 'failed', 'not-claimed', 'expired', 'error',
  'stage-complete', 'stage-not-reached', 'lease-lost', 'already-completed',
  'skipped',
]);
const stages = new Set(['transactions', 'profile', 'auth', 'done']);
const reasons = new Set([
  'requires-recent-login', 'unauthenticated', 'invalid-request-id',
  'invalid-lifecycle', 'deletion-not-cancellable', 'account-disabled',
  'account-not-found', 'lease-lost', 'lease-expired', 'job-uid-mismatch',
  'invalid-stage', 'invalid-worker', 'profile-remaining', 'auth-user-remaining',
  'lifecycle-mismatch', 'stage-not-done', 'backoff', 'lease-held',
  'deadline-exceeded', 'job-request-mismatch', 'already-completed',
  'invalid-payload', 'invalid-operation', 'usage-disabled', 'usage-rate-limit',
  'usage-config-invalid', 'usage-clock-invalid', 'usage-state-invalid',
  'usage-store-unavailable', 'ai-unavailable', 'ai-model-not-found',
  'ai-upstream-status',
]);

const pick = (value, allowed, fallback = 'unknown') => allowed.has(value) ? value : fallback;

function errorCode(error) {
  const value = error?.code;
  if (typeof value !== 'string') return 'unknown';
  return pick(value.replace(/^(auth|firestore|functions)\//, ''), codes);
}

/** Projection-only logger: no UID, messages, stacks, headers, paths or body.
 * emit receives only a fresh safe object. A broken/disabled logger never
 * changes the business result. No new transport or persistence is introduced.
 */
export function createObservability({ emit, enabled = () => process.env.SIMANJA_DIAGNOSTICS_ENABLED !== 'false' }) {
  return Object.freeze({
    begin(operation) {
      const correlationId = `diag_${randomBytes(16).toString('hex')}`;
      const safeOperation = pick(operation, operations);
      function write(severity, event, fields = {}) {
        try {
          if (!enabled()) return;
          emit(severity, {
            schema: 'simanja.diagnostic.v1',
            source: 'functions',
            operation: safeOperation,
            correlationId,
            event,
            ...fields,
          });
        } catch { /* Observability is never a dependency of account cleanup. */ }
      }
      return Object.freeze({
        correlationId,
        error(error) {
          let code = 'unknown';
          let reason = 'none';
          let status;
          try {
            code = errorCode(error);
            reason = error?.reason == null ? 'none' : pick(error.reason, reasons);
            if (Number.isInteger(error?.status) && error.status >= 100 && error.status <= 599) status = error.status;
          } catch { /* Even hostile getters must not replace the business error. */ }
          const expected = reason === 'usage-disabled' ||
            !['unknown', 'internal', 'unavailable', 'data-loss', 'deadline-exceeded'].includes(code);
          write(expected ? 'warn' : 'error', 'failure', { code, reason, ...(status && { status }) });
        },
        accepted() { write('info', 'requestAccepted'); },
        result(result = {}) {
          try {
            const { outcome, stage, reason } = result;
            write(['failed', 'error', 'expired'].includes(outcome) ? 'error' : 'info', 'sweepResult', {
              outcome: pick(outcome, outcomes),
              stage: stage == null ? 'none' : pick(stage, stages),
              reason: reason == null ? 'none' : pick(reason, reasons),
            });
          } catch {
            write('error', 'sweepResult', { outcome: 'unknown', stage: 'unknown', reason: 'unknown' });
          }
        },
      });
    },
  });
}

/** Correlation is server-generated; request body/headers cannot select it. */
export function instrumentCallable(operation, handler, { telemetry, mapError }) {
  return async (request) => {
    const context = telemetry.begin(operation);
    try {
      return await handler(request, context);
    } catch (error) {
      context.error(error);
      throw mapError(error, context.correlationId);
    }
  };
}
