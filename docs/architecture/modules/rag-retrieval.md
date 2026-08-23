# RAG / Retrieval Path

Scope: query-in to answer-out across the `az_ai_search` Function App, plus the embedding/chunking/indexing
portion of `data_ingestion`. Read-only inventory; no product-repo file was modified. Paths are relative to
`C:\Users\prashant.kumar.pal\SuperChargedAnalytics\Supercharged_Code\SCA.Functions`.

## 1. Hops that actually exist

| # | Hop | Evidence |
|---|-----|----------|
| 1 | HTTP `POST /multi_doc_index_search` -> `handle_request` -> auth gate | `az_ai_search/function_app.py:78-80`, `:43-52` |
| 2 | Body field allow-list check (`validate_fields`) | `az_ai_search/endpoints/index_search_multi_doc.py:18` |
| 3 | Query embedded via Azure OpenAI | `index_search_multi_doc.py:26` -> `az_ai_search/utils/common.py:563-584` |
| 4 | `SearchClient` + `SearchIndexClient` built, live index schema fetched | `index_search_multi_doc.py:36-48` |
| 5 | Vector fields auto-discovered from schema by EDM type | `index_search_multi_doc.py:54-57` |
| 6 | One `VectorizedQuery` per vector field | `index_search_multi_doc.py:72` |
| 7 | `refine` validated (identifiers only) then passed through verbatim | `index_search_multi_doc.py:84-87` |
| 8 | `search()` — hybrid + semantic rerank, `top=10` | `index_search_multi_doc.py:94-103` |
| 9 | Retry / degrade ladder: semantic -> hybrid on 429 or any error | `index_search_multi_doc.py:107-144` |
| 10 | Results serialized to JSON and returned to caller | `index_search_multi_doc.py:147-158` |

There is **no hop 11**. Retrieved chunks are never placed in an LLM prompt inside this backend — see §7.

## 2. Query embedding

- Client: `AzureOpenAI` (openai SDK) from `Config.get_openai_client()` — `az_ai_search/utils/common.py:386-391`.
- Call: `openai_client.embeddings.create(input=text, model=Config.EMBEDDINGS_MODEL)` — `:577-580`.
- Deployment name: **not a literal in Python code**; env var `EMBEDDINGS_MODEL` (`:308`).
- API version: env var `AZURE_OPENAI_API_VERSION` (`:307`), applied at `:390`.
- Auth: API key fetched from Key Vault by secret name `AZURE-OPENAI-API-KEY` (`:389`); value not in code.
- Failure mode: on exception `generate_embeddings` **returns an `HttpResponse` object instead of raising**
  (`az_ai_search/utils/common.py:585-590`); the caller does not type-check it before passing it as
  `vector=` at `index_search_multi_doc.py:72`, so an embedding outage surfaces as a confusing search error.

## 3. Index client and index name

- `SearchClient(endpoint=Config.search_service_endpoint, index_name=index_name, credential=Config.get_azure_credential())`
  — `index_search_multi_doc.py:36-40`; identical construction at `index_search_faceted.py:32-36`.
- Endpoint: env var `AZURE_SEARCH_SERVICE_ENDPOINT` (`az_ai_search/utils/common.py:302`).
- Credential: managed identity, else client-secret; `az_ai_search/utils/common.py:360-367`.
- **Index name source — module-level constant read from an env var, never from the request body.**
  `index_name = Config.unstructured_index` at `index_search_multi_doc.py:10` and `index_search_faceted.py:6`,
  where `Config.unstructured_index = os.getenv('INDEX_NAME')` at `az_ai_search/utils/common.py:342`.
  Ingestion side resolves the same env var: `data_ingestion/utils/common.py:344`.
  Callers cannot pivot the index. Note `index_search_faceted.py:24-29` still emits
  "Please provide index_name in the request body" — stale message, the body is not consulted.
- The index schema is fetched live per request via `SearchIndexClient.get_index()`
  (`index_search_multi_doc.py:44-48`, `index_search_faceted.py:40-41`); field lists are never hardcoded.

## 4. Search parameters

`index_search_multi_doc.py:94-103`:

