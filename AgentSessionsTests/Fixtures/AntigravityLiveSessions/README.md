# Antigravity live-session fixtures

These JSONL records are synthetic. Place the CLI and desktop examples under separate brain roots as `<id>/.system_generated/logs/transcript.jsonl` when testing ownership. The partial tail deliberately has no terminating newline. For timestamp checks, use an observation time of December 2, 2026 at 20:02 UTC.

## Phase 0 observations

On December 2, 2026, a disposable `agy` 1.5.22 print turn returned success and wrote one CLI transcript with one user input and one planner response. The planner row had all three token counters and a `created_at` within the command span, with no explicit start or completion fields.

An idle TTY resume held the exact conversation database and zero JSONL handles. Across 57 later polls it still held the exact database and no JSONL handle. The attempted TTY input produced no new planner row, so those polls do not establish CLI file ownership during a turn.

A project-free test conversation in Antigravity desktop 2.34.0 completed two synthetic turns. During the second turn, the desktop language server held its exact conversation database in all 16 samples and its JSONL transcript in none. This is evidence for a future database-handle identity experiment. It does not establish ownership across several simultaneous desktop conversations or completion semantics for `created_at`.

The five newest local CLI transcripts contained 16 planner rows and the five newest desktop transcripts contained 180. All had the three counters and `created_at`. None had explicit start or completion fields. The mixed-counter fixture covers input excluded by this small sample.

## Follow-up evidence

A CLI stream-JSON probe measured the user and planner rows at the same `created_at` value, 2.585 seconds after launch. The planner row first became visible at 6.849 seconds, alongside the final stream result. That timestamp cannot represent the observed completion boundary. The bounded tail reader preserves it as `observedAt` and leaves `completedAt` unset.

A fresh headless print and an explicit `--conversation <id> --print` resume both reported no controlling terminal and exited successfully. The resumed print returned the same ID and increased the planner row count from one to two. Both processes had conversation database handles during sampling. Neither exposed a transcript handle. Exact launch arguments can identify a resumed print. Fresh prints without exact transcript evidence remain unbound.

The desktop backend held 71 conversation databases open before a new project-free turn. It held 72 while the new conversation had one input and zero planner rows, and still held 72 in the first sample after the planner row appeared. The new conversation's exact database was open in those samples and its transcript was never open. A later idle check found 71 handles and neither disposable conversation's database. A shared backend's open database set alone cannot identify active turns.

On December 3, 2026, the CLI 1.5.23 timing probe repeated the same result with Gemini 4 Hydrogen Low. The input and planner records shared a timestamp 2.824 seconds after launch. The planner record and stream result first appeared at 4.962 seconds. The planner record supplied no completion time or duration.

## Quota calibration check

On December 3, 2026, three idle `agy usage --json` samples agreed in all four buckets. One project-free Gemini 4 Neon Medium turn then recorded 14,031 input tokens, zero cache-read tokens, and 69 output tokens. The first post-turn reading reported increases of 0.06566644 percentage points in Gemini Weekly and 0.26265979 points in Gemini 5h. Subsequent readings returned to the exact idle fractions with the same reset timestamps. No other local Antigravity transcript changed during the idle and turn samples. Activity on other devices was unverified.

The observed balances did not supply a positive debit. The experiment stopped before the holdout turn. `agy usage --json` exposed bucket IDs, balance fractions, and resets, with no account identifier or debit joined to a conversation. The experiment supplies no calibration factor for either window.

A follow-up idle control with `agy` 1.5.23 took eight direct JSON readings over 15 minutes, at 0, 15, 45, 90, 180, 300, 600, and 900 seconds. Gemini Weekly alternated between 98.55185151% and 98.48618507%. Gemini 5h alternated in step between 98.34354520% and 98.08088541%. These were the exact two pairs seen in the earlier turn experiment. All four reset timestamps and both Claude/GPT balances stayed fixed. The control sent no model prompt and observed zero changes in local CLI or desktop transcripts. Activity on other devices was unverified. The unstable baseline stopped the matched Gemini turn. These readings cannot establish a per-session Gemini debit or qualify a quota conversion for either window.

## CLI account and conversation scope

