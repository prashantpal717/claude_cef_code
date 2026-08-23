---
name: new-config-setting
description: Add an environment-driven setting to the Config classes correctly. There are two that drift, they load at import time, and the common boolean idiom is broken.
---

# New config setting

Small, frequent, and easy to get wrong. Detail:
`<ctx>/docs/architecture/modules/cross-cutting.md`.

## There are two `Config` classes and they drift

| App | File |
|---|---|
| `az_ai_search` | `az_ai_search/utils/common.py` |
| `data_ingestion` | `data_ingestion/utils/common.py` |

**Changing one does not change the other.** Decide deliberately whether the setting belongs to one
app or both, and say which in the PR. If both, add it to both in the same change — a setting present
in one app only is a silent runtime failure in the other.

## The boolean trap

```python
FLAG = bool(os.getenv("MY_FLAG"))          # WRONG — "false" is truthy
FLAG = os.getenv("MY_FLAG", "").strip().lower() == "true"   # correct
```

`IS_PII_TEXT_REDACTION` and `DB_IS_CREATE_TABLE` both have this bug, so neither can be switched off
by setting it to `"false"`. **Do not add a third.** Do not fix the existing two unless that is the
assigned task — changing them alters deployed behaviour.

## Missing-value behaviour

Config is read **at import time** in the class body, with no validation. A missing variable is
usually a silent `None`, sometimes the literal string `"None"` embedded in a built path, and at two
sites a hard import-time `TypeError`.

Prefer explicit failure over a silent default for anything the app cannot run without:

```python
MY_SETTING = os.getenv("MY_SETTING")   # None if absent — fine only if genuinely optional
```

If it is required, validate at first use with a clear message rather than letting a `"None"` string
propagate into a container path.

## Naming

Names are already inconsistent by convention — `SHAREPOINT_ClientId` sits beside `AZURE_CLIENT_ID`.
**Match the neighbouring names in the same block** rather than normalising the file.

## Secrets

If the value is a credential, it holds a **Key Vault secret name**, not the secret — that is the
existing pattern for `DB_CONNECTION`, `SHAREPOINT_*`, and `AUTH_*`. Retrieve it through the existing
`SecretClient` helper.

Never add a plaintext-credential fallback. Never open or edit `local.settings.json` — it is tracked
in git and appears to hold live values.

## After

- Name the new setting in the PR description so it can be added to each deployed environment. It
  will not exist there until someone does.
- If it changes behaviour described in a doc, update that doc and re-pin `.docmap.json`.