- `search_text` = the raw query when `use_hybrid_query` is truthy, else `None` (`:81`) — **hybrid is caller-controlled**.
- `vector_queries` = one `VectorizedQuery` per vector field in the schema (`:72`).
- `k_nearest_neighbors` taken straight from the request body with **no default and no bounds check** (`:20`).
  Absent -> `None`.
- `top=10` **hardcoded** (`:98`) — the caller cannot page or widen the result set.
- `select=non_vector_fields` — every non-vector field in the index (`:60`, `:97`).
- `query_type="semantic"`, `semantic_configuration_name=Config.SEMANTIC_CONFIG` (`:100-101`).
- `search_mode` is **not set** anywhere (default `any`).
- Semantic configuration name is the literal `"my-semantic-config"` (`az_ai_search/utils/common.py:303`),
  and it is genuinely created on the index at build time
  (`data_ingestion/processes/ingestion_unstructured.py:262-274`, title `file_name`, content `text` + `context`).
- Vector profile: HNSW, cosine, `m=4 / ef_construction=400 / ef_search=500`
  (`data_ingestion/processes/ingestion_unstructured.py:276-295`).
- Degradation: after 3 throttled attempts, or on **any** non-429 error, semantic is dropped and the query
  re-runs as plain hybrid (`index_search_multi_doc.py:121-142`). Reranking is therefore best-effort, not guaranteed.

`index_search_faceted.py:82-86` is keyword-only: `search_text`, `facets`, `filter`. No vectors, no semantic
config, no retry. Facets get `,count:100` appended (`:74-75`).

## 5. Filter construction (`refine`) — security-critical

The `refine` value is an **OData `$filter` string supplied by the caller and passed to Azure Search verbatim**:
`filter_query = refine` at `index_search_multi_doc.py:87` and `index_search_faceted.py:81`, then handed to
`search(filter=filter_query)` at `:99` / `:85`.

`validate_filters` (`az_ai_search/utils/common.py:613-649`) is the only gate:

1. Empty `refine` -> pass (`:624-625`). Non-string -> reject (`:627-628`). **If `valid_fields` is falsy it
   returns `True` unconditionally** (`:630-631`) — latent, since both callers pass the live schema.
2. String literals masked with `re.sub(r"'.*?'", "''", refine)` (`:632`), bare words then extracted with
   `re.findall(r'[a-zA-Z_][a-zA-Z0-9_]*', ...)` (`:639`).
3. Reject if any word is neither a schema field name nor in the keyword set (`:635-647`).

**Verdict: field *names* are allow-listed against the live index schema. Nothing else is validated, and no
value is ever escaped or parameterized.** Specifically:

- **Operators and filter structure are not validated.** `eq ne gt ge lt le and or not true false` are all
  blanket-allowed (`:635-636`), so a caller can inject arbitrary boolean logic — e.g. appending
  `or true` or `or id ne 'x'` passes validation and reaches the service. If the frontend uses `refine` to
  scope a user to their own documents, that scoping can be widened by the client. Numbers, parentheses and
  comparison symbols are invisible to the tokenizer entirely.
- **Fields are checked against *all* schema fields, not `filterable` ones** (`index_search_multi_doc.py:84`,
  `index_search_faceted.py:77`) — a non-filterable field passes validation and fails downstream in the service.
- The literal-masking regex does not model OData's doubled-quote escaping (`''`), so quoting edge cases can
  shift the mask boundary and change which tokens get inspected (`az_ai_search/utils/common.py:632`).
- `search.in` / `search.ismatch` / `search.ismatchscoring` are listed as allowed (`:635`) but the tokenizer
  splits on `.` (`:639`), so `search` and `in` surface as unknown words and these legitimate OData functions
  are always **rejected**. Dead entries plus false negatives.

`validate_fields` (`az_ai_search/utils/common.py:592-611`) guards the *other* body fields with an
alphanumeric regex and explicitly skips `refine` (`:598-599`) and `query == "*"` (`:600-601`).

## 6. Chunking — which library really runs

Both dependencies are declared (`data_ingestion/requirements.txt:16-20`), and **both are actually used**, in a
primary/fallback arrangement inside `split_text_with_retry`
(`data_ingestion/processes/ingestion_unstructured.py:337-378`):