After the idle control, a disposable TTY resume used the [CLI status hook](https://antigravity.google/docs/cli/statusline/#available-json-fields) through a per-launch `--settings` file with `stack_with_default` enabled. It submitted `/usage` and no model prompt. Global CLI settings and the existing conversation transcript were byte-for-byte unchanged in the verified run.

Eight of nine hook payloads carried the exact resumed conversation ID and the same signed-in account. The first payload arrived before the account and resumed ID were available. Five of the eight scoped payloads also carried the selected Gemini model and all four bucket balances and resets, including four before `/usage` and one afterward. The bucket values were identical in all five. The probe retained only a salted local account identifier. The reported `transcript_path` did not resolve to the existing CLI transcript, and none of the payloads supplied a cost object, a balance observation timestamp, or a per-conversation quota debit. The hook establishes CLI account scope by conversation ID. It leaves transcript-path validation, balance freshness, and desktop ownership unresolved.

## Alternate balance source and direct debit

On December 3, 2026, Antigravity desktop 2.37.0 Settings → Models initially rendered all four account balances as 100%. After **Refresh quota and credits data**, it showed 98% Gemini Weekly, 98% Gemini 5h, 99% Claude/GPT Weekly, and 97% Claude/GPT 5h. These matched a nearby direct `agy usage --json` read after rounding, and the desktop countdowns agreed with the CLI reset times at the precision shown in Settings. A one-time salted comparison matched the account shown in Settings to the signed-in account in the CLI status payload. No email address was stored by the probe. The desktop panel shows whole percentages, too coarse to distinguish the quota changes in the Gemini pilot reliably.

A structural scan of 777 rows across ten desktop transcripts and 143 rows across twenty CLI transcripts found model and token fields and no structured quota-debit field. The two disposable conversation database schemas contained no explicit quota column. This did not decode their opaque metadata blobs. The public [headless output](https://antigravity.google/docs/cli/headless/), [status hook](https://antigravity.google/docs/cli/statusline/#available-json-fields), and [lifecycle hooks](https://antigravity.google/docs/hooks#postinvocation) provide tokens, list-price estimates, account quota snapshots, or turn identity. [Google One credit history](https://support.google.com/googleone/answer/16287445) tracks overage credits separately from the included 5h and Weekly balances.

The [interactive `/usage` command](https://antigravity.google/docs/cli/commands/usage) explicitly requests a backend refresh. Six disposable TTY resumes submitted `/usage` at 0, 15, 45, 90, 180, and 300 seconds. In every run the usage panel rendered and the status hook emitted all four balances for the same verified account after command submission. The first five samples agreed. At five minutes, Gemini Weekly rose from 98.486185% to 98.551850% and 5h rose from 98.080885% to 98.343545%, reproducing the two balance pairs from the standalone JSON probe at hook precision. All reset timestamps and both Claude/GPT balances were unchanged. No model turn ran and no local transcript changed. The control ended at the first balance change and skipped the matched turn. Explicit refresh still failed the Gemini attribution check. The control did not test Claude/GPT attribution during a turn.

## Claude/GPT pool turn

The Claude/GPT balances agreed across both idle controls and an immediate pre-turn refresh. One isolated `claude-sonnet-5-5-low` turn returned the expected short reply and wrote a single planner response with 24,004 input tokens, 8,689 cache-read tokens, and 17 output tokens. Across six explicit CLI refreshes at 0, 15, 45, 90, 180, and 300 seconds after the turn, the Claude/GPT Weekly balance was 1.099580 percentage points below baseline and 5h was 2.199161 points below baseline. Both resets stayed fixed. No other local transcript changed. Gemini balances held steady in the first five samples and rose by the same idle-control amounts in the sixth. Refreshed desktop Settings also showed the Claude/GPT Weekly balance moving from 99% to 97% and 5h from 97% to 95% at display precision.

The bundled pricing snapshot has a `claude-sonnet-5-5` price. The recorded `claude-sonnet-5-5-low` effort slug needs an exact price alias for the existing estimator.

### Different input size and held-out turn

Two additional isolated turns on December 3 used the same account, `claude-sonnet-5-5-low`, and both original reset windows. Each turn had its own conversation and two matching pre-turn refreshes. After each turn, CLI refreshes at 0, 15, 45, 90, and 180 seconds all showed the same debit. No other local transcript or bucket reset changed during the measurements. Gemini balances were steady during both follow-ups.

| Turn | Input tokens | API-equivalent weight | Weekly drop (points) | 5h drop (points) |
| --- | ---: | ---: | ---: | ---: |
| Pilot | 24,004 | $0.0490469 | 1.099580 | 2.199161 |
| Smaller input | 14,625 | $0.0302889 | 0.724344 | 1.448705 |
| Held out | 18,166 | $0.0373709 | 0.865976 | 1.731950 |

All three planner records had 8,689 cache-read tokens and 17 output tokens. Pricing used the bundled Sonnet 5.5 input, cache-read, and output rates. The first two turns yielded 22.989924 Weekly points and 45.980075 5h points per API-equivalent dollar, calculated as total observed drop divided by total priced usage for each window. These factors were fixed before the held-out turn ran. They predicted drops of 0.859154 Weekly points and 1.718317 5h points for the held-out turn, 0.79% below the observed drops in both windows.

The validation covers different amounts of fresh input with fixed cache-read and output counts for one CLI model and one account. Cache-heavy and output-heavy turns, desktop attribution, other models, and other plans remain unverified.

### Gemini pool spot-check

A normal Antigravity CLI 1.5.23 launch using Gemini 4 Neon Medium submitted one isolated turn. Two idle account reads agreed before it started. The planner reported 7,398 input tokens, 11,974 cache-read tokens, and 79 output tokens. The reference API-equivalent weight was $0.0251751. Four account reads over 90 seconds reported drops of 0.020981 Weekly points and 0.083917 5h points. Neither reset changed, the Claude/GPT buckets stayed fixed, and no other local transcript changed. This provides a provisional Gemini reference of 0.833396 Weekly and 3.333348 5h points per API-equivalent dollar. Earlier Gemini controls showed larger idle swings, so the single turn supports a reference estimate only. A replay of the actual CLI transcript through the built production reader and sampler reproduced both drops with the bundled reference.

Quota Meter loads both pool references from the bundled or refreshed pricing manifest and applies them to ordinary CLI transcripts. Models with published prices use their own token weights. Unpriced models inherit a reference price for quota estimates. Status hooks are reserved for internal measurements.

To revise a reference, record the observed bucket drops and the API-equivalent weights used for the probe. Update the optional `antigravityQuota` section in `docs/prices-v2.json` and the bundled price table at the same higher manifest sequence. The lookup uses a model override, then its pool reference, then the shared fallback. The pricing parity test checks both copies.

If a later update contains only model prices, the app keeps the last valid quota references, including any fallback price rows missing from the update. Those rows are used for quota estimation only. Each Antigravity session still has one Runway row. When the recorded model changes pools, the row follows it and all lenses use that pool’s recent turns.
