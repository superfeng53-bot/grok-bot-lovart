#!/usr/bin/env node
/**
 * Seedream 5.5 single-shot create: sign headers then invoke lovart-wan-create-once.cjs
 * in the same process chain (<100ms) so X-Send-Timestamp never expires.
 * Strictly NO retries. Reuses Wan ledger / postedOnce / intent fingerprint guards.
 *
 * Usage:
 *   lovart-seedream-submit-once.cjs --token-file P --wasm P --project ID --intent I --body P --out P [--balance-before N --max-price N]
 */
'use strict';

const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');

function firstExisting(cands, fallback) {
  for (const p of cands) {
    if (p && fs.existsSync(p)) return p;
  }
  return fallback || cands[0];
}

function resolveBotBin() {
  if (process.env.LOVART_BOT_BIN && fs.existsSync(path.join(process.env.LOVART_BOT_BIN, 'lovart-wan-create-once.cjs'))) {
    return process.env.LOVART_BOT_BIN;
  }
  const here = path.dirname(fs.realpathSync(__filename));
  if (fs.existsSync(path.join(here, 'lovart-wan-create-once.cjs'))) return here;
  return firstExisting(['/workspace/lovart-bot/bin', '/home/box/bin'], '/workspace/lovart-bot/bin');
}

function resolveShim() {
  return firstExisting([
    process.env.LOVART_NODE_SHIM,
    '/tmp/lovart-wasm/lovart-node-shim.cjs',
    '/Volumes/外接硬盘/短视频/.tmp/lovart-20261118/lovart-node-shim.cjs',
  ]);
}

const BOT_BIN = resolveBotBin();
const SIGN_SCRIPT = path.join(BOT_BIN, 'lovart-wan-sign-headers.cjs');
const CREATE_ONCE_SCRIPT = path.join(BOT_BIN, 'lovart-wan-create-once.cjs');
const SHIM_PATH = resolveShim();

function arg(name, def) {
  const i = process.argv.indexOf(name);
  return i >= 0 ? process.argv[i + 1] : def;
}

function cleanEnv(extra = {}) {
  const env = { ...process.env };
  for (const k of Object.keys(env)) {
    if (/proxy/i.test(k) && !/no_proxy/i.test(k)) delete env[k];
  }
  env.NO_PROXY = '*';
  env.no_proxy = '*';
  if (SHIM_PATH && fs.existsSync(SHIM_PATH)) {
    env.NODE_OPTIONS = `--require ${SHIM_PATH}`;
  }
  return { ...env, ...extra };
}

function main() {
  const tokenFile = arg('--token-file');
  const wasmPath = arg('--wasm', '/tmp/lovart-wasm/sign.wasm');
  const project = arg('--project');
  const intent = arg('--intent');
  const body = arg('--body');
  const out = arg('--out');
  const balanceBefore = arg('--balance-before');
  const maxPrice = arg('--max-price');

  if (!fs.existsSync(SIGN_SCRIPT) || !fs.existsSync(CREATE_ONCE_SCRIPT)) {
    console.error('missing wan scripts in', BOT_BIN);
    process.exit(2);
  }
  if (!tokenFile || !wasmPath || !project || !intent || !body || !out) {
    console.error(
      'Usage: lovart-seedream-submit-once.cjs --token-file P --wasm P --project ID --intent I --body P --out P [--balance-before N --max-price N]'
    );
    process.exit(2);
  }

  const token = fs.readFileSync(tokenFile, 'utf8').trim();
  const envBase = cleanEnv();

  const sigRes = spawnSync(process.execPath, [SIGN_SCRIPT, '--wasm', wasmPath], {
    encoding: 'utf8',
    env: envBase,
    timeout: 30000,
  });
  if (sigRes.status !== 0) {
    process.stderr.write(sigRes.stderr || sigRes.stdout || 'sign failed\n');
    process.exit(sigRes.status || 1);
  }
  const sigJson = sigRes.stdout.trim();

  const createArgs = [
    CREATE_ONCE_SCRIPT,
    '--project',
    project,
    '--intent',
    intent,
    '--body',
    body,
    '--out',
    out,
  ];
  if (balanceBefore != null) createArgs.push('--balance-before', String(balanceBefore));
  if (maxPrice != null) createArgs.push('--max-price', String(maxPrice));

  const createRes = spawnSync(process.execPath, createArgs, {
    encoding: 'utf8',
    env: cleanEnv({
      LOVART_TOKEN: token,
      LOVART_SIG_HEADERS_JSON: sigJson,
    }),
    timeout: 60000,
  });

  if (createRes.stdout) process.stdout.write(createRes.stdout);
  if (createRes.stderr) process.stderr.write(createRes.stderr);
  process.exit(createRes.status == null ? 1 : createRes.status);
}

main();
