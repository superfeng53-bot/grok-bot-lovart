#!/usr/bin/env node
/**
 * Seedream 5.5 (seedream/seedream-5-5) Canvas prep — FREE image path.
 *   1. Ensure canvas project_id (saveProject if missing)
 *   2. Pricing + free-account gate: balance >= price + margin (default 1)
 *   3. Presign-temp + PUT upload reference images (0–10)
 *   4. Build create-body.json matching canvas image create (original_input_args shape)
 *
 * NEVER POSTs /v1/generator/tasks (billable create → lovart-wan-create-once.cjs /
 * lovart-seedream-submit-once.cjs).
 *
 * Observed (2026-12-08): 9:16 · 1.5K → 1152×2048, base 3 + 1/ref image.
 * Refs hang as input_args.image: string[] (URLs), NOT Wan image_list roles.
 */
'use strict';

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const dns = require('dns');
const { spawnSync, execSync } = require('child_process');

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

function resolveWasm(explicit) {
  return firstExisting([
    explicit,
    process.env.LOVART_WASM,
    '/tmp/lovart-wasm/sign.wasm',
    '/Volumes/外接硬盘/短视频/.tmp/lovart-20261118/wasm/sign.wasm',
  ]);
}

if (typeof dns.setDefaultResultOrder === 'function') {
  dns.setDefaultResultOrder('ipv4first');
}

const BOT_BIN = resolveBotBin();
const SIGN_SCRIPT = path.join(BOT_BIN, 'lovart-wan-sign-headers.cjs');
const GENERATOR = 'seedream/seedream-5-5';

/** Observed UI dims; fall back to OpenAPI 2K map scaled. */
const DIMS = {
  '1K': {
    '1:1': [1024, 1024],
    '9:16': [576, 1024],
    '16:9': [1024, 576],
    '3:4': [768, 1024],
    '4:3': [1024, 768],
    '2:3': [682, 1024],
    '3:2': [1024, 682],
  },
  '1.5K': {
    '1:1': [1536, 1536],
    '9:16': [1152, 2048], // clothing-set A 2026-12-08
    '16:9': [2048, 1152],
    '3:4': [1152, 1536],
    '4:3': [1536, 1152],
    '2:3': [1024, 1536],
    '3:2': [1536, 1024],
  },
  '2K': {
    '1:1': [2048, 2048],
    '9:16': [1440, 2560],
    '16:9': [2560, 1440],
    '3:4': [1776, 2368], // cover v5 observed
    '4:3': [2368, 1776],
    '2:3': [1664, 2496],
    '3:2': [2496, 1664],
    '21:9': [3024, 1296],
    '9:21': [1296, 3024],
  },
  '3K': {
    '1:1': [3072, 3072],
    '9:16': [2160, 3840],
    '16:9': [3840, 2160],
    '3:4': [2304, 3072],
    '4:3': [3072, 2304],
  },
};

function arg(name, def) {
  const i = process.argv.indexOf(name);
  return i >= 0 ? process.argv[i + 1] : def;
}
function has(f) {
  return process.argv.includes(f);
}
function fail(msg, code = 1) {
  console.error('ERROR:', msg);
  process.exit(code);
}

function signHeaders(wasmPath) {
  const env = { ...process.env };
  for (const k of Object.keys(env)) {
    if (/proxy/i.test(k) && !/no_proxy/i.test(k)) delete env[k];
  }
  env.NO_PROXY = '*';
  env.no_proxy = '*';
  const r = spawnSync(process.execPath, [SIGN_SCRIPT, '--wasm', wasmPath], {
    encoding: 'utf8',
    env,
    timeout: 30000,
  });
  if (r.status !== 0) fail('sign failed: ' + (r.stderr || r.stdout || ''), 1);
  return JSON.parse(r.stdout.trim());
}

