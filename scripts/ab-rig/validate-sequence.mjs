#!/usr/bin/env node
// Validate one or more A-B rig sequence files against the locked schema.
// Usage: node scripts/ab-rig/validate-sequence.mjs <file.json> [<file.json> ...]
// Exit 0 = all valid; exit 1 = any invalid (fail loud, per no-silent-fallback).
import { readFileSync } from 'node:fs';

const FLOWS   = new Set(['recognition', 'lighttable', 'rekey']);
const ACTORS  = new Set(['A', 'B', 'none']);
const ACTIONS = new Set(['signIn', 'buildWorld', 'importFixture', 'openLightTable',
  'enableProvenance', 'readProvenance', 'publishFlick', 'discardCut', 'rotateKey',
  'wait', 'confirmRecognised']);
const CHECKS  = new Set(['tree', 'eye']);
const ASSERTS = new Set(['provenance', 'marker', 'pocketAbsent', 'onTableCount', 'keyVersionAdvanced']);

function validate(path) {
  const errs = [];
  let doc;
  try { doc = JSON.parse(readFileSync(path, 'utf8')); }
  catch (e) { return [`${path}: not valid JSON — ${e.message}`]; }

  if (!FLOWS.has(doc.flow)) errs.push(`flow "${doc.flow}" not in {${[...FLOWS]}}`);
  if (typeof doc.description !== 'string' || !doc.description.trim())
    errs.push('description must be a non-empty string');
  if (!Array.isArray(doc.resetAccounts) || doc.resetAccounts.some(a => a !== 'A' && a !== 'B'))
    errs.push('resetAccounts must be an array drawn from ["A","B"]');
  if (!Array.isArray(doc.steps) || doc.steps.length === 0)
    errs.push('steps must be a non-empty array');

  (doc.steps || []).forEach((s, i) => {
    const at = `step[${i}] (n=${s && s.n})`;
    if (!Number.isInteger(s.n)) errs.push(`${at}: n must be an integer`);
    if (!ACTORS.has(s.actor)) errs.push(`${at}: actor "${s.actor}" not in {${[...ACTORS]}}`);
    if (!ACTIONS.has(s.action)) errs.push(`${at}: action "${s.action}" not in the actions enum`);
    if (typeof s.expect !== 'string' || !s.expect.trim()) errs.push(`${at}: expect must be non-empty prose`);
    if (!CHECKS.has(s.check)) errs.push(`${at}: check "${s.check}" not in {${[...CHECKS]}}`);
    if (s.args !== undefined && (typeof s.args !== 'object' || Array.isArray(s.args) || s.args === null))
      errs.push(`${at}: args, when present, must be an object`);
    if (s.assert !== undefined) {
      if (typeof s.assert !== 'object' || s.assert === null) errs.push(`${at}: assert must be an object`);
      else if (!ASSERTS.has(s.assert.kind)) errs.push(`${at}: assert.kind "${s.assert.kind}" not in the assert enum`);
      else validateAssert(s.assert, at, errs);
    }
  });

  // n values must be unique and strictly ascending — a driver runs them in file order.
  const ns = (doc.steps || []).map(s => s.n);
  if (ns.some((n, i) => i > 0 && !(n > ns[i - 1]))) errs.push('step n values must strictly ascend');

  return errs.map(e => `${path}: ${e}`);
}

function validateAssert(a, at, errs) {
  switch (a.kind) {
    case 'provenance':
      if (['kept', 'obscured', 'removed'].every(k => a[k] === undefined))
        errs.push(`${at}: provenance assert needs at least one of kept/obscured/removed`);
      if (a.comparator !== undefined && !['eq', 'gte'].includes(a.comparator))
        errs.push(`${at}: provenance.comparator must be "eq" or "gte"`);
      break;
    case 'marker':
      if (!Number.isInteger(a.faceIndex)) errs.push(`${at}: marker.faceIndex must be an integer`);
      if (typeof a.subject !== 'string' || !a.subject.trim())
        errs.push(`${at}: marker.subject must be a name string or "stranger"`);
      break;
    case 'pocketAbsent':
      if (typeof a.of !== 'string' || !a.of.trim()) errs.push(`${at}: pocketAbsent.of must be "original" or an id string`);
      break;
    case 'onTableCount':
      if (!Number.isInteger(a.count)) errs.push(`${at}: onTableCount.count must be an integer`);
      break;
    case 'keyVersionAdvanced':
      if (a.from !== undefined && !Number.isInteger(a.from)) errs.push(`${at}: keyVersionAdvanced.from, when present, must be an integer`);
      break;
  }
}

const files = process.argv.slice(2);
if (files.length === 0) { console.error('usage: validate-sequence.mjs <file.json> [...]'); process.exit(1); }
let bad = 0;
for (const f of files) {
  const errs = validate(f);
  if (errs.length) { bad++; errs.forEach(e => console.error('FAIL ' + e)); }
  else console.log('OK   ' + f);
}
process.exit(bad ? 1 : 0);