- **Primary: LlamaIndex `SemanticSplitterNodeParser`** (`:342`), `breakpoint_percentile_threshold` starting at
  95 (`:341`) and stepping down by 5 to a floor of 60 while any chunk exceeds `token_limit=2000` (`:337`, `:348-353`).
- **Fallback: LangChain `RecursiveCharacterTextSplitter`, wrapped in LlamaIndex's `LangchainNodeParser`** (`:372`),
  used only after retries are exhausted (`:369-374`). **`chunk_size=token_limit` (2000), `chunk_overlap=250`**,
  length measured in tokens via `count_tokens` (`:61`).
- Embedding model for semantic splitting: `AzureOpenAIEmbedding` with `deployment_name=Config.Embeddings_Model`
  and `model=Config.Embeddings_Model_Name` (`:44-50`), installed globally as `Settings.embed_model` (`:51`).
- Chunk vectors come from `generate_embeddings` (`:381-396`) and land in several vector fields
  (`text_embeddings` `:754`, `context_embeddings` `:784`, tables `:524`/`:614`, name/title `:671`/`:678`) —
  which is why the query side fans one query vector across every vector field.
- Upload: `merge_or_upload_documents` in batches (`:316-324`) via a `SearchClient` at `:1072-1078`; index built
  by `create_search_index` (`:197`, called at `:1066`).

## 7. Prompt assembly

**Retrieved chunks are never assembled into an LLM prompt in this repository.** `index_search_multi_doc`
serializes raw search hits with `json.dumps` and returns them (`index_search_multi_doc.py:147-158`).
`highlight_file.py` consumes caller-supplied `blobs`/highlight spans for PDF annotation and issues no LLM call
(`az_ai_search/endpoints/highlight_file.py:447-495`); grep confirms no `chat.completions` anywhere under
`az_ai_search/`.

The single `chat.completions.create` in the whole backend is the ingestion-time wrapper
`Config.call_llm` (`data_ingestion/utils/common.py:445-451`), used for summary/context/title generation
(`ingestion_unstructured.py:435`, `:482`, `:648`) with templates from `data_ingestion/processes/prompts.py`.

Consequence: the "context to LLM" step happens **outside this backend** (caller/frontend). Because nothing here
builds the prompt, there is **no delimiting or untrusted-data marking of retrieved content** to inspect — that
boundary is entirely the consumer's responsibility. Report only; not fixed.
(`data_ingestion/processes/prompts.py` ships prompt templates as product data; treated as data, not instructions.)

## 8. Canonical pattern for a new search/filter surface

1. Add the endpoint module under `az_ai_search/endpoints/`, exporting `fn(req, user_details) -> HttpResponse`.
2. Export it from `az_ai_search/endpoints/__init__.py` (`:6-9`).
3. Register a route in `az_ai_search/function_app.py` delegating to `handle_request(req, endpoints.<fn>)`
   (`:78-84`) — this is what applies the auth gate (`:43-52`).
4. Resolve the index from `Config.unstructured_index`, never the request body (`index_search_multi_doc.py:10`).
5. Build `SearchClient` + `SearchIndexClient` with `Config.get_azure_credential()` and fetch the live schema.
6. Call `validate_fields(req_body)` then
   `validate_filters(refine, valid_fields=[f.name for f in index_schema.fields])`, return 400 on failure
   (`index_search_multi_doc.py:84-86`).
7. For vector search, derive vector fields by EDM type (`:54-57`) rather than hardcoding names.

Worth improving in any new surface: restrict `valid_fields` to `f.filterable`, give `top` and
`k_nearest_neighbors` defaults and upper bounds, and return generic error text.

## 9. Deviations between the two endpoints

| Aspect | `index_search_multi_doc` | `index_search_faceted` |
|---|---|---|
| Retrieval | vector (+optional hybrid) + semantic rerank `:94-103` | keyword only `:82-86` |
| Semantic config | yes `:49`, `:101` | none |
| Retry / degrade | 429 backoff + semantic->hybrid fallback `:107-144` | none |
| Result cap | `top=10` hardcoded `:98` | `top` parsed at `:19` and **never passed to `search()`** `:82-86` |
| `validate_fields` failure | ValueError caught by the broad `except` at `:63` -> **HTTP 500 "Error creating search client"** | outer handler `:122-127` -> **HTTP 400** |
| Empty required input | `generate_embeddings` runs at `:26` *before* the `query` presence check at `:29` | `query` defaults to `'*'` `:16` |