function baseHeaders(token, extra = {}) {
  return {
    token,
    Accept: 'application/json',
    'Content-Type': 'application/json',
    'accept-language': 'zh-CN',
    Referer: 'https://www.lovart.ai/',
    Origin: 'https://www.lovart.ai',
    'User-Agent':
      'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/156.0.0.0 Safari/537.36',
    ...extra,
  };
}

function resolveDims(resolution, aspect) {
  const table = DIMS[resolution] || DIMS['1.5K'];
  const pair = table[aspect];
  if (pair) return { width: pair[0], height: pair[1] };
  // fallback: parse "W:H" keep 1.5K 9:16 style
  const [a, b] = aspect.split(':').map(Number);
  if (a && b) {
    const long = resolution === '1K' ? 1024 : resolution === '2K' ? 2048 : resolution === '3K' ? 3072 : 1536;
    if (a >= b) return { width: long, height: Math.round((long * b) / a) };
    return { height: long, width: Math.round((long * a) / b) };
  }
  return { width: 1152, height: 2048 };
}

function iconFor(aspect) {
  const [a, b] = aspect.split(':').map(Number);
  if (a && b) return a >= b ? [a, b] : [b, a];
  return [16, 9];
}

function probeImage(file) {
  try {
    const out = execSync(
      `ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x ${JSON.stringify(file)}`,
      { encoding: 'utf8' }
    ).trim();
    const [w, h] = out.split('x').map(Number);
    if (w && h) return { width: w, height: h };
  } catch (_) {}
  try {
    const buf = fs.readFileSync(file);
    if (buf[0] === 0x89 && buf[1] === 0x50) {
      return { width: buf.readUInt32BE(16), height: buf.readUInt32BE(20) };
    }
    if (buf[0] === 0xff && buf[1] === 0xd8) {
      let i = 2;
      while (i < buf.length - 9) {
        if (buf[i] !== 0xff) {
          i++;
          continue;
        }
        const marker = buf[i + 1];
        if (marker === 0xd8 || marker === 0xd9) {
          i += 2;
          continue;
        }
        const len = buf.readUInt16BE(i + 2);
        if (marker >= 0xc0 && marker <= 0xc3) {
          return { height: buf.readUInt16BE(i + 5), width: buf.readUInt16BE(i + 7) };
        }
        i += 2 + len;
      }
    }
  } catch (_) {}
  return { width: 1024, height: 1024 };
}

function mimeFor(file) {
  const ext = path.extname(file).toLowerCase().replace('.', '');
  if (ext === 'png') return 'image/png';
  if (ext === 'jpg' || ext === 'jpeg') return 'image/jpeg';
  if (ext === 'webp') return 'image/webp';
  return 'application/octet-stream';
}

async function ensureProjectId(projectJsonPath, projectName, token, wasmPath) {
  if (fs.existsSync(projectJsonPath)) {
    try {
      const prev = JSON.parse(fs.readFileSync(projectJsonPath, 'utf8'));
      const pid = prev.project_id || prev.projectId;
      if (pid) return String(pid);
    } catch (_) {}
  }
  if (has('--dry-run-placeholders')) {
    const pid = 'dry-run-project';
    fs.mkdirSync(path.dirname(projectJsonPath), { recursive: true });
    fs.writeFileSync(
      projectJsonPath,
      JSON.stringify({ project_id: pid, projectName, dry_run: true }, null, 2)
    );
    return pid;
  }
  const sig = signHeaders(wasmPath);
  const res = await fetch('https://www.lovart.ai/api/canva/project/saveProject', {
    method: 'POST',
    headers: baseHeaders(token, sig),
    body: JSON.stringify({ projectName, projectType: 3 }),
  });
  const txt = await res.text();
  let j;
  try {
    j = JSON.parse(txt);
  } catch {
    fail(`saveProject non-JSON (${res.status}): ${txt.slice(0, 200)}`);
  }
  const data = j && j.data;
  const pid = data && typeof data === 'object' ? data.projectId || data.project_id || data.id : data;
  if (!pid) fail(`saveProject failed (${res.status}): ${txt.slice(0, 250)}`);
  fs.mkdirSync(path.dirname(projectJsonPath), { recursive: true });
  fs.writeFileSync(
    projectJsonPath,
    JSON.stringify(
      {
        project_id: String(pid),
        projectName,
        canvas_url: `https://www.lovart.ai/canvas?projectId=${pid}`,
        created_at: new Date().toISOString(),
      },
      null,
      2
    )
  );
  return String(pid);
}

