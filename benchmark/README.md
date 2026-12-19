# Benchmark Suite

![Bash](https://img.shields.io/badge/Bash-4EAAA5?style=for-the-badge&logo=gnu-bash&logoColor=white) ![cURL](https://img.shields.io/badge/cURL-07143E?style=for-the-badge&logo=curl&logoColor=white) ![gawk](https://img.shields.io/badge/gawk-005C4F?style=for-the-badge&logo=gnu&logoColor=white) ![Docker](https://img.shields.io/badge/Docker-2496ED?style=for-the-badge&logo=docker&logoColor=white)

by Renato Perini (mjordan79)

Curl-based benchmark suite for vLLM deployments. No Python, no external dependencies beyond `bash`, `curl`, `gawk`, `date`.

The suite is **model-agnostic**: it lives at the workspace root (outside any model directory) and targets any supported deployment -- selected positionally at invocation time (default `qwen`).

## Structure

```
benchmark/
├── run.sh              # Master runner -- auto-detects config from the selected model's .env
├── compare.sh          # Side-by-side comparison of two runs
├── warmup.sh           # Triton kernel pre-compilation warmup
├── lib.sh              # Shared library (curl wrapper, metrics, reporting)
├── tests/
│   ├── 01_simple_chat.sh        # Short single-turn Q&A
│   ├── 02_long_context.sh       # Long prefill (~4000 input tokens)
│   ├── 03_code_generation.sh    # Code generation (Python)
│   ├── 04_reasoning.sh          # Math/logic with thinking enabled
│   ├── 05_tool_calling.sh       # Function calling
│   ├── 06_long_output.sh        # Long output (up to 4096 tokens)
│   ├── 07_multi_turn.sh         # Multi-turn conversation (3 turns)
│   └── 08_mixed_workload.sh     # Mixed task types (Q&A, code, reasoning, translation)
└── results/                # gitignored -- raw data and generated reports
    ├── <model_label>/
    │   ├── results_YYYYMMDD_HHMMSS.tsv   # Raw TSV data
    │   └── report_YYYYMMDD_HHMMSS.md     # Markdown report
    └── comparison/
        └── comparison_YYYYMMDD_HHMMSS.md # Side-by-side report (compare.sh)
```

## Configuration

All configuration is auto-detected from the **selected model's** `.env` and `docker-compose.yml`.

### Target selection

The model is selected as the first positional argument (default `qwen`):

| Selector | Deployment directory | Container | Host port |
|----------|----------------------|-----------|-----------|
| `qwen` (default) | `vllm-qwen-3.8-27b-nvfp4/` | `vllm-qwen-server` | 1235 |
| `muse` | `vllm-muse-glimmer-30b-nvfp4/` | `vllm-museglimmer-server` | 1236 |
| `nemotron` | `vllm-nemotron-3.5-30b-a3b-nvfp4/` | `vllm-nemotron-server` | 1237 |
| `sglang` | `sglang-qwen3.8-27b-nvfp4/` | `sglang-qwen-server` | 1238 |
| `gemma4` | `vllm-gemma-4-26b-a4b-nvfp4/` | `vllm-gemma4-server` | 1239 |
| `qwen4-strata` | `strata-qwen4-35b-a3b-nvfp4/` | `strata-qwen4-server` | 1240 |
| `qwen4-basalt` | `basalt-qwen4-35b-a3b-nvfp4/` | `basalt-qwen4-server` | 1240 |
| `muse-basalt` | `basalt-muse-glimmer-1.5-30b-nvfp4/` | `basalt-muse-server` | 1242 |

The mapping lives in `lib.sh` (`MODEL_QWEN_DIR` / `MODEL_MUSE_DIR` / `MODEL_SGLANG_DIR` / `MODEL_NEMOTRON_DIR` / `MODEL_GEMMA4_DIR` / `MODEL_STRATA_DIR` / `MODEL_BASELT_DIR` / `MODEL_BASELT_MUSE_DIR`) -- renaming a deployment directory only requires updating that table. The host port and container name are parsed from the selected model's `docker-compose.yml`, and all other variables come from its `.env`:

| .env Variable | Auto-Derived | Used For |
|---------------|--------------|----------|
| `LETSENCRYPT_DOMAIN` | -> `BASE_URL` | `https://<domain>` if the domain resolves, else `http://localhost:<port>` (port from the model's compose) |
| *(docker -> .env)* | -> `API_KEY` | Recovered live from the running container via `docker exec <container>` / `docker compose exec`; if docker is unreachable (e.g. WSL without interop), falls back to `VLLM_API_KEY` from the model's `.env`, then an interactive prompt. The Strata stack names the variable `API_KEY` (not `VLLM_API_KEY`); if it is already set in the environment, that value is used as the fallback |
| `MODEL_NAME` | -> `MODEL_LABEL` | Result directory naming |
| `QUANTIZATION` | -> `MODEL_LABEL` | Appended to model label (e.g., `unsloth/Qwen3.8-27B-NVFP4 (compressed-tensors)`) |

No manual config files needed. The scripts read the model deployment state directly.

## Prerequisites

- `bash` (5.0+)
- `curl` (with `-k` support for SSL)
- `gawk` (uses the gawk-only `asorti` in `run.sh` and `compare.sh`; plain `mawk`/`awk` will not work)
- `date` with `%N` support (nanoseconds)

No `jq` required -- all JSON parsing is handled via `gawk`/`sed`.

## Usage

> Scripts are committed without the executable bit (Windows convention) -- invoke with `bash`.

### 1. Warmup (required before benchmarking)

```bash
cd benchmark
bash warmup.sh            # default model (qwen)
bash warmup.sh muse       # target Muse Glimmer (vLLM)
bash warmup.sh sglang     # target Qwen 3.8 27B (SGLang)
bash warmup.sh nemotron   # target Nemotron 3.5 30B A3B (vLLM)
bash warmup.sh qwen4-strata  # target Qwen4 35B A3B (Strata)
bash warmup.sh qwen4-basalt  # target Qwen4 35B A3B (Basalt)
bash warmup.sh muse-basalt   # target Muse Glimmer 1.5 30B (Basalt)
```

Auto-detects the selected model's `.env`, recovers the API key via Docker, and sends diverse prompts to pre-compile Triton kernels. **Skip this and your first iteration will be artificially slow.**

### 2. Run benchmarks

```bash
# All tests, default model (qwen)
bash run.sh

# All tests, Muse Glimmer (vLLM)
bash run.sh muse

# All tests, Qwen 3.8 27B on SGLang
bash run.sh sglang

# All tests, Nemotron 3.5 30B A3B (vLLM)
bash run.sh nemotron

# All tests, Qwen4 35B A3B on Strata
bash run.sh qwen4-strata

# All tests, Qwen4 35B A3B on Basalt
bash run.sh qwen4-basalt

# All tests, Muse Glimmer 1.5 30B on Basalt
bash run.sh muse-basalt

# Single test for a model
bash run.sh muse 03_code_generation
bash run.sh sglang 01_simple_chat
bash run.sh nemotron 02_long_context
bash run.sh qwen4-strata 01_simple_chat
bash run.sh qwen4-basalt 01_simple_chat
bash run.sh muse-basalt 01_simple_chat

# Backward-compatible: test name only, default model
bash run.sh 01_simple_chat
```

### 3. Compare results

```bash
bash compare.sh 'results/unsloth_Qwen3-8-27B-NVFP4-(compressed-tensors)' 'results/RedHatAI-Muse-Glimmer-30B-NVFP4-(compressed-tensors)'
```

Directory names are produced by `run.sh` from `MODEL_NAME + " (${QUANTIZATION})"` sanitized via `tr` (`/` -> `_`, `.` -> `-`, space -> `-`). The markdown report is written to `results/comparison/`.

## Metrics

| Metric | Description | Better |
|--------|-------------|--------|
| **TTFT** | Time To First Token (ms) | Lower |
| **Total** | End-to-end latency (ms) | Lower |
| **TPS** | Tokens Per Second | Higher |
| **InTok** | Input/prompt tokens | -- |
| **OutTok** | Output/completion tokens | -- |

## Test Matrix

| Test | Input | Output | Path | Purpose |
|------|-------|--------|------|---------|
| `simple_chat` | ~15 tok | ~50 tok | Standard | Baseline latency |
| `long_context` | ~4000 tok | ~50 tok | Long prefill | Prefill throughput |
| `code_generation` | ~50 tok | ~300 tok | Code | Code output quality + speed |
| `reasoning` | ~40 tok | ~500 tok | Thinking | CoT/reasoning path |
| `tool_calling` | ~100 tok | ~30 tok | Tools | Function calling overhead |
| `long_output` | ~80 tok | ~2000 tok | Long decode | Sustained generation TPS |
| `multi_turn` | 15->100->200 tok | ~100 tok/turn | Growing context | Context window scaling |
| `mixed_workload` | varies | varies | All | Realistic mixed pattern |

## Output Format

Raw results are TSV (tab-separated):

```
Test    Iteration    InputTokens    OutputTokens    TTFT_ms    Total_ms    TPS
simple_chat    1    15    52    245    1890    27.51
simple_chat    2    15    48    238    1750    27.43
simple_chat    3    15    51    241    1820    28.02
```

## Notes

- Concurrency differs by target: qwen, muse and gemma4 run with `MAX_NUM_SEQS=1` (one concurrent request), nemotron with `MAX_NUM_SEQS=8`, the sglang target with `MAX_RUNNING_REQUESTS=2`, and the qwen4-strata, qwen4-basalt and muse-basalt targets with `PARALLEL=1` (same one-at-a-time regime as `MAX_NUM_SEQS=1`). The suite issues requests sequentially; TPS across targets is comparable only within the same concurrency regime.
- Run both deployments (qwen vs muse) on the **same hardware, same load** for a fair comparison.
- GPU temperature affects performance. Let the system stabilize between runs.
- The warmup script is not optional -- Triton kernel compilation on first use adds significant latency.

### vLLM v0.28.0 Specifics

- **No usage in SSE chunks**: vLLM v0.28.0 does NOT send `usage` in streaming chunks. Token counts are extracted from non-streaming responses (`stream=false`) for authoritative counts.
- **TTFT from metrics**: Non-streaming responses include `metrics.time_to_first_token_ms` for accurate TTFT measurement.
- **Reasoning/Thinking**: Model uses `"reasoning"` field during thinking phase, `"content"` for final response. `json_get_delta_content()` handles both.
- **Health endpoint**: `/health` returns HTTP 200 with **empty body** (no JSON). Use `/v1/models` for model verification (requires auth).

### SGLang Specifics (selector `sglang`)

The SGLang deployment exposes the same OpenAI-compatible API but differs in two
ways that the suite handles automatically in `lib.sh` (`run_chat_stream`):

- **No `metrics` block in non-streaming responses**: SGLang does not report
  `metrics.time_to_first_token_ms`, so wall-clock TTFT would degenerate to
  Total. Instead of forcing `stream=false`, the SGLang branch keeps the
  streaming request and adds `stream_options: {"include_usage": true}`:
  token counts come from the trailing usage chunk (empty `choices`, then
  `data: [DONE]`), and TTFT is measured as the first chunk carrying a
  non-empty `content` / `reasoning_content` / `reasoning` delta.
- **API key location**: the SGLang stack persists the key at
  `/root/.sglang-key/.api_key` (compose service `sglang`), vs
  `/root/.vllm-key/.api_key` (service `vllm`). `recover_api_key` picks the
  path per engine; the `.env` fallback (`VLLM_API_KEY`) is shared by both.
  The Strata and Basalt stacks follow the same `/root/.<engine>-key/.api_key`
  convention (services `strata` and `basalt`).

### Strata Specifics (selector `qwen4-strata`)

The Strata deployment is OpenAI-compatible but has its own quirks that
`lib.sh` handles automatically:

- **Response shape**: non-streaming responses carry no `metrics` block, so
  the suite runs the default wall-clock path (same as the vLLM fallback).
  Token counts still come from `usage`; TTFT is wall-clock, which slightly
  overestimates the engine's own time-to-first-token (the engine reports
  `timings.prompt_ms` and a `first_engine_token_s` per request via `/metrics`).
- **Version route**: Strata has no `/version` endpoint. `fetch_server_version`
  falls back to the JSON `/metrics` endpoint (`engine.version`) on the direct
  port, using the recovered API key.
- **API key location and variable name**: the key lives at
  `/root/.strata-key/.api_key` (compose service `strata`, same
  `/root/.<engine>-key/.api_key` convention as the vLLM/SGLang stacks),
  and the stack's `.env` uses `API_KEY` rather than `VLLM_API_KEY` -- so
  the `.env` fallback works when the variable is already exported in the
  environment.
- **Single-stream serving**: the stack runs with `PARALLEL=1` (expert-arena
  LOOP design), so keep benchmark concurrency at one request, like the
  `MAX_NUM_SEQS=1` targets.

### Basalt Specifics (selectors `qwen4-basalt` and `muse-basalt`)

Both Basalt deployments are OpenAI-compatible but have their own quirks
that `lib.sh` handles automatically:

- **Response shape**: non-streaming responses carry no `metrics` block, so
  the suite runs the default wall-clock path (same as Strata). Token counts
  come from `usage`; TTFT is wall-clock.
- **Version route**: Basalt has no `/version` endpoint. `fetch_server_version`
  falls back to the JSON `/metrics` endpoint (`engine.version`) on the direct
  port, using the recovered API key.
- **API key location and variable name**: the key lives at
  `/root/.basalt-key/.api_key` (compose service `basalt`, same
  `/root/.<engine>-key/.api_key` convention as the other stacks), and the
  stack's `.env` uses `API_KEY` rather than `VLLM_API_KEY`.
- **Served model name**: Basalt exposes the pack's name, not the long
  vLLM-style identifier: `Qwen4-35B-A3B` for `qwen4-basalt`,
  `Muse-Glimmer-1.5-30B-NVFP4` for `muse-basalt` (confirm via `/v1/models`
  on first boot; the config's `alias` field pins it if the pack default
  ever changes).
- **Single-stream serving**: the stack runs with `PARALLEL=1` (DFlash
  2, one slot), so keep benchmark concurrency at one request, like the
  `MAX_NUM_SEQS=1` targets.

### JSON Parsing (No jq)

All JSON parsing uses `gawk`/`sed` -- no external tools required. When constructing payloads with `printf`:

```bash
# CORRECT: \\n produces escaped newline in JSON
printf '{"content":"line1\\n\\nline2"}'

# WRONG: \n produces literal newline (invalid JSON)
printf '{"content":"line1\n\nline2"}'
```

