# 画布 Seedream 5.5 · 纯请求出图（免费号）

出图默认模型：`seedream/seedream-5-5`（UI id 同名）。**CLI** `generate_image_seedream_v5_5` 平台 TOOL_FAILED，不可用；出图走画布。

手段优先级（对标 Wan／MAGI）：**纯请求 → CDP → computerUse**。

## 脚本（本仓 `bin/`；放到 box 后为 `/workspace/lovart-bot/bin/`，软链 `/home/box/bin/`）

| 脚本 | 用途 |
|------|------|
| `lovart-seedream-prep.cjs` | 上传参考图、组 create body、询价门闩（余额≥报价+余量）；**永不** POST create |
| `lovart-seedream-submit-once.cjs` | 同进程签名 + 唯一 `lovart-wan-create-once.cjs` |
| `lovart-seedream-poll-download.cjs` | 轮询 task，下载 png/jpg（`artifacts[].type=image`） |
| `lovart-seedream-pure-image.sh` | 外壳：ensure→token→prep→（dry-run 停｜allow-create-once→submit→poll） |

## 用法

```bash
# dry-run（默认）：写出 create-body.json + GATE.json，不扣分
lovart-seedream-pure-image.sh \
  --profile 6 \
  --project-id <canvasProjectId> \
  --prompt '短测…' \
  --images /path/ref.png \
  --aspect 9:16 --resolution 1.5K \
  --staging /workspace/lovart-upload-staging/seedream-demo \
  --dry-run

# 真跑（免费号；须同时两个开关；intent 进 ledger 防双扣）
lovart-seedream-pure-image.sh \
  --profile 6 \
  --project-id <canvasProjectId> \
  --prompt '短测…' \
  --images /path/ref.png \
  --aspect 9:16 --resolution 1.5K \
  --intent seedream-smoke-YYYYMMDD \
  --out-image /path/out.png \
  --staging /workspace/lovart-upload-staging/seedream-demo \
  --no-dry-run --allow-create-once
```

## Create schema（要点）

- `generator_name`: `seedream/seedream-5-5`
- `input_args.prompt` / `aspect_ratio` / `resolution` / `width` / `height`
- **参考图**：`input_args.image: string[]`（URL 列表，最多 10）；`original_unit_data.image: [{url,type,width,height,format,fileSize}]`
- 不是 Wan／MAGI 的 `image_list` + `@芯片` OUD 路径；出图无音频。
- 不要设置 `model_params.fast=true`。
- 样例：`docs/seedream-canvas-create-sample.json`
- 询价：`POST /v1/generator/pricing`；9:16·1.5K **base 3** + **每张参考 +1**（`image_count_surcharge`）。
- 完成产物：`artifacts[{type:"image", content:"https://…/artifacts/generator/….png"}]`

## 门闩

- **只用免费号**出图；充值号不出图。
- `balance >= price + margin`（默认 margin=1）。
- 计费 create 只许一次；失败停报，禁止换 schema 重 POST。

## 尺寸（画布实测优先）

- 9:16 · 1.5K → **1152×2048**（2026-12-08 服饰套 A）
- 3:4 · 2K → **1776×2368**（封面实测）