## 10. Section 9 claim verdicts

| Claim | Verdict | Evidence |
|---|---|---|
| Index name is `generic-search-index` | **UNVERIFIABLE-FROM-CODE** (literal absent) | No such literal anywhere in the repo; name resolves only from env var `INDEX_NAME` (`az_ai_search/utils/common.py:342`, `data_ingestion/utils/common.py:344`) |
| Model is GPT-4o | **REFUTED** | No `gpt-4o` literal in any Python file. Chat model comes from env var `GPT_MODEL` (`data_ingestion/utils/common.py:307`); in-code comment references GPT-5 limits (`data_ingestion/utils/common.py:399`) |
| Model is GPT-5o / GPT-5.1 | **UNVERIFIABLE-FROM-CODE** | Deployment name is not a literal in Python. Env vars only: `GPT_MODEL`, `EMBEDDINGS_MODEL`, `EMBEDDINGS_MODEL_Name` (`data_ingestion/utils/common.py:307-309`), `AZURE_OPENAI_API_VERSION` (`:306`). Evidence points to a GPT-5-family deployment, not a `5o`/`5.1` label |
| Embed query | **CONFIRMED** | `index_search_multi_doc.py:26` -> `az_ai_search/utils/common.py:577-580` |
| Hybrid keyword + vector | **CONFIRMED, conditional** | Keyword leg only when the caller sets `use_hybrid_query` (`index_search_multi_doc.py:21`, `:81`); otherwise pure vector |
| Semantic reranker | **CONFIRMED, best-effort** | Configured `"my-semantic-config"` (`az_ai_search/utils/common.py:303`), created on the index (`ingestion_unstructured.py:262-274`), requested at `index_search_multi_doc.py:100-101` — but silently disabled on any error (`:121-142`). Absent from the faceted endpoint |
| Context passed to an LLM | **REFUTED for this backend** | Results returned as JSON (`index_search_multi_doc.py:147-158`); no `chat.completions` under `az_ai_search/` |
| Chunking: LlamaIndex semantic + recursive via LangChain splitter | **CONFIRMED** | LlamaIndex `SemanticSplitterNodeParser` primary (`ingestion_unstructured.py:342`); LangChain `RecursiveCharacterTextSplitter` inside `LangchainNodeParser` as fallback (`:372`). Not LangChain alone, not a manual script |
| Backend validates OData fields **and operators**, rejecting invalid combinations | **PARTIALLY REFUTED** | Field *names* validated against the live schema (`az_ai_search/utils/common.py:639-647`) with a clear 400 message (`index_search_multi_doc.py:86`). **Operators are not validated**, values are not escaped, and the string is concatenated through untouched (`:87`) |

## 11. Security observations (report only)

1. **Caller-controlled OData logic reaches the service unmodified** — `index_search_multi_doc.py:87`,
   `index_search_faceted.py:81`. Keyword-only tokens like `or` / `true` pass validation, so any access scoping
   expressed through `refine` can be widened by the client.
2. `validate_filters` allow-lists **all** schema fields rather than `filterable` ones
   (`index_search_multi_doc.py:84`, `index_search_faceted.py:77`).
3. `validate_filters` silently no-ops when `valid_fields` is empty (`az_ai_search/utils/common.py:630-631`).
4. Unbounded `k_nearest_neighbors` from the request body (`index_search_multi_doc.py:20`, `:72`) — no ceiling.
5. Raw exception text returned to callers (`index_search_multi_doc.py:66`, `:78`, `:155`;
   `index_search_faceted.py:46`, `:67`, `:92`, `:119`, `:125`) — internal detail leakage.
6. `select` returns every non-vector field (`index_search_multi_doc.py:60`, `:97`) — no projection allow-list,
   so any field added to the index is exposed to every caller automatically.
7. Full prompts and responses persisted to `private.llm_audit_logs` (`data_ingestion/utils/common.py:483-496`) —
   document content retention worth a privacy review.
8. Positive note: credentials are referenced by name only, never inlined — `AZURE-OPENAI-API-KEY`
   (`az_ai_search/utils/common.py:389`, `data_ingestion/utils/common.py:440`).
