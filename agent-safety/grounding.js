'use strict';
// Grounding check for generated text: every figure the model writes must come
// from the facts it was given. Catches invented prices, counts, and percentages
// before a draft reaches a customer.
//
// Numbers are compared by value after removing thousands separators, so
// "$1,200.00" matches a fact of 1200. Spelled-out numbers ("three") and unit
// conversions (12% vs 0.12) are not handled; keep facts in the same form the
// text should use.

const NUMBER = /\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d+(?:\.\d+)?/g;

function numbersIn(value) {
  return (String(value).match(NUMBER) ?? []).map((raw) => ({ raw, value: Number(raw.replace(/,/g, '')) }));
}

/**
 * @param {string} text     Generated text to check.
 * @param {Array<number|string>} facts  Source facts; strings may contain several numbers.
 * @param {{ allow?: Array<number|string> }} [options]  Figures always permitted (e.g. 1 in "1 item").
 * @returns {string[]} Figures in `text` that appear in no fact, as written, in order, unique.
 */
function findUngrounded(text, facts, { allow = [] } = {}) {
  const known = new Set();
  for (const f of [...facts, ...allow]) {
    for (const n of numbersIn(f)) known.add(n.value);
  }
  const ungrounded = [];
  for (const n of numbersIn(text)) {
    if (!known.has(n.value) && !ungrounded.includes(n.raw)) ungrounded.push(n.raw);
  }
  return ungrounded;
}

module.exports = { findUngrounded };