async function checkPricingGate(token, plainPrompt, aspect, resolution, width, height, imageUrls, margin) {
  const priceBody = {
    generator_name: GENERATOR,
    input_args: {
      prompt: plainPrompt.slice(0, 500),
      aspect_ratio: aspect,
      resolution,
      width,
      height,
      ...(imageUrls.length ? { image: imageUrls } : {}),
    },
  };
  const r = await fetch('https://lgw.lovart.ai/v1/generator/pricing', {
    method: 'POST',
    headers: baseHeaders(token),
    body: JSON.stringify(priceBody),
  });
  const txt = await r.text();
  let j;
  try {
    j = JSON.parse(txt);
  } catch {
    fail(`pricing non-JSON (${r.status}): ${txt.slice(0, 200)}`, 3);
  }
  const balanceBefore = j?.data?.balance;
  const price =
    j?.data?.price ?? j?.data?.credit ?? j?.data?.cost ?? j?.data?.price_detail?.total_price;
  const remainingAfter =
    balanceBefore != null && price != null ? Number(balanceBefore) - Number(price) : null;
  const need = Number(price) + Number(margin);
  if (
    balanceBefore == null ||
    price == null ||
    Number(balanceBefore) < need ||
    !(remainingAfter >= 0)
  ) {
    fail(
      `GATE_FAIL: balance=${balanceBefore}, price=${price}, need>=${need} (price+margin ${margin}), remainingAfter=${remainingAfter}, raw=${txt.slice(0, 300)}`,
      3
    );
  }
  return {
    balanceBefore: Number(balanceBefore),
    price: Number(price),
    margin: Number(margin),
    remainingAfter,
    price_detail: j?.data?.price_detail || null,
  };
}

async function uploadImage(filePath, idx, token) {
  if (!fs.existsSync(filePath)) fail(`missing image: ${filePath}`, 2);
  const filename = path.basename(filePath);
  const mime = mimeFor(filePath);
  const buf = fs.readFileSync(filePath);
  const tries = [
    { filename, content_type: mime },
    { file_name: filename, content_type: mime },
    { name: filename, contentType: mime },
  ];
  let preJson = null;
  let preStatus = 0;
  let preTxt = '';
  for (const body of tries) {
    const rr = await fetch('https://lgw.lovart.ai/v1/kit/presign-temp', {
      method: 'POST',
      headers: baseHeaders(token),
      body: JSON.stringify(body),
    });
    preStatus = rr.status;
    preTxt = await rr.text();
    try {
      preJson = JSON.parse(preTxt);
    } catch {
      preJson = null;
    }
    if (preJson && (preJson.code === 'SUCCESS' || preJson.code === 0)) break;
  }
  if (!preJson || (preJson.code !== 'SUCCESS' && preJson.code !== 0)) {
    fail(`presign failed for ${filename} (${preStatus}): ${preTxt.slice(0, 300)}`);
  }
  const data = preJson.data || {};
  const uploadUrl = data.upload_url || data.uploadUrl;
  const fileUrl = data.file_url || data.fileUrl || data.url;
  if (!uploadUrl || !fileUrl) fail(`presign missing upload_url/file_url for ${filename}`);
  const putRes = await fetch(uploadUrl, {
    method: 'PUT',
    headers: { 'Content-Type': mime },
    body: buf,
  });
  if (putRes.status !== 200) fail(`PUT failed for ${filename}: HTTP ${putRes.status}`);
  const dims = probeImage(filePath);
  return {
    index: idx + 1,
    file: filePath,
    name: filename,
    mime,
    url: fileUrl,
    putStatus: putRes.status,
    width: dims.width,
    height: dims.height,
    fileSize: buf.length,
    format: mime,
  };
}

