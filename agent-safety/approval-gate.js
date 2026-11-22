'use strict';
// Human-approval gate for agent actions.
//
// Flow: the agent proposes an action; a person reviews it and approves the exact
// payload hash they saw; the executor runs it only if the payload it is about to
// send still hashes to that value. A payload changed after approval (by a later
// model turn, a retry, or injected content) is refused, as are reuse and expired approvals.

const { createHash, randomUUID } = require('node:crypto');

// Key order must not change the hash, so objects are serialized with sorted keys.
function canonical(value) {
  if (Array.isArray(value)) return `[${value.map(canonical).join(',')}]`;
  if (value && typeof value === 'object') {
    return `{${Object.keys(value).sort().map((k) => `${JSON.stringify(k)}:${canonical(value[k])}`).join(',')}}`;
  }
  return JSON.stringify(value);
}

function hashAction(action, payload) {
  return createHash('sha256').update(canonical({ action, payload })).digest('hex');
}

class ApprovalGate {
  constructor({ ttlMs = 15 * 60 * 1000, now = Date.now } = {}) {
    this.ttlMs = ttlMs;
    this.now = now;
    this.items = new Map();
  }

  /** Records a proposed action. Show `action`, `payload`, and `hash` to the approver. */
  propose(action, payload) {
    const id = randomUUID();
    const hash = hashAction(action, payload);
    this.items.set(id, { action, hash, status: 'proposed', proposedAt: this.now() });
    return { id, action, hash };
  }

  /** The approver confirms the hash they reviewed, not just the id. */
  approve(id, hash, approver) {
    const item = this.items.get(id);
    if (!item) return { ok: false, reason: 'UNKNOWN_ID' };
    if (item.status !== 'proposed') return { ok: false, reason: 'NOT_PENDING' };
    if (hash !== item.hash) return { ok: false, reason: 'HASH_MISMATCH' };
    if (!approver) return { ok: false, reason: 'APPROVER_REQUIRED' };
    Object.assign(item, { status: 'approved', approver, approvedAt: this.now() });
    return { ok: true };
  }

  reject(id, approver) {
    const item = this.items.get(id);
    if (!item || item.status !== 'proposed') return { ok: false, reason: item ? 'NOT_PENDING' : 'UNKNOWN_ID' };
    Object.assign(item, { status: 'rejected', approver });
    return { ok: true };
  }

  /**
   * Runs `handler(payload)` only if `payload` is exactly what was approved.
   * Single use: the approval is consumed before the handler runs, so a retry
   * after a crash needs a new approval rather than risking a double send.
   */
  async execute(id, action, payload, handler) {
    const item = this.items.get(id);
    if (!item) return { ok: false, reason: 'UNKNOWN_ID' };
    if (item.status !== 'approved') return { ok: false, reason: item.status === 'executed' ? 'ALREADY_EXECUTED' : 'NOT_APPROVED' };
    if (this.now() - item.approvedAt > this.ttlMs) return { ok: false, reason: 'APPROVAL_EXPIRED' };
    if (hashAction(action, payload) !== item.hash) return { ok: false, reason: 'PAYLOAD_CHANGED' };
    item.status = 'executed';
    return { ok: true, result: await handler(payload) };
  }
}

module.exports = { ApprovalGate, hashAction };
