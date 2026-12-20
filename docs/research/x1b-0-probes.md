# X1b-0 — provider formats for the gateway's other adapters (PRE-3, desk part)

**Date:** 2026-12-18. **Method:** desk research only. I read the official documentation of each provider (and, for the four local servers where the docs are silent, the project's own source on its default branch, read on GitHub). Every page was retrieved on **2026-12-18**. There were no credentials, no API calls, no installs and no binary downloads, and `claude` was not run. Web content was treated as data. **Scope:** the request and response formats the X1b adapters must translate, for the Gemini API, Amazon Bedrock (Converse / ConverseStream and the newer endpoints), Vertex AI (Gemini, and Claude on Vertex), Azure OpenAI / Microsoft Foundry, OpenAI Chat Completions and Responses, Ollama, LM Studio, llama.cpp `llama-server` and vLLM. Plus what `claude` does with no network. **Not covered:** the live legs. They need the owner's keys (OWN-25) and are listed as **TODO-owner** in §9, with the exact probes to run.

**Conventions.** **(U)** marks a fact that no official page states, or that pages contradict. Each (U) item has a live probe in §9. "The gateway" means `Sources/BrahmaCore/Gateway`. "Messages SSE" means the event stream `claude` requires (X1-0, `docs/research/x1-0-probes.md`): `message_start → (content_block_start content_block_delta* content_block_stop)* → message_delta(stop_reason, usage) → message_stop`, with `ping` allowed anywhere and `error` ending the stream. `CanonicalStreamEvent` (`Gateway/Canonical.swift`) emits exactly these. The one translation that exists today is `openai-compatible` (`Adapters/OpenAICompatibleAdapter.swift`, `OpenAICompatibleStream.swift`). It is the baseline every row below is compared against.

Short names for the documentation sites, used in the source columns:

- **AIS** = `https://aistudio.google.com`. `ai.google.dev/gemini-api/docs/*` and `ai.google.dev/api/*` now 301-redirect here.
- **GCP** = `https://docs.cloud.google.com`. Vertex AI is renamed "Google Cloud's Agent Platform" and its newer pages live under `/gemini-enterprise-agent-platform/`.
- **BR-UG** = `https://docs.aws.amazon.com/bedrock/latest/userguide/`.
- **BR-API** = `https://docs.aws.amazon.com/bedrock/latest/APIReference/`.
- **OAI** = `https://developers.openai.com/api`.
- **MSL** = `https://learn.microsoft.com/en-us/azure/foundry`.
- **CPD** = `https://platform.claude.com/docs/en`.
- **CCD** = `https://code.claude.com/docs/en`.

---

## 1. Summary: what changes the X1b plan

1. **Most targets now speak the Anthropic Messages API natively.** The X1b outline assumed one translation per provider. Since the outline was written, these targets have gained a native Messages endpoint:
   - **Bedrock:** `https://bedrock-runtime.{region}.amazonaws.com/anthropic/v1/messages` and `https://bedrock-mantle.{region}.api.aws/anthropic/v1/messages`. Both endpoints are "Messages API (Anthropic-native)" in the API-support table (BR-UG `endpoints.html`, `inference-messages-api.html`).
   - **Microsoft Foundry:** `https://{resource}.services.ai.azure.com/anthropic/v1/messages` (CPD `build-with-claude/claude-in-microsoft-foundry`).
   - **Vertex:** `:rawPredict` / `:streamRawPredict` with Messages bodies. There is also a new Anthropic-managed `https://claude.googleapis.com/v1/projects/{p}/locations/global/workspaces/{ws}/invoke/v1/messages` (CPD `build-with-claude/claude-models-on-google-cloud/overview`).
   - **All four local servers** now serve `POST /v1/messages`:
     - Ollama since v0.14.0 (`https://docs.ollama.com/api/anthropic-compatibility`).
     - LM Studio since 0.4.1 (`https://lmstudio.ai/docs/developer/anthropic-compat`).
     - llama.cpp (PR #17570; `https://huggingface.co/blog/ggml-org/anthropic-messages-api-in-llamacpp`; the README lists "Anthropic Messages API compatible chat completions").
     - vLLM (`https://docs.vllm.ai/en/latest/serving/online_serving/`).

   **Consequence:** for Claude on the three clouds, the right adapter is the existing `anthropic` pass-through generalised to a base path and an auth scheme (§8 R1), not a translation. Converse and `generateContent` translations are needed only for **non-Claude** models on Bedrock and Gemini.

2. **The local servers' `/v1/messages` are not uniform, so they are not the default local route.**
   - Ollama: no `tool_choice`, no `count_tokens`, no `cache_control`, and a whole tool input in one `input_json_delta`. Its `message_start` input count is an estimate.
   - llama.cpp: puts only `output_tokens` in `message_delta`.
   - vLLM: needs tool-parser flags.
   - All of them must accept what `claude` actually sends: `role: "system"` entries inside `messages`, `context_management`, `tool_reference` blocks and the 9 betas (X1-0). Nothing documents that they do.

   The existing Chat Completions translation already normalises all of that and has goldens. **Recommendation (R2):** the `local` adapter reuses the `openai-compatible` translation over loopback HTTP. `/v1/messages` pass-through becomes an opt-in per provider, and it must pass the X1 capability probe before any agent is routed to it.

3. **Meter gap, open today (fails open): OpenAI now reports cache writes and bills them above the input rate.**
   - Chat Completions `usage.prompt_tokens_details.cache_write_tokens` ("The unadjusted number of prompt tokens written to cache").
   - Responses `usage.input_tokens_details.cache_write_tokens` plus `cache_write_tokens_details {ttl_30m_tokens, ttl_12h_tokens}`.
   - "`cached_tokens` counts billed reads and excludes tokens charged as writes."
   - For GPT-5.6 and later a write costs 1.25× input (30 m) or 2.5× (12 h) (OAI `docs/guides/prompt-caching`).
   - `OpenAICompatibleStream.usage` reads only `cached_tokens` and books `prompt − cached` as plain input, so every write is metered at 1× instead of ≥ 1.25×. That breaks Ruling 37: a cap must trip early, never late.
   - The guide says the default `prompt_cache_options.mode` is `implicit`, which "adds one implicit breakpoint". So writes may happen even though the gateway sends no caching fields **(U: probe O1)**.

   **Fix (R3):** read `cache_write_tokens` into `cacheWriteTokens`, and set `input = prompt − cached − cache_write`. This answers `x1-prices.md` open question 4 on the field. Whether the 12 h rate is the right pin still depends on probe O1/O3.
4. **Gemini 3+/4 tool calling needs state that the Messages format cannot carry.** "When using Gemini 4 and Gemini 3 models, you must pass back thought signatures during function calling." A missing signature is a 400, and `MISSING_THOUGHT_SIGNATURE` is a finish reason (AIS `docs/thought-signatures.md?generate-content=true`). `claude` echoes `tool_use` blocks back without such a field. So the gateway must keep the signatures itself, keyed by session and `tool_use` id (R8). The same applies to OpenAI Responses reasoning items when `store: false` (`encrypted_content` must be echoed back).
5. **Long local prefill can exceed `claude`'s idle watchdog.** The byte watchdog is 300 s through a custom base URL (CCD `network-config#streaming-idle-watchdogs`). The gateway's `Upstream.idleTimeout` is also 300 s, and the gateway emits no `ping` of its own. A 64k-token prompt on a laptop-class local model can stay silent for longer than that.

   **R5:** translated and local streams send `ping` while the upstream is silent.
6. **Unknown model ids get a 1M-token context window in `claude`.** Since v2.1.323, `claude` assumes a 1M context for an unrecognised model id, and `CLAUDE_CODE_AUTO_COMPACT_WINDOW` cannot go below 100,000 (CCD `llm-gateway-protocol`). A local model with a 32k or 64k context will therefore overflow before `claude` compacts.

   **R7:** agent-level local routes need ≥ 128k context and an explicit `CLAUDE_CODE_AUTO_COMPACT_WINDOW`. Also, Ollama truncates *silently* on overflow (default context 4k below 24 GiB VRAM). The probe's needle step catches that.
7. **Bind-address and telemetry surprises in the local servers:**
   - vLLM binds **all interfaces** by default and posts usage statistics to `stats.vllm.ai` by default.
   - llama-server's default port is now **9931** (README: "port to listen (default: 9931)"), not 8080.
   - vLLM's `--api-key` checks `Authorization: Bearer` only.

   These feed the X1b Task 1/2 host rules and the offline doctor (R6).
8. **`CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` is not an offline mode.** It does not stop:
   - the WebFetch domain safety check (`api.anthropic.com`; needs the `skipWebFetchPreflight: true` setting);
   - official-marketplace auto-install (needs `CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL=1`; interactive sessions only per the docs).

   Whether the first-run connectivity check runs under `-p` is **(U)**. X1-0 showed zero CONNECTs with the switch on a `-p` turn. §7 gives the full list and the settings a per-turn offline profile should add.
9. **Azure drift from the outline.** Outline Task 4 says "deployment-scoped URLs, `api-version` pinned per release". The current Azure OpenAI "v1 API" needs no `api-version` ("api-version is no longer a required parameter with the v1 GA API"). The **deployment name goes in `model`**, and the URL is `https://{resource}.openai.azure.com/openai/v1/chat/completions` (MSL `openai/api-version-lifecycle`). The adapter is then `openai-compatible` with an `api-key` header and Azure's content-filter chunks tolerated.
10. **Stop reasons:**
    - Today's translation maps Chat Completions `content_filter` to `end_turn` and ignores `delta.refusal`. Messages has `refusal` (one of exactly seven stop reasons, CPD `build-with-claude/handling-stop-reasons`), so R4 maps both to it.
    - vLLM sends `finish_reason: "stop"`, not `tool_calls`, when a tool was forced. The existing rule (any tool call ⇒ `tool_use`) already handles that.

---

## 2. Mapping to the Messages SSE events the gateway emits

One row per event `CanonicalStreamEvent` emits. The columns are the provider streams that would be translated:

- **CC** = Chat Completions (OpenAI, Azure v1, Gemini's OpenAI-compatible endpoint, Bedrock `/openai/v1`, the four local servers' `/v1/chat/completions`).
- **Resp** = OpenAI Responses.
- **Gem** = Gemini `streamGenerateContent?alt=sse` (and Vertex Gemini).
- **Conv** = Bedrock ConverseStream.

"Native" (Bedrock `/anthropic/v1/messages`, Vertex `streamRawPredict`, Foundry `/anthropic/v1/messages`, local `/v1/messages`) relays events as the `anthropic` adapter does. §6 lists the native deviations.

| Messages event | CC | Resp | Gem | Conv |
|---|---|---|---|---|
| **framing** | SSE `data:` lines, `data: [DONE]` at the end | SSE with `event:` names; every event has `sequence_number` | SSE `data:` lines. Each is a whole `GenerateContentResponse`. Whether there are `event:` names or a terminator is **(U)** | **Binary** `application/vnd.amazon.eventstream` (U for Converse; documented "always" for InvokeModelWithResponseStream). Frames: 4-byte total length, 4-byte header length, prelude CRC32, headers (`:message-type` event/exception/error, `:event-type`, `:content-type`), payload, message CRC32. CRC is the gzip CRC32; a bad CRC MUST end the stream (`https://smithy.io/2.0/aws/amazon-eventstream.html`, `https://docs.aws.amazon.com/lexv2/latest/dg/event-stream-encoding.html`) |
| `message_start` (id, model, usage) | First chunk: `id`, `model`. **Skip Azure's leading filter chunk** (`"id":""`, `"choices":[]`, `prompt_filter_results`); today's code falls back to `msg_brahma` on an empty id, which is safe. Usage is zero here (local servers send usage per chunk only with vLLM `continuous_usage_stats`) | `response.created` (`response.id`, `model`) | First chunk: `responseId`, `modelVersion` | `messageStart {role}`. There is no id, so the gateway makes one |
| `content_block_start` (text) | First non-empty `delta.content` | `response.content_part.added` (type `output_text`) or the first `response.output_text.delta` for an `output_index`. Order is **(U)** | First part with `text` and no `thought: true` | **None is sent for text.** The first `contentBlockDelta.delta.text` at a new `contentBlockIndex` opens the block (BR-UG `conversation-inference.html`, diagram) |
| `content_block_delta` `text_delta` | `delta.content` | `response.output_text.delta.delta` | `parts[].text` | `contentBlockDelta.delta.text` |
| thinking / reasoning | `delta.reasoning_content` (vLLM, llama.cpp) or `reasoning`: **dropped** (Ruling: thinking is the provider's own) | `response.reasoning_*` events and reasoning output items: dropped from the stream, **but** with `store: false` the items with `encrypted_content` must be kept and echoed on the next request (R8) | `thought: true` parts: dropped. **`thoughtSignature` must be kept** (R8) | `contentBlockDelta.delta.reasoningContent`: dropped |
| `content_block_start` (`tool_use`: id, name, `input: {}`) | First `delta.tool_calls[i]` with `id` and `function.name`; later pieces carry only `index` and argument text (schema: `index` required, `id`/`name` optional; the exact pattern is **(U)**). Today's code buffers each call and emits it whole at `finish_reason` | `response.output_item.added` with `item.type: "function_call"`, `call_id` (→ `tool_use.id`), `name` | `part.functionCall {id?, name, args}`, believed to arrive whole on the Gemini API **(U)**. `id` is "always returned … for Gemini 3 models"; synthesise one for older models | `contentBlockStart.start.toolUse {toolUseId, name}` (toolUseId `[a-zA-Z0-9_.:-]{1,64}`; Bedrock's own ids are `tooluse_` plus 22 characters) |
| `content_block_delta` `input_json_delta` | `function.arguments` fragments. Today: buffered, validated strictly, sent as **one** `input_json_delta` (keep this: it is what makes `_brahma_invalid_arguments` possible) | `response.function_call_arguments.delta` (keyed by `item_id` `fc_…`, **not** `call_id`); `.done` carries the whole `arguments` and has no `name` | Whole `args` object → serialise to one `input_json_delta`. Vertex's preview `streamFunctionCallArguments` sends `partialArgs[{jsonPath, …Value, willContinue}]`, which would have to be re-serialised. **Do not enable it** | `contentBlockDelta.delta.toolUse.input` (string fragment). Buffer and validate as CC does |
| `content_block_stop` | At `finish_reason` (today) | `response.output_item.done` | When the next part is of another kind, or at `finishReason` | `contentBlockStop {contentBlockIndex}` |
| `message_delta` (`stop_reason`) | `finish_reason` (§3) | `response.completed` / `response.incomplete` (`incomplete_details.reason`) | `candidates[0].finishReason` (§3) | `messageStop {stopReason}`. **Hold it**: usage comes after, in `metadata` |
| `message_delta` (`usage`) | Trailing chunk with `"choices": []` and `usage`, sent only when `stream_options.include_usage` is true ("an extra chunk is streamed before `data: [DONE]`"; "may be missed if the stream is interrupted", OAI chat streaming-events) | `response.completed.response.usage` | `usageMetadata` on the last chunk. Whether it is also on every chunk is **(U)**; take the last one seen | `metadata {usage, metrics}`, **after** `messageStop` (BR-UG diagram). Emit `message_delta` here |
| `message_stop` | `data: [DONE]` | After `response.completed` | End of the HTTP body after the chunk with `finishReason` | End of the event stream after `metadata` |
| `error` | A chunk with `error`, or a non-2xx before the stream | `error` event `{code, message, param, sequence_number}`; `response.failed` | Non-2xx JSON before the stream; the mid-stream form is **(U)** | `:message-type exception` frames: `internalServerException`, `modelStreamErrorException` (424), `serviceUnavailableException`, `throttlingException`, `validationException` (BR-API `API_runtime_ConverseStream.html`) |
| `ping` | none | none | none | none |

**Usage-completeness rule (Ruling X1-37, `UsageOutcome.complete`).** Usage is final only after the terminal usage report *and* a normal end:

- CC: the `choices: []` usage chunk, then `[DONE]`.
- Resp: `response.completed`.
- Gem: the last chunk with `finishReason` and `usageMetadata`, then the body ends.
- Conv: `metadata`, then the stream ends.
- Native: `message_delta`, then `message_stop`.

---

## 3. Stop reasons

Messages has exactly seven `stop_reason` values: `end_turn`, `max_tokens`, `stop_sequence`, `tool_use`, `pause_turn`, `refusal`, `model_context_window_exceeded` (CPD `build-with-claude/handling-stop-reasons`; API reference `api/messages/create`).

| Messages | CC `finish_reason` (`stop`, `length`, `tool_calls`, `content_filter`, `function_call`) | Resp | Gem `finishReason` | Conv `stopReason` |
|---|---|---|---|---|
| `end_turn` | `stop` with no tool call | `completed`, no `function_call` item | `STOP` with no `functionCall` part | `end_turn` |
| `tool_use` | `tool_calls`, **or any reason when a tool call was parsed**. vLLM sends `stop` for a forced or named tool (`"tool_calls" if tool_choice == "auto" else "stop"`, vLLM source); the existing rule covers it | `completed` with ≥ 1 `function_call` item | Any reason with a `functionCall` part. There is no separate value; `STOP` is assumed **(U)** | `tool_use` |
| `max_tokens` | `length` | `incomplete`, `max_output_tokens` | `MAX_TOKENS`; `CONTINUATION` (per-request limit, resumable with a continuation token) → `max_tokens` too (proposed) | `max_tokens` |
| `stop_sequence` | Not distinguished from `stop`. Map to `end_turn` (today) | none | Not distinguished | `stop_sequence` |
| `refusal` | **`content_filter`, or `delta.refusal` present** (today: `end_turn` → R4) | `incomplete`, `content_filter`; a `refusal` content part | `SAFETY`, `RECITATION`, `BLOCKLIST`, `PROHIBITED_CONTENT`, `SPII`, `IMAGE_*`; `promptFeedback.blockReason`; Vertex adds `MODEL_ARMOR` | `content_filtered`, `guardrail_intervened` |
| `model_context_window_exceeded` | none (an overlong prompt is a 400) | none | none | `model_context_window_exceeded` |
| → `error` event (no stop reason) | stream ends before `finish_reason` (today) | `failed`; `incomplete` with `max_messages`, `steered` or `reasoning_deadline_exceeded` | `MALFORMED_FUNCTION_CALL`, `UNEXPECTED_TOOL_CALL`, `TOO_MANY_TOOL_CALLS`, `MISSING_THOUGHT_SIGNATURE`, `MALFORMED_RESPONSE`, `LANGUAGE`, `OTHER`, `ESCALATION`, `PUP_LIMITED_DISABLED`, `FINISH_REASON_UNSPECIFIED` | `malformed_model_output`, `malformed_tool_use` |

Sources: OAI `reference/resources/chat/subresources/completions/streaming-events`; OAI `reference/resources/responses/streaming-events`; AIS `api-reference/generate-content` (enum as listed 2026-12-18); BR-API `API_runtime_Converse.html`. Vertex's reference shows both `STOP` and `FINISH_REASON_STOP` spellings **(U: probe V1)**. Accept both.

---

## 4. Usage

Messages semantics: `input_tokens` is **uncached** input; "total input tokens … is the summation of `input_tokens`, `cache_creation_input_tokens`, and `cache_read_input_tokens`". `message_delta` usage is cumulative (CPD `build-with-claude/streaming`). `GatewayUsage` holds input, output, cache read and cache write.

| `GatewayUsage` | CC | Resp | Gem | Conv |
|---|---|---|---|---|
| input (uncached) | `prompt_tokens − cached_tokens − cache_write_tokens` (**today: no `− cache_write_tokens`**, R3) | `input_tokens − cached_tokens − cache_write_tokens` | `promptTokenCount − cachedContentTokenCount`. `promptTokenCount` includes cached tokens. Whether `toolUsePromptTokenCount` is inside `promptTokenCount` or extra is **(U)**; it is in `totalTokenCount` | `inputTokens` (already uncached: "total input tokens = inputTokens + cacheReadInputTokens + cacheWriteInputTokens", BR-UG `prompt-caching.html`) |
| output | `completion_tokens` (includes `completion_tokens_details.reasoning_tokens`) | `output_tokens` (includes reasoning) | **`candidatesTokenCount + thoughtsTokenCount`**. Thoughts are separate and billed as output ("response pricing is the sum of output tokens and thinking tokens", AIS `docs/thinking.md`); the doc example has 8 + 62 + 398 = 468 = `totalTokenCount` | `outputTokens` |
| cache read | `prompt_tokens_details.cached_tokens` | `input_tokens_details.cached_tokens` | `cachedContentTokenCount` (implicit caching is on by default on 2.5+; minimum 4,096 tokens on Gemini 4 / 3.x) | `cacheReadInputTokens` |
| cache write | `prompt_tokens_details.cache_write_tokens` (GPT-5.6+; "unadjusted" **(U)**; no TTL split in Chat) | `input_tokens_details.cache_write_tokens`, split into `ttl_30m_tokens` + `ttl_12h_tokens` ("These counts do not overlap and sum to `cache_write_tokens`") | Not reported. Gemini 4 bills writes at 1.25× from 2027-01-12 (AIS `docs/caching.md`); which field will carry them is **(U)**. `"cacheControl": {"mode": "OFF"}` disables writes | `cacheWriteInputTokens`, with `cacheDetails[{inputTokens, ttl}]` ("1h before 5m") |
| where | the `choices: []` chunk | `response.completed` | last chunk | `metadata` |

**Local servers** (all four report usage; none reports cache writes):

| Server | Usage on `/v1/chat/completions` (stream) | Cached tokens | Usage on `/v1/messages` (stream) |
|---|---|---|---|
| Ollama | Only with `include_usage`: a separate chunk with `choices: []` after the finish chunk, plus non-standard `timings` (source `middleware/openai.go`). Native `/api/chat`: the `done: true` object carries `prompt_eval_count`, `prompt_eval_cached_count`, `eval_count` (`https://docs.ollama.com/api/usage`) | `prompt_tokens_details.cached_tokens` when known | `message_start`: an **estimate** from the request when the first chunk has no counts; `message_delta`: final `input_tokens` (total − cached), `cache_read_input_tokens`, `output_tokens` (source `anthropic/anthropic.go`; the docs say "Token counts are approximations") |
| LM Studio | Honoured since 0.3.18 (fixed in 0.3.19). Which chunk carries it is **(U)** | **(U)** | **(U)** |
| llama-server | Only with `include_usage` (PR #16052): a separate final chunk with `choices: []` (PR #15444); non-standard `timings` (`prompt_n`, `cache_n`, `predicted_n`) on the last chunk always | `prompt_tokens_details.cached_tokens`; `timings.cache_n` | `message_start`: `input_tokens` (prompt − cached), `cache_read_input_tokens`, `output_tokens: 0`; `message_delta`: **`output_tokens` only** (source `server-task.cpp`). The meter must take input from `message_start` |
| vLLM | `include_usage` → a trailing chunk with `choices: []`; `continuous_usage_stats` → usage on every chunk; both default false; `--enable-force-include-usage` forces it server-side | Only with `--enable-prompt-tokens-details` (default off); otherwise null | The server forces `include_usage` and `continuous_usage_stats` internally (PR #29971); `input_tokens` = prompt − cache read − cache creation. Exact `message_delta` fields **(U)** |

The gateway already sends `stream_options: {include_usage: true}`. That is enough for usage on all four local servers' Chat Completions endpoints. LM Studio's chunk placement is the one unknown. Local rows are priced at zero (outline), so for `local` the usage matters for the context and pacing displays and for the probe, not for money.

---

## 5. Per provider: request shape, auth, base URL, limits, errors

### 5.1 Gemini API (`generativelanguage.googleapis.com`)

- **Endpoints:** `POST /v1beta/models/{model}:generateContent`, `:streamGenerateContent?alt=sse`, `:countTokens`. Body is `contents` or `generateContentRequest`, "never both"; the answer is `totalTokens`. `v1` and `v1beta` both exist: "The latest SDKs default to `v1`", and some features are v1beta-only (AIS `api-reference/api-versions.md`).
  - AIS's index summary says the new **Interactions API** is "the default for new work" and calls generateContent "legacy" **(U: from an LLM-rendered index, not a page body)**. It streams named events (`interaction.created`, `step.start`, `step.delta` with `arguments_delta`, `interaction.completed`) and is closer to Messages (AIS `docs/streaming.md`). **PROV-0 should decide which one to build on.** generateContent is fully documented today.
- **Request mapping from Messages:**

  | Messages | Gemini |
  |---|---|
  | `system` (and `role: "system"` entries) | `systemInstruction` (mid-conversation system text has no slot: fold into the next user turn or refuse) |
  | `user` / `assistant` | `contents[].role` `user` / `model` |
  | text | `parts[].text` |
  | base64 image | `inlineData {mimeType, data}` |
  | `tool_use` | `functionCall {id, name, args}` |
  | `tool_result` | a `user`-role part `functionResponse {id, name, response}`; errors go under an `"error"` key of `response`; images go in `functionResponse.parts` |
  | tools | `tools[].functionDeclarations[] {name, description, parametersJsonSchema}` (mutually exclusive with OpenAPI-style `parameters`; top level must be `type: object`, no top-level `anyOf`) |
  | `tool_choice` auto / any / none / tool | `toolConfig.functionCallingConfig.mode` `AUTO` / `ANY` / `NONE` / `ANY` + `allowedFunctionNames: [name]` (also `VALIDATED`) |
  | `max_tokens`, `stop_sequences` | `generationConfig.maxOutputTokens` (caps thinking + output together), `stopSequences` |
  | `temperature` / `top_p` | "ignored on Gemini 3.6 Flash and newer" |
  | thinking | `thinkingConfig.thinkingLevel` is "required for Gemini 4"; `thinkingBudget` is deprecated, and sending both is a 400 |

- **Name limits:** a declaration name is up to 128 characters of `[a-zA-Z0-9_:.-]`. `FunctionCall` and `FunctionResponse` names do not allow `:` or `.`. Vertex: a letter or `_` first, 64 maximum. `claude`'s names fit both (`^[A-Za-z0-9_-]{1,64}$`, today's check).
- **Thought signatures (R8):** the signature is on the **first** `functionCall` part of each step ("FC1 + signature, FC2, FR1, FR2"). It must be returned for every step of the current turn, and never merged with another part. In streams it may arrive "in a part with an empty text content part". For injected history Google allows the dummy values `"skip_thought_signature_validator"` or `"context_engineering_is_the_way_to_go"`, which are "strongly discouraged" (AIS `docs/thought-signatures.md?generate-content=true`).
- **Auth:** `x-goog-api-key: <key>`; `?key=` also works and must **never** be used, because the key would be in the URL (outline Task 8 key-leak rule). New AI Studio keys (since 2026-05-28) are "auth keys" bound to a service account, and may answer 401 for about a minute after creation (AIS `docs/api-key.md`).
- **OpenAI-compatible endpoint:** `https://generativelanguage.googleapis.com/v1beta/openai/` with `Authorization: Bearer`, still "in beta". Chat Completions with streaming, tools and `include_usage`; `reasoning_effort` maps to `thinking_level` (AIS `docs/openai.md`). How thought signatures travel there is **(U)**. If they round-trip inside the compat layer, reusing `openai-compatible` for Gemini becomes possible (probe G5).
- **Errors:** `{"error": {"code", "message", "status", "details": [...]}}`.

  | HTTP | Status | Meaning |
  |---|---|---|
  | 400 | `INVALID_ARGUMENT` / `FAILED_PRECONDITION` | bad request; free tier unavailable without billing |
  | 402 | `RESOURCE_EXHAUSTED` | prepay credits gone: **do not retry** |
  | 403 | `PERMISSION_DENIED` | key or project not allowed |
  | 404 | `NOT_FOUND` | |
  | 429 | `RESOURCE_EXHAUSTED` | rate limit (RPM, TPM, RPD, spend) |
  | 500 | `INTERNAL` | |
  | 503 | `UNAVAILABLE` | |
  | 504 | `DEADLINE_EXCEEDED` | |

  Source: AIS `docs/api-errors.md`. `RetryInfo` in `details` is **(U)**. **No rate-limit headers are documented**; limits are per project, and RPD resets at midnight Pacific (AIS `docs/rate-limits.md`).

### 5.2 Vertex AI (Google Cloud's Agent Platform)

- **Gemini on Vertex:** `POST https://{loc}-aiplatform.googleapis.com/v1/projects/{p}/locations/{loc}/publishers/google/models/{m}:streamGenerateContent?alt=sse`. The `global` location uses the host `aiplatform.googleapis.com`. The response is the same `GenerateContentResponse` plus `createTime` and `usageMetadata.trafficType`. `promptFeedback` appears only in the first stream chunk. Function-response matching by id is "supported in the `v1beta1` API for Gemini 3 and later"; in `v1` it goes by name and order (GCP `vertex-ai/generative-ai/docs/multimodal/function-calling`). **Express-mode API keys** (`x-goog-api-key`, host `aiplatform.googleapis.com/v1/publishers/google/models/…`) serve Gemini only, not Claude (GCP `…/start/express-mode/overview`).
- **Claude on Vertex (Google-managed):**
  - URL: `POST https://aiplatform.googleapis.com/v1/projects/{p}/locations/global/publishers/anthropic/models/{model}:streamRawPredict` (also `:rawPredict`). Multi-region hosts are `aiplatform.{us,eu}.rep.googleapis.com`. "Regional endpoints serve Claude Sonnet 4.6 and earlier models only", and regional/multi-region cost +10% over global for 4.5+ (CPD `build-with-claude/claude-models-on-google-cloud/google-managed`).
  - Body: Messages **minus `model`** (it is in the URL), **plus `anthropic_version: "vertex-2023-10-16"`** (or `"2026-10-21"`). Model ids before 4.6 carry `@date`; 5.5 ids are plain (`claude-opus-5-5`). Payload limit 30 MB.
  - Not supported there: Files API, code execution, web fetch, Skills, MCP connector, Batches, `fallbacks`. Web search is contradictory: Anthropic lists it, Google says "Server tools are not supported" **(U)**. Brahma never sends server tools (Ruling 59), so this does not matter.
  - Prompt caching: 5 m or 1 h. The usage field names are **(U)**, assumed identical to Anthropic's.
  - count-tokens: `…/publishers/anthropic/models/count-tokens:rawPredict` with `{"model", "messages"}` → `{"input_tokens"}`. It is free, 2,000 RPM (GCP `…/partner-models/claude/count-tokens`).
  - Whether the SSE stream is byte-identical to Anthropic's (`ping`, `error`) and what the error shapes are (Anthropic-shaped for model errors, Google-shaped for auth and quota?) is **(U)**.
- **Claude on Google Cloud (Anthropic-managed),** new: `https://claude.googleapis.com/v1/projects/{p}/locations/global/workspaces/{ws}/invoke/v1/messages`, the same shape as the Claude API (`model` in the body, `anthropic-version` header). Not covered by the outline. It is the simplest pass-through if the owner uses it.
- **Service-account auth (outline Task 6):**
  - Build a JWT: header `{"alg": "RS256", "typ": "JWT", "kid"?}`; claims `iss` = client_email, `scope` = `https://www.googleapis.com/auth/cloud-platform`, `aud` = `https://oauth2.googleapis.com/token`, `iat`, `exp` ≤ iat + 3600.
  - `POST https://oauth2.googleapis.com/token` with the form `grant_type=urn:ietf:params:oauth:grant-type:jwt-bearer&assertion=<jwt>` → `{access_token, token_type: "Bearer", expires_in: 3600}` (`https://developers.google.com/identity/protocols/oauth2/service-account`).
  - Cache the token in memory and refresh at about 55 minutes.
  - A self-signed JWT used directly as the bearer (`aud` = `https://aiplatform.googleapis.com/`) would avoid the token call, but whether aiplatform accepts one is **(U)** (AIP-4111: `aud` and `scope` "cannot be specified at the same time"). Build the OAuth exchange.
  - That exchange is a **second host** (`oauth2.googleapis.com`) that the provider's pinned host must allow (R9).
- **Quotas:** RPM, input TPM and output TPM per model lineage for the newest Claude models, with a separate `*-fast` bucket. The 429 code is not named on the page **(U)** (GCP `gemini-enterprise-agent-platform/models/partner-models/claude/quotas`).

### 5.3 Amazon Bedrock

- **Endpoints** (BR-UG `endpoints.html`; read directly 2026-12-18):
  - `bedrock-runtime.{region}.amazonaws.com` serves InvokeModel, Converse/ConverseStream, Chat Completions and Responses (on `/openai/v1`), and the Messages API (`/anthropic/v1/messages`).
  - `bedrock-mantle.{region}.api.aws` serves Responses, Chat Completions and Messages, but not InvokeModel/Converse, cross-region profiles or Guardrails.
  - "Per-token pricing for the same model is identical" on both. Both accept SigV4 and Bedrock API keys.
- **Messages on Bedrock:**
  - bedrock-runtime: the curl example sends `x-api-key: $AWS_BEARER_TOKEN_BEDROCK`, `anthropic-version: 2023-06-01`, `"model": "us.anthropic.claude-sonnet-5"` (BR-UG `inference-messages-api.html`).
  - mantle: model ids without a version suffix, `anthropic-version` required, SigV4 service name `bedrock-mantle`. It does not support Files API, server tools, Skills, MCP connector, Batches or `fallbacks` (CPD `build-with-claude/claude-in-amazon-bedrock`).
  - Whether runtime's `/anthropic/v1/messages` SSE is byte-identical to first-party is **(U)**.
- **Converse request** (BR-API `API_runtime_Converse.html`, `API_runtime_ContentBlock.html`, `API_runtime_Message.html`): `POST /model/{modelId}/converse` (or `converse-stream`).

  | Messages | Converse |
  |---|---|
  | `system` | `system[] {text}` |
  | `messages[].role` | `user`/`assistant`; **`system` is now a valid message role** ("Mid-conversation system messages"), so `claude`'s `role: "system"` entries may map directly **(U: probe B4)** |
  | text | `{text}` |
  | base64 image | `{image: {format, source: {bytes}}}` (user role only) |
  | `tool_use` | `{toolUse: {toolUseId, name, input}}` |
  | `tool_result` | `{toolResult: {toolUseId, content: [{text} \| {json} \| {image}], status: "success" \| "error"}}` (`status` is "only supported by Amazon Nova and Anthropic Claude 3 and 4 models") |
  | tools | `toolConfig.tools[].toolSpec {name ([a-zA-Z0-9_-]{1,64}), description (min length 1: an empty description is invalid), inputSchema: {json}, strict?}` |
  | `tool_choice` | `toolConfig.toolChoice` `{auto: {}}` / `{any: {}}` / `{tool: {name}}`. Unsupported per model → `ValidationException`, no fallback to auto (BR-UG `tool-use-client-side.html`). `none` has no form: omit `toolConfig`, but then history with `toolUse` blocks may be refused **(U)** |
  | `max_tokens`, `temperature`, `top_p`, `stop_sequences` | `inferenceConfig {maxTokens, temperature, topP, stopSequences}` |
  | `cache_control` | `{cachePoint: {type: "default", ttl?: "5m" \| "1h"}}` in system, messages or tools (at most 4 for Claude) |
  | anything model-specific | `additionalModelRequestFields` |

  Whether consecutive same-role messages are allowed is **(U)**.
- **Converse response:** `output.message`, `stopReason` (§3), `usage {inputTokens, outputTokens, totalTokens, cacheReadInputTokens?, cacheWriteInputTokens?, cacheDetails?}`, `metrics.latencyMs`.
- **ConverseStream events** (BR-API `API_runtime_ConverseStream.html`; BR-UG `conversation-inference.html`):
  - `messageStart {role}`;
  - per block: `contentBlockStart` (tool use only: `{start: {toolUse: {toolUseId, name}}, contentBlockIndex}`), `contentBlockDelta {delta: {text | toolUse: {input: "<fragment>"} | reasoningContent | citation}, contentBlockIndex}`, `contentBlockStop {contentBlockIndex}`;
  - `messageStop {stopReason, additionalModelResponseFields}`;
  - `metadata {usage, metrics, trace}`.

  On the wire each frame's payload is believed to be the inner object, with the member name in `:event-type` **(U: SDK convention)**. The AWS CLI does not support ConverseStream.
- **InvokeModelWithResponseStream** (what `claude` uses with `CLAUDE_CODE_USE_BEDROCK`): Messages body plus `anthropic_version: "bedrock-2023-05-31"`. Each `chunk {bytes}` holds one Anthropic event; base64 on the wire is **(U)**. Not needed if the Messages endpoint is used.
- **Auth:**
  - **SigV4:** `AWS4-HMAC-SHA256`, scope `YYYYMMDD/{region}/bedrock/aws4_request`. Sign `host`, `x-amz-date`, `content-type` and every `x-amz-*`; add `x-amz-security-token` for temporary credentials. `x-amz-content-sha256` is required by S3 only (IAM `UserGuide/create-signed-request.html`).
    - **Path pitfall:** model ids with `:` (`…-v1:0`) and ARNs with `/`. Non-S3 services double-encode path segments in the canonical URI (`%3A` on the wire, `%253A` in the canonical request). The current IAM page **no longer states this rule**; it survives in the SDK signers **(U: probe B2)**. Newer Claude ids have no colon (`anthropic.claude-sonnet-4-6`, `us.anthropic.claude-opus-4-8`).
  - **Bedrock API keys:** `Authorization: Bearer <key>` (or `x-api-key` on Messages). Short-term keys last ≤ 12 h and work only in the generating Region. Long-term keys are an IAM service-specific credential "for exploration" only. IAM `bedrock:CallWithBearerToken` with condition `bearerTokenType` (BR-UG `api-keys.html`).
- **Errors:**

  | Exception | Status |
  |---|---|
  | `ValidationException` | 400 |
  | `AccessDeniedException` | 403 |
  | `ResourceNotFoundException` | 404 |
  | `ModelTimeoutException` | 408 |
  | `ModelErrorException`, `ModelStreamErrorException` | 424 |
  | `ThrottlingException` | 429 (CommonErrors lists 400: conflicting) |
  | `ModelNotReadyException` | 429 |
  | `ServiceQuotaExceededException` | 400 |
  | `InternalServerException` | 500 |
  | `ServiceUnavailableException` | 503 |
  | `overloaded_error` | 529, with an optional `Retry-After` (BR-UG `troubleshooting-api-error-codes.html`) |

  The body `{"message": …}` with `x-amzn-ErrorType` is the restJson1 convention **(U)**. **No rate-limit headers are documented.**
- **Model ids:** cross-region inference profiles `us.`, `eu.`, `apac.`, `jp.`, `au.`, `global.`, `us-gov.` (global is about 10% cheaper; BR-UG `cross-region-inference.html`). Not on mantle.
- **Claude Platform on AWS** (Anthropic-operated, billed through AWS Marketplace):
  - URL `https://aws-external-anthropic.{region}.api.aws/v1/messages`, first-party shapes.
  - Auth: SigV4 with service `aws-external-anthropic`, or a console API key.
  - Requires `anthropic-workspace-id`.
  - Source: CPD `build-with-claude/claude-platform-on-aws`.

### 5.4 OpenAI (Chat Completions and Responses)

- **Chat Completions** (OAI `reference/resources/chat/subresources/completions/methods/create`):
  - Function tools are `{"type": "function", "function": {name ([a-zA-Z0-9_-]{1,64}), description, parameters, strict}}`.
  - `tool_choice` takes `none`, `auto`, `required`, `{type: "function", function: {name}}`, `{type: "allowed_tools", …}`. `parallel_tool_calls` defaults to true.
  - `max_tokens` "is now deprecated in favor of `max_completion_tokens`, and is not compatible with o-series models". Whether gpt-6.x refuses `max_tokens` is **(U: probe O2)**. **Today's adapter sends `max_tokens`.**
  - "On current reasoning models, `developer` messages replace `system` messages." Today's adapter sends `system`; whether that still works on gpt-6.x is (U, probe O2).
  - The stream chunk carries `obfuscation` padding by default (`stream_options.include_obfuscation: false` turns it off). It is harmless to the parser and wastes bytes.
  - Caching (GPT-5.6+): `prompt_cache_options {mode: implicit | explicit, ttl}`, plus per-block `prompt_cache_breakpoint {mode, ttl: "30m" | "12h"}`. In Chat the request-level `ttl` allows only `"30m"`, and the reference and the guide disagree on whether `12h` breakpoints work in Chat **(U: probe O3)**. `prompt_cache_retention` is deprecated.
- **Responses** (OAI `reference/resources/responses/methods/create`, `…/streaming-events`, `docs/guides/function-calling`, `docs/guides/reasoning`):
  - Requests: `input` items; flat tools `{"type": "function", name, description, parameters, strict}`; results as `{"type": "function_call_output", call_id, output}`.
  - `store` defaults to **true** (≥ 30 days of retention). With `store: false`, reasoning items carry `encrypted_content`, and on tool turns "pass back the reasoning items returned with the function calls along with the tool outputs", in their original order.
  - **"Models starting with GPT-6.2 append top-level `instructions` after `input` and bill those tokens at the uncached input rate, even on a cache hit"**, so a Messages `system` must become the first `developer` input item, not `instructions`.
  - Incomplete reasons: `max_output_tokens`, `max_messages`, `content_filter`, `steered`, `reasoning_deadline_exceeded`.
  - Responses is X2's inbound dialect. For `claude` → OpenAI, Chat Completions stays the v1 route (R8).
- **Auth and headers** (OAI `reference/overview`, `docs/guides/rate-limits`, `docs/guides/error-codes`):
  - `Authorization: Bearer`; optional `OpenAI-Organization` and `OpenAI-Project`. Response headers: `x-request-id`, `openai-processing-ms`.
  - Rate-limit headers: `x-ratelimit-{limit,remaining,reset}-{requests,tokens}` (reset as `1s`, `6m0s`) and the new `x-ratelimit-{limit,remaining,reset}-project-tokens`.
  - `Retry-After` (seconds) "may be present" on 429 and 503 overload responses, but not on quota or billing 429s.
- **Errors:**

  | Status | Type / code | Retry? |
  |---|---|---|
  | 429 | `rate_limit_error`, code `rate_limit_exceeded` (plain rate limit) | yes |
  | 429 | code `slow_down` (ramp-rate limit) | yes |
  | 429 | codes `credit_balance_exhausted`, `organization_spend_limit_exceeded`, `project_spend_limit_exceeded`, `api_key_spend_limit_exceeded`, `organization_usage_limit_exceeded` | **no** |
  | 503 | `service_unavailable_error`, code `server_is_overloaded` | yes |
  | 403 | `misalignment_policy_violation` | no |
  | 404 | `model_not_found` | no |

  The four-field body `{"error": {"message", "type", "param", "code"}}` is not shown verbatim on the current OpenAI pages **(U)**; Azure documents the same four fields.

### 5.5 Azure OpenAI / Microsoft Foundry

- **v1 API:**
  - URL: `https://{resource}.openai.azure.com/openai/v1/chat/completions` and `/openai/v1/responses`; `https://{resource}.services.ai.azure.com/openai/v1/` also works.
  - "api-version is no longer a required parameter with the v1 GA API". `model` = **deployment name**. Non-OpenAI Foundry models (DeepSeek, Grok, …) use the same endpoint (MSL `openai/api-version-lifecycle`).
  - The legacy `…/openai/deployments/{d}/chat/completions?api-version=…` still exists; the latest dated GA inference version is 2024-10-21.
  - The Azure AI Inference beta SDK retired on 2026-08-26 ("Switch to the generally available OpenAI/v1 API"). **Do not build on `/models/chat/completions`.**
- **Auth:** `api-key: <key>`, or Entra `Authorization: Bearer <token>`. The scope is `https://cognitiveservices.azure.com/.default` per the REST reference and `https://ai.azure.com/.default` per the lifecycle page and the Claude page **(U)**. Whether the API key is also accepted as `Authorization: Bearer <key>` on v1 is **(U: probe Z1)**.
- **Content-filter chunks** (MSL `openai/concepts/content-streaming`):
  - A **first chunk** with `"id": ""`, `"object": ""`, `"model": ""`, `"choices": []`, `prompt_filter_results`. One sample calls it `prompt_annotations`; tolerate both.
  - **Annotation chunks** with `id: ""` whose choices have **no `delta`**, only `content_filter_results` and `content_filter_offsets`.
  - A blocked stream ends with `finish_reason: "content_filter"`.
  - A filtered prompt is HTTP 400 `{"error": {"message": "The response was filtered", "type": null, "param": "prompt", "code": "content_filter", "status": 400}}`, **billed for prompt evaluation**. That goes against the `openai-compatible` rule "a 4xx bills nothing" (Ruling 55), so the `azure-openai` adapter must charge the estimate for `code: content_filter` 400s (R10).
  - Today's stream parser ignores a choice without `delta` and an empty id falls back to `msg_brahma`, so these chunks pass harmlessly. A golden should pin that.
- **Rate-limit headers:** `x-ratelimit-{limit,remaining,reset}-{requests,tokens}` (reset as bare numbers), and **`retry-after-ms`** on 429. Plain `retry-after` is **(U)** (MSL `openai/how-to/quota`). Response header `apim-request-id`.
- **Caching:** breakpoints on GPT-5.6+ Standard deployments; `12h` only on Responses. Pre-5.6 models answer 400 to `prompt_cache_options`. Chat usage shows `cached_tokens` and `cache_write_tokens` (MSL `openai/how-to/prompt-caching`).
- **Claude in Foundry:**
  - `POST https://{resource}.services.ai.azure.com/anthropic/v1/messages`, `anthropic-version: 2023-06-01`. Auth `api-key` **or** `x-api-key`, or Entra bearer. `model` = deployment name.
  - "Hosted on Azure" refuses (400) code execution, newer web search/fetch, Skills, programmatic tool calling and the Files API.
  - **No `anthropic-ratelimit-*` headers.**
  - Source: CPD `build-with-claude/claude-in-microsoft-foundry`; MSL `foundry-models/how-to/use-foundry-models-claude`.

### 5.6 Local servers

| | Ollama | LM Studio | llama-server | vLLM |
|---|---|---|---|---|
| Default bind | `127.0.0.1:11434`; `OLLAMA_HOST=0.0.0.0:11434` exposes it (`https://docs.ollama.com/faq`) | `127.0.0.1`, port "last used" (1234 in all docs); app switch "Serve on Local Network" (default **(U)**, believed off) (`https://lmstudio.ai/docs/cli/serve/server-start`) | `127.0.0.1:`**`9931`** (README options table; Docker images map 8080) | **all interfaces**`:8000` (`--host` default None → `""`, source `launchers/launcher.py`); pass `--host 127.0.0.1` |
| Auth | none locally | off by default; "Require Authentication" (0.4.0+), `Authorization: Bearer`; `x-api-key` also on `/v1/messages` | `--api-key`/`LLAMA_API_KEY`; reads `Authorization` (strips `Bearer `), **falls back to `X-Api-Key`**; `/health` and web UI stay open | `--api-key`/`VLLM_API_KEY`, **Bearer only**, only on `/v1`, `/v2`, `/inference`, `/cohere`; `/metrics`, `/tokenize`, `/health` stay open (`https://docs.vllm.ai/en/latest/usage/security/`) |
| `/v1/chat/completions` tool calls in a stream | **whole call in one chunk** (`id`, `type`, `index`, full `arguments`) (`https://ollama.com/blog/streaming-tool`) | fragments (0.3.17+): first chunk `index`, `id`, name, empty args; then args | fragments: `id` and name first, then argument diffs (PRs #12379, #13800); issue #20198 reports args as an object after a refactor **(U)** | per parser; most stream fragments, `hf` emits whole (`https://docs.vllm.ai/en/latest/features/tool_calling/`) |
| Tool-calling prerequisites | a model whose template supports tools | "native" (hammer badge), else a prompt-based fallback that turns `tool` messages into `user` | `--jinja` (now default) + a template with tools; "Generic" fallback | `--enable-auto-tool-choice --tool-call-parser <name>` |
| `tool_choice` | **not supported** | `none`, `auto`, `required` (`required` on the llama.cpp engine only, not MLX) | `auto`, `none`, `required`, named | `auto`, `none`, `required`, named (structured outputs) |
| `parallel_tool_calls` | yes | improved in 0.3.19 | **off by default**; per request `true` | per model and parser |
| `finish_reason` with a tool call | `tool_calls` (a `stop` is relabelled) | `tool_calls` | `tool_calls` | `tool_calls` for `auto`; **`stop` for forced or named** |
| Context overflow | **silent truncation** of oldest messages (`server/prompt.go`); default context **4k below 24 GiB VRAM, 32k for 24–48, 256k ≥ 48** (`https://docs.ollama.com/context-length`); `num_ctx` cannot be set through `/v1` | **(U)** | 400 `exceed_context_size_error`; `-c 0` = the model's own; `--context-shift` off | 400 "This model's maximum context length is N tokens" |
| Error shape | native `{"error": "…"}`; `/v1` "generally" `error.message`/`error.type`; 404 unknown model; 503 queue full (`OLLAMA_MAX_QUEUE` 512); 499 cancelled (`https://docs.ollama.com/api/errors`) | **(U)** | OpenAI shape, e.g. `{"error": {"code": 401, "message": "Invalid API Key", "type": "authentication_error"}}`; 503 "Loading model" | OpenAI shape; 404 `NotFoundError` |
| Model loading | on first request; kept 5 min (`OLLAMA_KEEP_ALIVE`) | JIT on by default; 60 min idle TTL; Auto-Evict keeps one | router mode loads on request | one model per process |
| Outbound traffic | app auto-update; ollama.com cloud models and web search (`OLLAMA_NO_CLOUD=1`); pulls | update checks, Hugging Face search, downloads ("stay local" for chats, `https://lmstudio.ai/docs/app/offline`); telemetry undocumented **(U)** | only `-hf`/`-mu`/`-dr`; `--offline` "prevents network access" | **usage stats to `stats.vllm.ai` on by default** (`VLLM_NO_USAGE_STATS=1`, `DO_NOT_TRACK=1`); HF Hub downloads (`HF_HUB_OFFLINE=1`); media URL fetches (`--allowed-media-domains`) |
| Rate-limit headers | none locally (429 + `Retry-After` from ollama.com cloud only) | none documented | none | none |

---

## 6. Native Messages endpoints: where they deviate from `api.anthropic.com`

| Target | URL | Auth | Body or header change | Known gaps |
|---|---|---|---|---|
| Bedrock runtime | `https://bedrock-runtime.{r}.amazonaws.com/anthropic/v1/messages` | `x-api-key: <Bedrock API key>` or SigV4 (service `bedrock`) **(U for SigV4 on this path)** | `model` = Bedrock id / inference profile | SSE identity **(U)**; no rate-limit headers documented |
| Bedrock mantle | `https://bedrock-mantle.{r}.api.aws/anthropic/v1/messages` | `x-api-key` / Bearer, or SigV4 service `bedrock-mantle` | ids without version suffix | no cross-region profiles; no server tools, Files, Skills, MCP connector, `fallbacks` |
| Vertex (Google-managed) | `…/publishers/anthropic/models/{m}:streamRawPredict` | OAuth bearer from the service account | remove `model`, add `anthropic_version: "vertex-2023-10-16"` | accepted betas per model **(U)**; `claude` docs: older models' "serving stacks reject the required beta header" (CCD `google-vertex-ai`) |
| Claude on Google Cloud (Anthropic-managed) | `https://claude.googleapis.com/v1/projects/{p}/locations/global/workspaces/{ws}/invoke/v1/messages` | Google auth (U: details not read) | none | new; not in the outline |
| Foundry | `https://{res}.services.ai.azure.com/anthropic/v1/messages` | `api-key` or `x-api-key`; Entra bearer | `model` = deployment | no `anthropic-ratelimit-*`; several features 400 on Azure hosting |
| Ollama | `http://127.0.0.1:11434/v1/messages` | none | none | **no `tool_choice`**, no `count_tokens`, no `cache_control`, no batches/citations/PDF; `budget_tokens` "accepted but not enforced"; base64 images only; counts approximate; one `input_json_delta` per tool |
| LM Studio | `http://127.0.0.1:1234/v1/messages` | optional token | none | thinking, `count_tokens`, images, usage, `stop_reason` set **(U)** |
| llama-server | `http://127.0.0.1:9931/v1/messages` (+ `count_tokens`) | optional key | `max_tokens` default 4096 | `message_delta.usage` = `output_tokens` only; `tool_choice` mapping **(U)** |
| vLLM | `http://127.0.0.1:8000/v1/messages` (+ `count_tokens`) | optional key, Bearer only | `--served-model-name` without `/` | needs tool-parser flags; `max_tokens: 0` → 400; WebSearch 400; per-request attribution hash defeats prefix caching before 0.17.1 (`CLAUDE_CODE_ATTRIBUTION_HEADER=0`) (`https://docs.vllm.ai/en/latest/serving/integrations/claude_code/`) |

**Anthropic's own position:** "Anthropic doesn't support routing Claude Code to non-Claude models through any gateway" (CCD `llm-gateway`). The local and Gemini routes are therefore Brahma's own responsibility. The capability probe is the only gate.

**Inbound note:** API version `2026-10-21` makes new SDKs send the key as `Authorization: Bearer` and asks gateways that "read or set `X-Api-Key`" to change (CPD `api/migration-2026-10-21`). `GatewayRoutes` already accepts exactly one of `x-api-key` or `Authorization: Bearer` (`GatewayRoutes.swift:326`), so nothing changes inbound. Upstream, the `anthropic` adapter's `x-api-key` is still accepted by `2023-06-01`, the version `claude` sends.

---

## 7. What `claude` does with no network (desk facts)

From CCD `env-vars`, `network-config`, `data-usage`, `llm-gateway-connect`, `llm-gateway-protocol` and `errors`, retrieved 2026-12-18. X1-0 (live, 2.1.325) is the evidence for `-p`.

- **The switch, verbatim:** `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` disables "auto-updates, telemetry, error reporting, the `/feedback` command, Claude-drafted feedback, release notes, the PR and MR status badge checks, and availability checks such as the fast mode check … Also disables feature-flag fetching … Official plugin marketplace auto-install isn't covered … Doesn't affect gateway model discovery". "Setting it to `0` or `false` still disables this traffic."
- **Not covered by the switch:**

  | Traffic | Host | How to stop it |
  |---|---|---|
  | WebFetch domain safety check | `api.anthropic.com`; "runs regardless of which model provider you use" | the **settings key** `skipWebFetchPreflight: true` |
  | Official-marketplace auto-registration | `downloads.claude.ai`, falling back to `github.com`; "first time a developer starts an interactive terminal session" | `CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL=1` |
  | First-run connectivity check | `api.anthropic.com`, `platform.claude.com`; "When either check fails, Claude Code prints the reason and exits" | skipped only with `forceLoginMethod: "gateway"` or `forceLoginGatewayUrl`. Whether `-p` with a fresh config dir and `ANTHROPIC_API_KEY` runs it is **(U)**; X1-0 legs a1/b ran fresh config dirs through a deny proxy and completed, which suggests not |
  | Session-quality survey | Anthropic; "regardless of provider" | `CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1` |
  | claude.ai MCP connectors | `mcp-proxy.anthropic.com` | only with a claude.ai login; gateway turns use an API key |

- **Opt-in gateway traffic:** gateway model discovery (`GET {base}/v1/models?limit=1000`, 3 s timeout) only with `CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY=1`. A connection-warming `HEAD /api/hello` goes to the base URL; the docs say it can be refused "without breaking anything". `GatewayRoutes` refuses it today, which is correct.
- **Background model calls:** the session title, recap, idle compaction and prompt suggestions all send model requests. `CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1` "also skips the background small/fast-model request that generates a session title". `DISABLE_NON_ESSENTIAL_MODEL_CALLS` is not in the current docs **(U: removed?)**. Behind a gateway the background model is "The main model, or the default Haiku model when `ANTHROPIC_API_KEY` … supplies an Anthropic Console key". X1-0 saw no background request in any `-p` leg.
- **Network failure:** "Claude Code retries transient failures up to 10 times with exponential backoff before showing you an error". The message reads `Connection refused — a firewall or proxy may be blocking it (ConnectionRefused)` (or `ECONNREFUSED`, `ENOTFOUND`, `EHOSTUNREACH`, `ECONNRESET`). `CLAUDE_CODE_MAX_RETRIES` defaults to 10, capped at 15. `API_TIMEOUT_MS` (header wait) defaults to 600000. Through a custom base URL the first-byte deadline is off, and the byte and event idle watchdogs are 300 s each (`CLAUDE_STREAM_IDLE_TIMEOUT_MS`, `CLAUDE_BYTE_STREAM_IDLE_TIMEOUT_MS`).
- **For non-Anthropic backends:**
  - `CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1` strips pre-release `anthropic-beta` values and their body fields: `context_management`, `defer_loading`/`strict`, `output_config.format`, `output_config.task_budget`, MCP tool search. It keeps extended context, interleaved thinking, effort, adaptive `thinking`, mid-conversation `role: "system"` entries, and `ANTHROPIC_BETAS`/`CLAUDE_CODE_EXTRA_BODY`.
  - `CLAUDE_CODE_ATTRIBUTION_HEADER=0` drops the attribution block prepended to `system`. Since v2.1.181 the block is stable per conversation behind a custom base URL.
  - `CLAUDE_CODE_AUTO_COMPACT_WINDOW` (minimum 100,000) is needed for any model with less than 1M context, because unknown ids are assumed 1M (since v2.1.323).
- **Per-turn offline profile (proposal, R11).** On top of X1's `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` and the per-turn `CLAUDE_CONFIG_DIR`:
  - `skipWebFetchPreflight: true` in the compiled settings;
  - `CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL=1`, `CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1`, `CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1`;
  - `CLAUDE_CODE_AUTO_COMPACT_WINDOW` set from the route's context.

  Each changes the canary shape (`ClaudeSettings.shape()`), so it lands as one change, with the X1b Task 7 egress-log probe (§9 L7) as its proof.

---

## 8. Recommendations for PROV-0 (the full X1b plan)

- **R1. Generalise the `anthropic` adapter instead of writing Claude translations.**
  - Today it hard-codes `https://{host}/v1/messages` and `x-api-key` (`AnthropicAdapter.upstream`).
  - Add a per-provider path prefix (`/anthropic` for Bedrock and Foundry) and an auth scheme (`x-api-key` | `api-key` | `bearer` | `sigv4(service)` | `google-oauth`).
  - Add a Vertex body transform: drop `model`, add `anthropic_version`, put the model in the URL.
  - This covers Claude on Bedrock, Foundry, Vertex and Claude Platform on AWS with one tested relay. The tap's usage reader, error relay and Ruling 55 billing already fit.
- **R2. `local` adapter.**
  - The `openai-compatible` translation over **loopback HTTP**: outline Task 1's direct loopback upstream, not the 443-only proxy, since `ProviderHost`/`Upstream` today refuse `http`, IP literals and `localhost`.
  - Auth: `Authorization: Bearer` when a key is configured. That works on all four (llama-server also takes `X-Api-Key`; vLLM takes Bearer only).
  - `/v1/messages` pass-through is an opt-in that must pass the capability probe.
  - The probe's 64k needle step detects Ollama's silent truncation, and the tools step detects missing `tool_choice`. Keep both mandatory for `local`.
- **R3. Meter fix (independent of X1b, small, fail-open today).**
  - In `OpenAICompatibleStream.usage`, read `prompt_tokens_details.cache_write_tokens` into `cacheWriteTokens`, set input = `prompt − cached − write`, and refuse (treat as no usage) when `cached + write > prompt`.
  - Responses (X2) reads `input_tokens_details` the same way.
  - Until probe O1 shows which TTL Chat writes use, price writes at the seed's 12 h rate (upper bound, Ruling 37).
- **R4. Stop-reason and refusal fixes in the CC translation.**
  - `content_filter` → `refusal`.
  - `delta.refusal` text → a text block and `refusal`.
  - Shipped: the text block, and a `content_filter` reply's tool calls dropped. The `refusal` stop reason is held at `end_turn` until probe O5 shows how `claude` treats it.
  - Keep "any parsed tool call ⇒ `tool_use`".
  - Map Gemini, Converse and Responses per §3; unknown values → `end_turn` for a normal finish, an `error` event for the malformed family.
- **R5. Pings.**
  - Translated streams emit `ping` every 15 s of upstream silence after the response head, and `message_start` as soon as the head arrives, so `claude`'s 300 s watchdogs never fire during a long local prefill.
  - Raise `Upstream.idleTimeout` for `local` routes, or make it per adapter. Today it equals `claude`'s watchdog (300 s).
  - Whether `claude` accepts a `ping` before `message_start` is **(U)**. Emitting `message_start` first avoids the question.
- **R6. Local host and doctor rules.**
  - Doctor lines: vLLM listening on a non-loopback address; vLLM without `VLLM_NO_USAGE_STATS=1`; Ollama without `OLLAMA_NO_CLOUD=1`, or with `OLLAMA_CONTEXT_LENGTH` below the route's context; llama-server not on its configured port (9931 vs 8080 differ by build).
  - An offline company refuses `ollama.com` cloud model names (`…-cloud`).
- **R7. Context.** Agent-level local routes require a declared context of ≥ 128k (the auto-compact floor is 100k), with `CLAUDE_CODE_AUTO_COMPACT_WINDOW` set per turn from the route. Smaller models stay text-only (the `textOnly` probe level).
- **R8. Provider state the Messages format cannot carry.**
  - Gemini thought signatures: a gateway-side store keyed by (turn-token session, `tool_use` id) and also text-part signatures, kept in engine memory with the session's lifetime. Fallback: `skip_thought_signature_validator`, with the quality loss recorded.
  - OpenAI Responses `store: false` reasoning items: the same store. For v1, keep `claude` → OpenAI on Chat Completions, where no echo is required.
  - Encoding signatures into `tool_use` ids is not viable: base64 signatures do not fit `^[A-Za-z0-9_-]{1,64}$`.
- **R9. Second hosts.**
  - Vertex needs `oauth2.googleapis.com` beside the model host.
  - Bedrock API keys are minted offline from IAM credentials, but short-term keys expire in ≤ 12 h.
  - `Provider.host` is one host today. Either allow a fixed, adapter-owned token host, or mint in-gateway on the same pinned egress path.
  - Recommend SigV4 with IAM keys for Bedrock: it does not expire, and it is what the outline specifies.
- **R10. Azure.**
  - Use the v1 endpoint with the deployment name in `model`, `api-key` header, and no `api-version` (outline drift).
  - Bill `content_filter` 400s at the estimate.
  - Read `retry-after-ms`.
  - Add a golden for the empty-id filter chunk and delta-less annotation chunks.
- **R11. Offline profile.** §7's settings, proven by an egress-log leg with the network off.
- **R12. Bedrock non-Claude models:** Converse/ConverseStream needs an event-stream decoder (CRC32 both ways, 24 MB payload cap, 128 KB headers) and SigV4. Alternatively, Bedrock's `/openai/v1/chat/completions` reuses `openai-compatible` with a bearer key; SigV4 on that path is **(U)**. PROV-0 picks one. The second is cheaper if the owner accepts Bedrock API keys.

---

## 9. TODO-owner: live legs (OWN-25)

Each leg is **owner-run**: the owner sets the key in their own shell, and no agent sees it.

- Write raw output to `~/brahma-probes/x1b0/<leg>/` and redact credentials before sharing: `sed -E 's/(key|token|authorization|x-api-key|api-key)[^,]*/\1: <redacted>/Ig'`.
- Placeholders: `$GEMINI_KEY`, `$GCP_PROJECT`, `$GCP_TOKEN` (from `gcloud auth print-access-token` or the service-account exchange), `$AWS_KEY_ID`, `$AWS_SECRET`, `$BEDROCK_KEY`, `$AZ_RES`, `$AZ_KEY`, `$AZ_DEPLOY`, `$OPENAI_API_KEY`, `$P` (local port), `$M` (local model).
- Record for every leg: the status, response headers (`-D -`), the raw body (SSE, or `xxd` for binary), and the usage fields.

```sh
TOOLS_CC='[{"type":"function","function":{"name":"get_weather","description":"Get weather","parameters":{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}}}]'
TOOLS_MSG='[{"name":"get_weather","description":"Get weather","input_schema":{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}}]'
ASK='Weather in Paris and Tokyo? Call the tool once for each city.'
```

### L1 Gemini API

- **G1.** Stream with tools and usage. Answers: framing, `event:` names, terminator, whether a function call arrives whole, the `id`, the finish reason that goes with a call, where `thoughtSignature` sits, and whether `usageMetadata` is on every chunk.

  ```sh
  curl -sN -D - "https://generativelanguage.googleapis.com/v1beta/models/<gemini-model>:streamGenerateContent?alt=sse" \
    -H "x-goog-api-key: $GEMINI_KEY" -H 'Content-Type: application/json' -d '{
    "contents":[{"role":"user","parts":[{"text":"'"$ASK"'"}]}],
    "tools":[{"functionDeclarations":[{"name":"get_weather","description":"Get weather",
      "parametersJsonSchema":{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}}]}],
    "toolConfig":{"functionCallingConfig":{"mode":"AUTO"}}}' | tee g1.sse
  ```

- **G2.** G1 plus `"streamFunctionCallArguments": true`: does the Gemini API accept it, and what is the `partialArgs` shape?
- **G3.** The second turn of G1: the model's parts with signatures, plus `functionResponse {id, name, response}` per call. Repeat (a) with the signature removed (expect 400) and (b) with `"skip_thought_signature_validator"`.
- **G4.** Errors: an unknown model (404 body) and a malformed schema (400 body). Also `:countTokens` with `generateContentRequest` incl. `tools` and `systemInstruction` (fields beyond `totalTokens`). Capture a 429's body and headers if one occurs; do not force one.
- **G5.** The OpenAI-compatible endpoint: `https://generativelanguage.googleapis.com/v1beta/openai/chat/completions` with `Authorization: Bearer $GEMINI_KEY`, `stream: true`, `stream_options.include_usage`, `tools: $TOOLS_CC`, then the second turn. Where is the thought signature carried, and does the second turn succeed without it?

### L2 Vertex

- **V1.** Gemini via `https://aiplatform.googleapis.com/v1/projects/$GCP_PROJECT/locations/global/publishers/google/models/<gemini-model>:streamGenerateContent?alt=sse` with `Authorization: Bearer $GCP_TOKEN` and the G1 body. Check `finishReason` spelling (`STOP` vs `FINISH_REASON_STOP`) and `trafficType`.
- **V2.** Claude, streamed, with tools and a cache point. Compare the event sequence byte-for-byte with the same request to `api.anthropic.com`, then send it again and read the `cache_*` usage.

  ```sh
  curl -sN -D - "https://aiplatform.googleapis.com/v1/projects/$GCP_PROJECT/locations/global/publishers/anthropic/models/claude-sonnet-5-5:streamRawPredict" \
    -H "Authorization: Bearer $GCP_TOKEN" -H 'Content-Type: application/json' -d '{
    "anthropic_version":"vertex-2023-10-16","max_tokens":512,"stream":true,
    "system":[{"type":"text","text":"<2,100+ tokens of fixed text>","cache_control":{"type":"ephemeral"}}],
    "tools":'"$TOOLS_MSG"',"messages":[{"role":"user","content":"'"$ASK"'"}]}'
  ```

- **V3.** V2 with the `anthropic-beta` header `claude` sends (X1-0's list of 9). Which betas are refused? Also `anthropic_version: "2026-10-21"`.
- **V4.** Errors: an unknown model, a bad `anthropic_version`, `max_tokens` too large. Is each one Anthropic-shaped or Google-shaped?
- **V5.** The service-account path: mint a token with the JWT-bearer grant (`POST https://oauth2.googleapis.com/token`), use it for V2, and record `expires_in`. Then try a self-signed JWT (`aud=https://aiplatform.googleapis.com/`, no scope) as the bearer on V2: accepted or 401?
- **V6.** Count tokens: `…/locations/global/publishers/anthropic/models/count-tokens:rawPredict` with `{"model":"claude-sonnet-5-5","messages":[{"role":"user","content":"hi"}]}`.

### L3 Bedrock

- **B1.** ConverseStream raw bytes. Answers: content type, frame headers, the payload form of each event, and `metadata` after `messageStop`.

  ```sh
  curl -sS -D b1.h -o b1.bin -X POST \
    "https://bedrock-runtime.us-east-1.amazonaws.com/model/<profile-id>/converse-stream" \
    --aws-sigv4 "aws:amz:us-east-1:bedrock" --user "$AWS_KEY_ID:$AWS_SECRET" -H 'Content-Type: application/json' \
    -d '{"messages":[{"role":"user","content":[{"text":"'"$ASK"'"}]}],
         "toolConfig":{"tools":[{"toolSpec":{"name":"get_weather","description":"Get weather","inputSchema":{"json":{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}}}}]},
         "inferenceConfig":{"maxTokens":300}}'
  xxd b1.bin | head -120; cat b1.h
  ```

- **B2.** SigV4 path encoding: the same request to a model id with `:` (e.g. `…-v1%3A0`) and to an inference-profile ARN. Record which succeed with curl's signer. The gateway's own signer gets goldens from these.
- **B3.** Bearer key and error shape: `-H "Authorization: Bearer $BEDROCK_KEY"` on `/converse` with `{"messages":[]}`. Record `x-amzn-ErrorType`, `x-amzn-RequestId` and the body.
- **B4.** Converse acceptance: consecutive `user` messages; a `role: "system"` message mid-conversation; a `toolResult` not directly after its `toolUse`; `toolConfig` omitted while history holds `toolUse`.
- **B5.** Native Messages: `POST https://bedrock-runtime.us-east-1.amazonaws.com/anthropic/v1/messages` with `x-api-key: $BEDROCK_KEY`, `anthropic-version: 2023-06-01`, `stream: true`, `tools: $TOOLS_MSG`. Then the same with SigV4 (`--aws-sigv4 "aws:amz:us-east-1:bedrock"`). Compare the SSE with first-party.
- **B6.** Caching: a `cachePoint {"type":"default","ttl":"1h"}` after 2,100+ tokens of system text, sent twice. Read `cacheWriteInputTokens`, `cacheReadInputTokens` and `cacheDetails`.

### L4 Azure / Foundry

- **Z1.** v1 chat, streamed, key as `api-key`, then the key as `Authorization: Bearer`:

  ```sh
  curl -sN -D - "https://$AZ_RES.openai.azure.com/openai/v1/chat/completions" -H "api-key: $AZ_KEY" \
    -H 'Content-Type: application/json' -d '{"model":"'"$AZ_DEPLOY"'","stream":true,"stream_options":{"include_usage":true},"tools":'"$TOOLS_CC"',"messages":[{"role":"user","content":"'"$ASK"'"}]}'
  ```

  Record the filter chunks (`prompt_filter_results` vs `prompt_annotations`), delta-less annotation chunks, `x-ratelimit-*`, `retry-after-ms` and `apim-request-id`.
- **Z2.** Filtered output: a benign request for a full copyrighted song lyric (expected `protected_material_text`). Record `finish_reason: content_filter`, the final chunk, and the usage chunk.
- **Z3.** Claude in Foundry: `POST https://$AZ_RES.services.ai.azure.com/anthropic/v1/messages` with `x-api-key: $AZ_KEY`, `anthropic-version: 2023-06-01`, `stream: true`, `tools: $TOOLS_MSG`. Record headers (no `anthropic-ratelimit-*` expected) and the SSE.

### L5 OpenAI

- **O1.** Chat with no caching fields, as the gateway sends today, with 2,100+ tokens of fixed system text, sent twice. Do `cache_write_tokens` appear by default, i.e. is implicit mode writing? Then add `"prompt_cache_options":{"mode":"explicit"}` and a breakpoint.

  ```sh
  curl -sN -D - https://api.openai.com/v1/chat/completions -H "Authorization: Bearer $OPENAI_API_KEY" -H 'Content-Type: application/json' -d '{
    "model":"gpt-6.2-sol","stream":true,"stream_options":{"include_usage":true,"include_obfuscation":false},"max_tokens":200,
    "messages":[{"role":"system","content":"<2,100+ tokens of fixed text>"},{"role":"user","content":"'"$ASK"'"}],"tools":'"$TOOLS_CC"'}'
  ```

  Also record the streamed `tool_calls` pattern: `id`/`name` on the first piece only? Interleaving across indexes?
- **O2.** O1 as sent today (`role: "system"`, `max_tokens`) on each pinned model: accepted, or 400? Then with `developer` and `max_completion_tokens`.
- **O3.** A `prompt_cache_breakpoint` with `"ttl":"12h"` on Chat: 400 or accepted? Then the same on Responses with `store: false`. Read `input_tokens_details.cache_write_tokens_details`.
- **O4.** Responses with a tool call and `store: false`: the event order (`content_part.added` before the first `output_text.delta`?), the reasoning item with `encrypted_content`, and the second turn without echoing it (error, or quality only?).
- **O5. `claude` on `stop_reason: "refusal"` (gates R4's stop reason).** The translation keeps `end_turn` for refusals (`OpenAICompatibleStream.emitRefusalStopReason = false`) until this runs. Serve a gateway reply forced to a refusal to the real `claude -p`, compiled as a gateway turn is (`--model brahma-standard --fallback-model brahma-standard`, `ANTHROPIC_BASE_URL` at a loopback stub that answers every `/v1/messages` with `message_start`, one text block "I can't help with that.", `message_delta {"stop_reason":"refusal"}`, `message_stop`, and logs each request). Record: how many `/v1/messages` requests one turn sends (more than one = a retry, i.e. a double charge), the exit code, the `--output-format stream-json` `result` event (`subtype`, `is_error`, `stop_reason`, the text), and the `claude --version`. Repeat with `end_turn` as the control. Flip the flag only if the turn ends once, not as an error, with the text intact.

### L6 Local servers

The owner installs each server; nothing is downloaded by an agent. For each of Ollama (11434), LM Studio (1234), llama-server (9931, or the build's port), and vLLM (8000, started with `--host 127.0.0.1 --enable-auto-tool-choice --tool-call-parser <parser>`), with a tool-capable model `$M`:

- **A. Chat stream with tools.** Count the chunks that carry `arguments`, check `id`/`index`, `finish_reason`, and where `usage` arrives.

  ```sh
  curl -sN http://127.0.0.1:$P/v1/chat/completions -H 'Content-Type: application/json' \
    -d '{"model":"'"$M"'","stream":true,"stream_options":{"include_usage":true},"tools":'"$TOOLS_CC"',"messages":[{"role":"user","content":"'"$ASK"'"}]}'
  ```

- **B.** A sent twice with 2,000 tokens of fixed system text: the cached-token field (`cached_tokens`, `cache_n`, `prompt_eval_cached_count` on `/api/chat`).
- **C.** A with `"tool_choice":"required"`, then named: accepted or ignored; the `finish_reason`.
- **D. Messages stream.** Check `message_start.usage`, the number of `input_json_delta` events, `message_delta.usage`, and `stop_reason`.

  ```sh
  curl -sN http://127.0.0.1:$P/v1/messages -H 'content-type: application/json' -H 'anthropic-version: 2023-06-01' \
    -d '{"model":"'"$M"'","max_tokens":512,"stream":true,"tools":'"$TOOLS_MSG"',"tool_choice":{"type":"any"},"messages":[{"role":"user","content":"'"$ASK"'"}]}'
  ```

- **D2.** D with a body shaped like the one `claude` actually sends. X1-0's `docs/research/probes/x1-0/logs/a1/stub.log` records only its shape: the top-level keys, the roles, and the block types and lengths. The simplest faithful version is to point `claude -p` straight at the local server with `ANTHROPIC_BASE_URL=http://127.0.0.1:$P` and `--model $M`, in a fresh `CLAUDE_CONFIG_DIR`. Otherwise, build a body with a `role: "system"` entry inside `messages`, `context_management`, `thinking`, `output_config` and X1-0's `anthropic-beta` list. Accepted or refused?
- **E.** `POST /v1/messages/count_tokens` (expect 404 on Ollama).
- **F.** Overflow: a prompt at about 1.5× the context. Is there an error, or (Ollama) a `prompt_eval_count` smaller than the prompt?
- **G.** With a key configured: `Authorization: Bearer`, `x-api-key`, and none. Compare statuses and bodies.
- **H.** `"model":"nope"`: the status and error body.
- **I.** Idle and serving: `lsof -nP -i -a -p $(pgrep -f <server>)` every 2 s for 5 minutes. Record every non-loopback address.
- **J. Timing.** The time to first byte for a 64k-token prompt, measured against the 300 s watchdog (R5).

### L7 `claude` offline (X1b Task 7)

The X1-0 harness can be reused with `docs/research/probes/x1-0/run_probes.sh` and the stub.

- **P1.** Network off (Wi-Fi off, no VPN), a fresh `CLAUDE_CONFIG_DIR`, the stub at `http://127.0.0.1:<port>`, and the env:

  ```sh
  CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
  CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL=1
  CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY=1
  CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1
  ```

  plus `skipWebFetchPreflight: true` in the config dir's settings and the hex `ANTHROPIC_API_KEY`. Run `claude -p "Reply with exactly: ok" --output-format stream-json --verbose`.

  Record: the exit, the `result`, and whether a first-run connectivity check fails the turn. Run `sudo tcpdump -i any -n 'not host 127.0.0.1'` and `lsof -nP -i -a -p <pid>` alongside; any DNS lookup counts.
- **P2.** P1 with the network on and the deny proxy (X1-0 `deny_proxy.py`): the CONNECT list with and without each of the three extra switches.
- **P3.** P1 with a prompt that makes `claude` use WebFetch on a URL: does the preflight still try `api.anthropic.com` with `skipWebFetchPreflight`?
- **P4.** Stub conformance: a stream without `message_delta` (expect a dropped-connection retry); a stream silent for 310 s with and without `ping` every 15 s (the watchdog); a `ping` before `message_start`; `retry-after: 61` on a 429 (expect an immediate error); `count_tokens` 404 (expect the character estimate).
- **P5.** An unknown model id with `CLAUDE_CODE_AUTO_COMPACT_WINDOW=100000`: the `max_tokens` sent and when compaction triggers.

---

## 10. Open questions for PROV-0

1. **generateContent or the Interactions API for Gemini?** The docs now lead with Interactions. Its named events map more directly to Messages, but it is newer and its tool and usage details were not read here.
2. **Local default: Chat Completions translation (R2) or `/v1/messages` pass-through?** This document recommends translation by default with pass-through opt-in. L6 D2 decides whether pass-through is viable at all with `claude`'s real bodies.
3. **Bedrock non-Claude: Converse plus an event-stream decoder, or `/openai/v1` Chat Completions?** (R12). This depends on whether SigV4 works on `/openai/v1` (U) and whether the owner accepts Bedrock API keys (short-term keys expire in ≤ 12 h).
4. **Anthropic-managed Claude on Google Cloud** (`claude.googleapis.com`): add it as a target beside the Google-managed `rawPredict`?
5. **Thought-signature store (R8):** its lifetime (session, or longer, for `--resume` across engine restarts) and where it lives (engine memory only, or the DB encrypted). A resume after a restart would otherwise need the dummy signature.
6. **R3 now or with PROV?** It is a two-line fix to a fail-open meter path on a shipped adapter. This document recommends now, as a small `Sources/` change outside pre-work.
7. **`CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1` on non-Anthropic routes?** It shrinks what the translation must refuse or drop (`context_management`, tool search), but it changes the canary shape and removes tool search for those routes.
8. **Vertex token host (R9):** allow an adapter-owned second host (`oauth2.googleapis.com`) on a provider, or route the exchange some other way?

---

## Sources (all retrieved 2026-12-18)

- **Gemini:**
  - `https://aistudio.google.com/api-reference/generate-content`
  - `…/api-reference/generate-content/stream-generate-content.md`
  - `…/api-reference/caching`
  - `…/api-reference/tokens/count-tokens.md`
  - `…/api-reference/api-versions.md`
  - `…/docs/function-calling.md?generate-content=true`
  - `…/docs/thought-signatures.md?generate-content=true`
  - `…/docs/thinking.md?generate-content=true`
  - `…/docs/tokens.md?generate-content=true`
  - `…/docs/caching.md?generate-content=true`
  - `…/docs/api-key.md?generate-content=true`
  - `…/docs/openai.md`
  - `…/docs/api-errors.md?generate-content=true`
  - `…/docs/rate-limits.md`
  - `…/docs/troubleshooting.md`
  - `…/docs/streaming.md`
- **Vertex:**
  - `https://docs.cloud.google.com/vertex-ai/generative-ai/docs/multimodal/function-calling`
  - `…/vertex-ai/generative-ai/docs/reference/rest/v1/GenerateContentResponse`
  - `…/vertex-ai/generative-ai/docs/start/express-mode/overview`
  - `…/vertex-ai/generative-ai/docs/partner-models/claude/prompt-caching`
  - `…/vertex-ai/generative-ai/docs/partner-models/claude/count-tokens`
  - `…/gemini-enterprise-agent-platform/models/partner-models/claude/use-claude`
  - `…/gemini-enterprise-agent-platform/models/partner-models/claude/quotas`
  - `…/gemini-enterprise-agent-platform/reference/rest/Shared.Types/FunctionCallingConfig`
  - `https://developers.google.com/identity/protocols/oauth2/service-account`
  - `https://google.aip.dev/auth/4111`
- **Bedrock:**
  - User guide (`https://docs.aws.amazon.com/bedrock/latest/userguide/`): `endpoints.html`, `inference-messages-api.html`, `conversation-inference.html`, `tool-use.html`, `tool-use-client-side.html`, `api-keys.html`, `api-keys-how.html`, `prompt-caching.html`, `cross-region-inference.html`, `troubleshooting-api-error-codes.html`, `model-parameters-anthropic-claude-messages-request-response.html`
  - API reference (`https://docs.aws.amazon.com/bedrock/latest/APIReference/`): `API_runtime_Converse.html`, `API_runtime_ConverseStream.html`, `API_runtime_ContentBlock.html`, `API_runtime_ContentBlockStart.html`, `API_runtime_ContentBlockDelta.html`, `API_runtime_ToolResultBlock.html`, `API_runtime_ToolChoice.html`, `API_runtime_ToolSpecification.html`, `API_runtime_TokenUsage.html`, `API_runtime_Message.html`, `API_runtime_InvokeModelWithResponseStream.html`, `CommonErrors.html`
  - `https://docs.aws.amazon.com/IAM/latest/UserGuide/create-signed-request.html`
  - `https://docs.aws.amazon.com/lexv2/latest/dg/event-stream-encoding.html`
  - `https://smithy.io/2.0/aws/amazon-eventstream.html`
- **OpenAI** (`https://developers.openai.com/api/`):
  - `reference/resources/chat/subresources/completions/methods/create`
  - `…/chat/subresources/completions/streaming-events`
  - `reference/resources/responses/methods/create`
  - `…/responses/streaming-events`
  - `reference/overview`
  - `docs/guides/prompt-caching`
  - `docs/guides/function-calling`
  - `docs/guides/reasoning`
  - `docs/guides/rate-limits`
  - `docs/guides/error-codes`
- **Azure** (`https://learn.microsoft.com/en-us/azure/foundry/`):
  - `openai/api-version-lifecycle`
  - `openai/reference`
  - `openai/concepts/content-streaming`
  - `openai/how-to/quota`
  - `openai/how-to/prompt-caching`
  - `foundry-models/how-to/use-foundry-models-claude`
  - `https://learn.microsoft.com/en-us/azure/foundry-classic/foundry-models/concepts/content-filter`
  - `https://learn.microsoft.com/en-us/azure/foundry-classic/foundry-models/supported-languages`
  - `https://learn.microsoft.com/en-us/rest/api/microsoft-foundry/azureopenai/chat`
- **Anthropic and Claude Code:**
  - Platform docs (`https://platform.claude.com/docs/en/`): `build-with-claude/streaming`, `build-with-claude/handling-stop-reasons`, `api/messages/create`, `api/errors`, `api/rate-limits`, `api/migration-2026-10-21`, `agents-and-tools/tool-use/fine-grained-tool-streaming`, `build-with-claude/claude-in-amazon-bedrock`, `build-with-claude/claude-platform-on-aws`, `build-with-claude/claude-models-on-google-cloud/overview`, `build-with-claude/claude-models-on-google-cloud/google-managed`, `build-with-claude/claude-in-microsoft-foundry`, `cli-sdks-libraries/libraries/openai-sdk`
  - Claude Code docs (`https://code.claude.com/docs/en/`): `env-vars`, `network-config`, `data-usage`, `llm-gateway`, `llm-gateway-connect`, `llm-gateway-protocol`, `errors`, `costs`, `amazon-bedrock`, `google-vertex-ai`, `claude-apps-gateway-deploy`
- **Ollama:**
  - `https://docs.ollama.com/api/anthropic-compatibility`
  - `https://docs.ollama.com/api/openai-compatibility`
  - `https://docs.ollama.com/api/usage`
  - `https://docs.ollama.com/api/errors`
  - `https://docs.ollama.com/context-length`
  - `https://docs.ollama.com/faq`
  - `https://docs.ollama.com/capabilities/tool-calling`
  - `https://ollama.com/blog/streaming-tool`
  - `https://ollama.com/blog/claude`
  - Source in `github.com/ollama/ollama`: `openai/openai.go`, `middleware/openai.go`, `anthropic/anthropic.go`, `server/prompt.go`, `envconfig/config.go`
- **LM Studio:**
  - `https://lmstudio.ai/docs/developer/openai-compat`
  - `…/openai-compat/tools`
  - `…/anthropic-compat`
  - `…/anthropic-compat/messages`
  - `…/api-changelog`
  - `…/rest/endpoints`
  - `…/rest/streaming-events`
  - `…/core/authentication`
  - `…/core/server/settings`
  - `…/core/ttl-and-auto-evict`
  - `https://lmstudio.ai/docs/cli/serve/server-start`
  - `https://lmstudio.ai/docs/app/offline`
- **llama.cpp:**
  - `https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md`
  - `…/docs/function-calling.md`
  - `https://huggingface.co/blog/ggml-org/anthropic-messages-api-in-llamacpp`
  - Source: `tools/server/server-task.cpp`, `server-http.cpp`, `common/chat.cpp`
  - PRs #12379, #13800, #15444, #16052, #17570; issue #20198
- **vLLM:**
  - `https://docs.vllm.ai/en/latest/serving/online_serving/`
  - `…/serving/integrations/claude_code/`
  - `…/features/tool_calling/`
  - `…/usage/security/`
  - `…/usage/usage_stats/`
  - Source in `github.com/vllm-project/vllm`: `entrypoints/anthropic/serving.py`, `entrypoints/openai/chat_completion/serving.py`, `generate/base/protocol.py`, `launchers/launcher.py`
  - PR #29971

**Spot-checked directly** (re-fetched by the author after the research pass): llama-server's default port 9931 and host 127.0.0.1 (README options table); OpenAI `cache_write_tokens`, `cache_write_tokens_details` and the GPT-6.2 `instructions` note (prompt-caching guide); Bedrock's endpoint and API-support table (`endpoints.html`); Ollama's `/v1/messages` supported and unsupported lists. Everything else is as read in one pass; items without a direct quote above carry the same confidence as their (U) marking.