function buildCreateBody(projectId, plainPrompt, aspect, resolution, width, height, uploaded) {
  const imageUrls = uploaded.map((u) => u.url);
  const oudImages = uploaded.map((u) => ({
    url: u.url,
    type: 'image',
    width: u.width,
    height: u.height,
    format: u.format || u.mime,
    fileSize: u.fileSize,
  }));
  const original_unit_data = {
    generator_name: GENERATOR,
    generatorName: GENERATOR,
    prompt: plainPrompt,
    ratio: aspect,
    rawValue: aspect.split(':').reverse().join(':'),
    icon: iconFor(aspect),
    width,
    height,
    w: width,
    h: height,
    configWidth: width,
    configHeight: height,
    isFixedRatio: true,
    isAdaptiveSize: false,
    image: oudImages,
    resolution,
    quality: 'medium',
    count: 1,
    source_image: [],
    style_image: [],
    subject_image: [],
    fillColor: '#e6e6e6',
    name: '图像生成器 1',
    title: 'Image Generator',
  };
  const input_args = {
    prompt: plainPrompt,
    aspect_ratio: aspect,
    resolution,
    width,
    height,
    ...(imageUrls.length ? { image: imageUrls } : {}),
    original_unit_data,
  };
  return {
    cid: crypto.randomUUID(),
    project_id: projectId,
    generator_name: GENERATOR,
    input_args,
  };
}

async function main() {
  const tokenFile = arg('--token-file');
  const wasmPath = resolveWasm(arg('--wasm'));
  const projectJsonPath = arg('--project-json');
  const projectIdArg = arg('--project-id');
  const projectName = arg('--project-name', 'Seedream画布出图');
  const promptFile = arg('--prompt-file');
  const promptText = arg('--prompt');
  const imagesArg = arg('--images', '');
  const aspect = arg('--aspect', arg('--ratio', '9:16'));
  const resolution = arg('--resolution', '1.5K');
  const outDir = arg('--out-dir');
  const margin = Number(arg('--margin', '1'));
  const skipPricing = has('--skip-pricing');
  const skipUpload = has('--skip-upload') || has('--dry-run-placeholders');
  const reuseUrls = arg('--reuse-urls');

  if ((!tokenFile && !has('--dry-run-placeholders')) || (!promptFile && !promptText) || !outDir) {
    fail(
      'Usage: lovart-seedream-prep.cjs --token-file P --project-json P|--project-id ID --prompt-file P|--prompt TXT [--images a,b] --aspect 9:16 --resolution 1.5K --out-dir D [--margin 1] [--skip-pricing] [--reuse-urls JSON] [--dry-run-placeholders]',
      2
    );
  }
  if (!projectJsonPath && !projectIdArg) fail('need --project-json or --project-id', 2);

  const plainPrompt = promptFile
    ? fs.readFileSync(promptFile, 'utf8').trim()
    : String(promptText || '').trim();
  if (!plainPrompt) fail('empty prompt', 2);

  const imagePaths = imagesArg
    ? imagesArg
        .split(',')
        .map((s) => s.trim())
        .filter(Boolean)
    : [];
  if (imagePaths.length > 10) fail('image max 10', 2);

  const { width, height } = resolveDims(resolution, aspect);
  fs.mkdirSync(outDir, { recursive: true });

  let token = '';
  if (tokenFile) {
    if (!fs.existsSync(tokenFile)) fail(`missing token-file: ${tokenFile}`, 2);
    token = fs.readFileSync(tokenFile, 'utf8').trim();
  }

  let projectId = projectIdArg || null;
  if (!projectId) {
    if (!fs.existsSync(wasmPath) && !has('--dry-run-placeholders')) fail(`missing wasm: ${wasmPath}`, 2);
    projectId = await ensureProjectId(projectJsonPath, projectName, token, wasmPath);
  } else if (projectJsonPath) {
    fs.mkdirSync(path.dirname(projectJsonPath), { recursive: true });
    fs.writeFileSync(
      projectJsonPath,
      JSON.stringify(
        {
          project_id: projectId,
          projectName,
          canvas_url: `https://www.lovart.ai/canvas?projectId=${projectId}`,
        },
        null,
        2
      )
    );
  }

  let uploaded = [];
  if (reuseUrls && fs.existsSync(reuseUrls)) {
    const prev = JSON.parse(fs.readFileSync(reuseUrls, 'utf8'));
    uploaded = prev.uploaded || prev.uploaded_images || [];
  } else if (skipUpload) {
    uploaded = imagePaths.map((fp, i) => {
      const dims = fs.existsSync(fp) ? probeImage(fp) : { width: 512, height: 512 };
      const buf = fs.existsSync(fp) ? fs.readFileSync(fp) : Buffer.alloc(0);
      return {
        index: i + 1,
        file: fp,
        name: path.basename(fp || `ref${i + 1}.png`),
        mime: mimeFor(fp || 'x.png'),
        url: `https://a.lovart.ai/artifacts/user/dry-run-ref-${i + 1}.png`,
        putStatus: 200,
        dry_run: true,
        width: dims.width,
        height: dims.height,
        fileSize: buf.length || 1,
        format: mimeFor(fp || 'x.png'),
      };
    });
  } else {
    for (let i = 0; i < imagePaths.length; i++) {
      uploaded.push(await uploadImage(imagePaths[i], i, token));
    }
  }

  const imageUrlsForPrice = uploaded.map((u) => u.url).filter((u) => u && !String(u).includes('dry-run'));
  let gate = {
    balanceBefore: null,
    price: null,
    margin,
    remainingAfter: null,
    skipped: !!skipPricing,
  };
  if (!skipPricing) {
    if (!token) fail('token required for pricing', 2);
    // pricing with real URLs when available; else count placeholders as billable for gate estimate
    const urls =
      imageUrlsForPrice.length > 0
        ? imageUrlsForPrice
        : uploaded.map((u) => u.url);
    gate = {
      ...(await checkPricingGate(token, plainPrompt, aspect, resolution, width, height, urls, margin)),
      skipped: false,
    };
  }

  const urlsPath = path.join(outDir, 'uploaded-urls.json');
  fs.writeFileSync(
    urlsPath,
    JSON.stringify(
      {
        project_id: projectId,
        generator_name: GENERATOR,
        aspect,
        resolution,
        width,
        height,
        ...gate,
        uploaded,
        at: new Date().toISOString(),
      },
      null,
      2
    )
  );

  const createBody = buildCreateBody(
    projectId,
    plainPrompt,
    aspect,
    resolution,
    width,
    height,
    uploaded
  );
  const bodyPath = path.join(outDir, 'create-body.json');
  fs.writeFileSync(bodyPath, JSON.stringify(createBody, null, 2));

  const gatePath = path.join(outDir, 'GATE.json');
  fs.writeFileSync(
    gatePath,
    JSON.stringify(
      {
        ok: true,
        generator_name: GENERATOR,
        project_id: projectId,
        aspect,
        resolution,
        width,
        height,
        ...gate,
        body_path: bodyPath,
        urls_path: urlsPath,
        uploaded_images: uploaded.length,
        at: new Date().toISOString(),
      },
      null,
      2
    )
  );

  console.log(
    JSON.stringify(
      {
        ok: true,
        generator_name: GENERATOR,
        project_id: projectId,
        canvas_url: `https://www.lovart.ai/canvas?projectId=${projectId}`,
        aspect,
        resolution,
        width,
        height,
        ...gate,
        body_path: bodyPath,
        urls_path: urlsPath,
        gate_path: gatePath,
        uploaded_images: uploaded.length,
      },
      null,
      2
    )
  );
}

main().catch((e) => {
  console.error('FATAL:', e);
  process.exit(1);
});
