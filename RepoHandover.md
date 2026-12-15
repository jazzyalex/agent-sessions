## 2026-12-15 · Full agent session format update
status: done

The sweep updated Antigravity from 1.5.28 to 1.5.31, Claude Code from 2.1.346 to 2.1.347, Copilot from 1.0.125 to 1.0.127, Hermes from 1.0.0 to 1.0.4, Kimi from 2.10.0 to 2.10.1, and OpenClaw from 2026.12.11 to 2026.12.12. The Hermes updater reported an error after reaching the new version. The exact `v1.0.4` tag and native tool session confirmed the installation. Update report `scripts/probe_scan_output/agent_watch/20261215-182822-195819Z-p4398/report.json`

The final weekly scan confirms fresh stable tool sessions for Codex, Claude Code, Antigravity, Copilot, OpenCode, Hermes, Pi, Kimi, Grok Build, and Cline. The installed DeepSeek Harness 0.3.0-rc.2 prerelease also passed. Grok's native turn cleared the preflight auth concern. All nine configured live probes passed, and the weekly LaunchAgent was refreshed and verified for Mondays at 09:00 local. Final weekly report `scripts/probe_scan_output/agent_watch/20261215-184515-562614Z-p21830/report.json`

OpenClaw rejects the retired `agents.defaults.compaction` setting. A private configuration copy validated without it. The CLI then required a schema 45 → 47 migration and asked for active agents to stop. The original config checksum matched after the probe, and the probe's descendants exited. Legacy Cursor remains unavailable, with retained transcript discovery passing. Qwen lacks a working local provider. Devin 3000.17.16 and fx 0.0.20 await steward verification. OpenClaw local probe `scripts/probe_scan_output/agent_watch/20261215-183355-818447Z-p8753-prebump/report.json` · Private-config retry `scripts/probe_scan_output/agent_watch/20261215-183532-329655Z-p10237-prebump/report.json`

GPT-6.3 Astra now prices at the published rates in the bundled table and both served manifests. The final weekly report lists Antigravity `MODEL_PLACEHOLDER_M533`, OpenCode `big-pickle`, and direct DeepSeek `deepseek-flash` as unpriced. Upstage's post-promotion documentation also conflicts. Redacted fixtures cover the additive session fields. The support records name audited baseline `f02fa44a`. [OpenAI pricing](https://developers.openai.com/api/docs/models/gpt-6.3-astra) · [Pricing backlog](docs/backlog.md#recent-model-prices-still-missing-a-reliable-historical-rate) · [Matrix](docs/agent-support/agent-support-matrix.yml) · [Ledger](docs/agent-support/agent-support-ledger.yml) · [Format log](docs/agent-json-tracking.md) · [Finding tracker](docs/agent-support/agent-format-tracker.jsonl)

The initial production replay parsed 70 retained sessions, and the focused production replay parsed 35 sessions covering selected native turns and drift-bearing samples. Both had zero parse failures and zero empty transcripts. Python reported 666 passed and five subtests passed. The first full XCTest run caught inconsistent IDs in the synthetic DeepSeek fixture. With the header and delivery marker aligned, the full rerun recorded 4,864 passed, 11 skipped, and zero failures. The two renamed XCTest methods retained their existing cases and added coverage. The rerun is six passed tests above the release baseline of 4,858. Focused replay counts `scripts/probe_scan_output/replay/20261215-focused-counts.json` · Full XCTest result `.deriveddata-tests/Logs/Test/Run-AgentSessions-2026.12.15_10-47-38--0800.xcresult`

Report paths under `scripts/probe_scan_output` and `.deriveddata-tests` refer to local artifacts.

Suggested commit groups

- Fixture and monitor coverage in `scripts/verify_dsh_fixture_manifest.py`, the five updated fixtures under `Resources/Fixtures/stage0/agents`, the DeepSeek Harness fixture and manifest under `AgentSessionsTests/Resources`, and the two fixture parity tests.
- Pricing in `AgentSessions/CodexStatus/RunwayPriceTable.swift`, `docs/prices.json`, `docs/prices-v2.json`, `AgentSessionsTests/PriceManifestV2Tests.swift`, and the changelog and December summary.
- Verification records in `docs/agent-support/{agent-support-matrix.yml,agent-support-ledger.yml,agent-format-tracker.jsonl}`, `docs/agent-json-tracking.md`, `docs/backlog.md`, and `RepoHandover.md`.

## 2026-12-15 10:15 · Agent session format check · weekly scan and replay complete
status: done

**Scope:** Audited clean `main` at `f02fa44a` with preflight, the weekly scan, and production replay of retained sessions. Automatic approval review blocked the CLI update command because it changes installed software. The stable update and fresh native tool-session checks require explicit owner authorization. This check establishes no new verified version ceilings.

**Evidence:** Final weekly report `scripts/probe_scan_output/agent_watch/20261215-181227-645082Z-p92956/report.json` resolved upstream versions for all 16 configured agents. All nine configured probes passed on the retry, including Codex status, Claude status and usage, and Grok's update check. Discovery passed 15 contracts, with fx missing its steward-owned local store. Preflight `scripts/probe_scan_output/agent_watch/20261215-180935-700715Z-p90583/report.json` flagged an expired Grok credential while the CLI auth-status check passed. A native turn would settle whether sign-in is needed.

| Agent | Tier | Installed → upstream | Evidence still needed |
|---|---|---|---|
| Codex | Maintained | 0.177.4 → 0.177.4 | Stable native tool turn. The weekly schema diff came from an alpha writer. |
| Claude Code | Maintained | 2.1.346 → 2.1.347 | Native tool turn on 2.1.347 and targeted replay of the prior 2.1.346 fields. |
| Antigravity | Best-effort | 1.5.28 → 1.5.31 | Native tool turn on 1.5.31. |
| Cline | Best-effort | 3.0.76 → 3.0.76 | Native tool turn. The report carries prior auth-failure evidence. |
| Copilot | Best-effort | 1.0.125 → 1.0.127 | Current native sample to replace stale evidence. |
| Cursor | Best-effort | Unresolved → 2026.12.14 | Retained discovery passed. Latest support needs a native legacy Cursor sample. |
| DeepSeek Harness | Best-effort | 0.3.0-rc.2 → 0.3.0-rc.2 | Native evidence on the installed prerelease. The fixture manifest passed. |
| Grok Build | Best-effort | 2.0.21 → 2.0.21 | Native tool turn to resolve stale evidence and the preflight auth warning. |
| Hermes | Best-effort | 1.0.0 → 1.0.4 | Native tool turn on 1.0.4. |
| Kimi | Best-effort | 2.10.0 → 2.10.1 | Current native sample to replace stale evidence. |
| OpenClaw | Best-effort | 2026.12.11 → 2026.12.12 | Native tool turn through the local CLI. |
| OpenCode | Best-effort | 2.5.1 → 2.5.1 | The weekly schema sample was written by 2.4.1. Repeat a native tool turn on 2.5.1 for this sweep. |
| Pi | Best-effort | 1.10.0 → 1.10.0 | Current native sample to replace stale evidence. |
| Qwen | Best-effort, maintainer-owned | 0.30.0 → 0.30.2 | A working provider and native evidence. The retained ceiling is 0.14.3. |
| Devin | Steward-verified | Absent → 3000.17.16 | Steward verification beyond 3000.6.7. |
| fx | Steward-verified | Absent → 0.0.20 | Steward verification beyond 0.0.7. |

**Schema:** Five Codex samples totaling 3,133 records reported writer `0.178.0-alpha.5`. Watch the `persistent_mode.instructions` field and the `persistent_turn_budget` object with `deadline` and `instructions`. The purpose of `response_item.metadata.delivered_assistant_message` also needs confirmation. The December 14 report `scripts/probe_scan_output/agent_watch/20261214-170003-723807Z-p13181/report.json` saw Claude `critical_system_reminder`, `bashEditDiff`, and `textAuthors` in a mixed 2.1.345/2.1.346 sample. Today's Claude union contained only 2.1.345 writer evidence. Review those earlier shapes before claiming coverage for newer builds.

**Pricing:** `gpt-6.3-astra` appeared in Codex usage and lacks a table entry. OpenAI lists $8 input, $0.40 cached input, and $40 output per million tokens for Standard. The official model page also lists Fast and long-context rates. Antigravity's `MODEL_PLACEHOLDER_M533` overrode a Gemini 4 Neon Medium selection in a sampled response and needs attribution evidence before a general mapping. Existing gaps for OpenCode `big-pickle` and DeepSeek `deepseek-flash` are recorded in the backlog. Pricing verification was partial. [OpenAI GPT-6.3 Astra](https://developers.openai.com/api/docs/models/gpt-6.3-astra) · [Pricing backlog](docs/backlog.md#recent-model-prices-still-missing-a-reliable-historical-rate)

**Tests:** Python scripts reported 666 passed and five subtests passed. Targeted XCTest reported five passed, zero failed, and zero skipped in `.deriveddata-tests/Logs/Test/Run-AgentSessions-2026.12.15_10-11-46--0800.xcresult`. Production replay `scripts/probe_scan_output/replay/counts.json` parsed 70 sessions with zero parser failures or empty transcripts. Recorded usage was complete for Codex 20/20, Claude 20/20, Copilot 5/5, Kimi 3/5, and OpenCode 6/20. The replay classified the other Kimi and OpenCode sessions as no emitted usage or no usable usage. The OpenCode histogram included provider-limit, auth, and abort records. The replay covered these five sources.

## 2026-11-23 11:56 · Agent Sessions 7.0 · deployed and verified
status: done

**Release:** Agent Sessions 7.0 (build 92) is public. The release tag `v7.0` names `fe7037969fe23d7978f64b75bab1916726a9d9b1`; the canonical pipeline then committed and pushed the signed Sparkle feed as `e7072c5b` on `main`. GitHub release: `https://github.com/jazzyalex/agent-sessions/releases/tag/v7.0`. DMG: `AgentSessions-7.0.dmg`, 35,013,910 bytes, SHA-256 `00828a858d59a6a161e4c276d4ef440b2e9278b6a01c9956f12a7fe915ffcb85`.

**Verification:** Final exact-commit release QA ran on `fe703796`: `.deriveddata-tests/Logs/Test/Run-AgentSessions-2026.11.23_11-38-10--0800.xcresult` reports 4,780 passed, 10 skipped, zero failed; all 646 Python release/script tests passed. Localization extraction and catalogs passed with 1,761 app keys, six Info.plist keys, and 492 stringsdata files. The standalone pre-bump candidate survived 12 foreground/background switches; it had no open window at screenshot time, so the black screenshot is not visual UI evidence. Existing compiler warnings remain.

**Signing and publication:** Apple accepted and stapled both app and DMG notarizations. Developer ID signature, DMG integrity, stapled-ticket smoke, app version, Sparkle EdDSA signature, appcast enclosure, GitHub assets, README/site links, remote/local tag, and Homebrew cask 7.0 all passed. `tools/release/deploy verify 7.0` completed with zero errors and zero warnings. `spctl` reported `Insufficient Context` for the DMG container after successful notarization/stapling; the mounted app passed signature/ticket smoke and the independent deployment verifier passed.

**Price checkpoint:** The released build bundles sequence `2026111702` and canonical fingerprint `2f6ab7c7c5f6f681f6521943a2c58a569552ef4b752461451bde340ea759d9ba`. `docs/prices-v2.released.json` already contains those exact values, so no post-release price commit is required.

**Recovery and follow-up:** The pre-release tracked-change patch remains `/private/tmp/Codex-History-v7-prep-20261122-2220.patch` with SHA-256 `01f7d6298577734f8cd4ec45dd1c4c186ddc4800aa86afdbb17ffb9bb598e367`; committed history and the public tag provide the release recovery point. Remaining work is operational only: test an upgrade from 6.6 through Sparkle or Homebrew on a clean user installation and monitor release issues/downloads. Performance P2/P3 items remain in `docs/backlog.md`; the accepted Release evidence is materially improved but not stall-free, including the previously measured 338.57 ms SwiftUI/AppKit layout stall.

## 2026-11-22 21:41 · v7-release-preparation · reviewed, tested, and backed up locally
status: in-progress

**State:** Release preparation is uncommitted on `refactor/search-responsiveness` at `be541ac5d73b2ab95b7f01b239401807c6716216`. The worktree contains 31 modified tracked files and no untracked files. Product metadata is still 6.6 build 91; no version bump, commit, push, tag, notarization, appcast change, Homebrew update, release, or publication was performed.

**Release story:** The 7.0 copy now presents three consistent highlights across What's New, README, the public site, CHANGELOG, and the November summary: verified local-history search with explicit coverage, Economics comparisons, and smoother large transcripts. The committed localization catalog and validator baseline contain 1,761 app keys plus six Info.plist keys.

**Gemini review disposition:** Six findings were source-confirmed and fixed. App deactivation now cancels only an active search, so completed results keep their status; clear synchronously removes results, verification keys, snippets, and counts before an immediate deactivation can supersede it. A legacy Claude tmux hard probe invalidates any prior Web calibration owner before publishing CLI usage. A row toggle materializes Collapse All or Expand All from the full in-scope hierarchy graph before changing one parent, preserving visible, nested, and offscreen parents. Blame syntax accepts LF and CRLF as contiguous, excludes line endings from source text, and advances UTF-16 offsets incrementally. Reused tool cells clear prior syntax snippets, and zero timed Economics activity reads `0m` rather than `<1m`. The proposed `@FocusedObject`-on-`App` P1 was not source-confirmed; current SDK support plus the stable focus binding leave runtime menu availability and window targeting as a manual smoke item. Deep-search batching and bounded shared-store OpenCode legacy lookup/marker parity remain in `docs/backlog.md`.

**Review:** The final Sol 6.2 High integral review and post-fix follow-up returned SHIP with no P0/P1. The reviewer found the nested folding-cache gap and asynchronous clear/deactivation race; both were fixed and rereviewed to SHIP. The remaining verified issues are P2/P3 follow-ups in `docs/backlog.md`, including cold Economics aggregation on the main actor, deep-search publication/temp-table batching, shared legacy OpenCode lookup, UTF-16 ownership, active-search visibility preference changes, and the inactive large-output search preference.

**Verified:** The authoritative stable suite is `.deriveddata-tests/Logs/Test/Run-AgentSessions-2026.11.22_22-11-17--0800.xcresult`: 4,790 total, 4,780 passed, 10 skipped, zero failed/expected failures. The previous passed baseline was 4,776; the exact +4 passed-test delta adds two folding regressions, blame LF/CRLF, and Economics duration coverage with no test removals, and `tools/release/test-count-baseline.txt` is 4,780. The final hierarchy/search set passed 21/21; the four original affected suites passed 135 with one existing skip and zero failures. Earlier SearchSourceScanner coverage passed 14/14, and the combined SearchCoordinator/Claude ownership set passed 29/29. Python release/script tests passed 646 plus five subtests; localization unit tests passed 27. The pinned Xcode 26.3 CI-parity no-signing Debug clean build passed after every final fix. Committed and extraction-aware localization validation passed 1,761 app keys, six Info.plist keys, and 492 stringsdata files. Deploy-doc drift, docs-publication, and `git diff --check` pass. Existing compiler warnings remain.

**Performance limit:** The accepted optimized Release evidence remains materially improved but not stall-free, including the measured 338.57 ms SwiftUI/AppKit layout stall. No new Release Instruments replay was run after the current uncommitted search and quota-ownership fixes. Cold Economics aggregation remains a verified P2 performance risk until measured and moved/coalesced off the main actor.

**Release limit:** This is a prepared code candidate, not a deployable QA-stamped release. The canonical release tool requires a clean `main` checkout synchronized with `origin/main`, then `tools/release/deploy qa --version 7.0`, `tools/release/deploy bump major`, a separately authorized push, exact-commit QA, release-notes approval, and the signed/notarized release flow. Manual major-release smoke remains required: core windows and menu targeting, search complete/deactivate/clear, Return verification and filters, Collapse/Expand transitions, Economics cold/warm views, onboarding, light/dark/system appearance, window switching, and a 3–5 minute idle CPU check.

**Recovery:** A final binary patch for every tracked uncommitted change is stored in `/private/tmp` and is verified with `git apply --check --reverse` against this worktree; its exact timestamped path and SHA-256 are reported in the session handoff. Earlier complete-history bundles for `be541ac5` remain valid for committed-state recovery.

**Next:** Commit the reviewed preparation on the existing branch only with owner authorization, fast-forward local `main` to that exact commit if needed, fetch and reconcile remote state, run the manual smoke list, then run the official clean-main 7.0 QA/bump/push/QA/release sequence. Do not use the current dirty branch to write a QA stamp or deploy.

## 2026-11-22 19:36 · search-responsiveness-main-promotion · validated candidate fast-forwarded to local main
status: done

**State:** The clean local `main` worktree at `/Users/alexm/.codex/worktrees/quota-live-price-refresh/Codex-History` was fast-forwarded from `9f50d1cb` to `be541ac5d73b2ab95b7f01b239401807c6716216`. Local `main` and `refactor/search-responsiveness` now name the same validated commit. No rebase, force update, push, release or publication was performed.

**Verified:** `git merge --ff-only refactor/search-responsiveness` completed without conflicts. The `main` worktree is clean, `git diff --check` passes, and a clean arm64 no-signing Debug build succeeded from `main` with Xcode 26.3. Existing compiler warnings remain. The earlier authoritative suite on this exact commit remains 4,777 total, 4,767 passed, 10 skipped and zero failures.

**Recovery:** Complete-history post-promotion bundle `/private/tmp/Codex-History-premerge-20261122.vgQrmB/post-main-be541ac5.bundle` passed `git bundle verify`; SHA-256 is `8517104166f3538158372f4742798f83b2011157c4310f410650ff743707dc47`. It records both local `main` and `refactor/search-responsiveness` at `be541ac5`; all earlier recovery bundles remain available.

**Remote state:** Cached `origin/main` remains `3dfa0405`; local `main` is 24 commits ahead and zero behind that cached ref. No fetch was performed, so re-check the remote immediately before any push.

**Next:** Push, release and deployment remain separate explicit actions. Before a push, fetch and confirm the remote has not advanced, then run the repository's pre-push/release gate against the exact `main` commit.

## 2026-11-22 16:47 · search-responsiveness-main-integration-preflight · local main merged; validated and reviewed
status: done

**State:** Local `main` at `9f50d1cb` was merged into `refactor/search-responsiveness`; the validated candidate is `be541ac5d73b2ab95b7f01b239401807c6716216`. Merge commit: `60272d06`. Integration fixes: `19366f5c`, `e0b04953`, `0cf37057`. Remaining verified cleanup was recorded in `docs/backlog.md` by `be541ac5`. Nothing was pushed, released or published.

**Verified:** The final stable XCTest bundle is `.deriveddata-tests/Logs/Test/Run-AgentSessions-2026.11.22_16-38-43--0800.xcresult`: 4,777 total, 4,767 passed, 10 skipped, zero failed/expected failures. The focused integration set passed 170/170. Python release/script tests passed 646; localization tests passed 27; catalog checks passed 1,754 app keys plus 6 InfoPlist keys; docs/deploy guards and `git diff --check` passed. A clean no-signing Debug build passed with Xcode 26.3; existing warnings remain.

**Review:** The final Sol 6.2 High combined-tree review returned SHIP with no P0/P1. It verified the database transaction boundary, search retry dispatch, price-revision publication guards, Claude quota process ownership and credential-lease invalidation against the final code and XCResult.

**Recovery:** Complete-history bundle `/private/tmp/Codex-History-premerge-20261122.vgQrmB/final-be541ac5.bundle` has SHA-256 `a648db12e61593b759b7779481ef17ee9eebba805bc977185509e56fa794e96c` and passed `git bundle verify`. Restore checkout `/private/tmp/Codex-History-restore-be541ac5` is clean on `refactor/search-responsiveness` at the exact candidate commit. Earlier pre-merge, post-merge and post-fix bundles remain in the same backup directory.

**Deferred:** `docs/backlog.md` holds the verified P2/P3 follow-ups: source-qualified raw-ID collision handling, earlier transcript append rewrites, warm OpenCode Economics revision validation on the main actor, stable unsupported search-ingest retries, and clearing already-displayed Economics quota immediately when its owner is revoked.

**Limit:** The previously accepted optimized Release scroll result remains the performance evidence: materially improved but not stall-free, including the measured 338.57 ms SwiftUI/AppKit layout stall. The post-merge ownership fixes were covered by tests and Debug build, but no new Instruments Release replay was run. Pre-push/release QA remains a separate authorized step.

**Next:** Review the uncommitted handover entry, then fast-forward or merge this validated branch into the chosen `main` worktree only under explicit branch/worktree authorization. Re-run the cheap build/status gates there before any separately authorized push or release.

## 2026-11-22 · search-responsiveness-main-integration-preflight · plan reviewed; merge pending
status: superseded-by:2026-11-22 16:47

**State:** No merge, commit, checkout, stash, fetch, push or branch/worktree change was performed. The current checkout remains `refactor/search-responsiveness` at `f5531f3c`. Its worktree had 121 modified tracked paths and 33 untracked paths before this handover entry. The separate `main` worktree at `/Users/alexm/.codex/worktrees/quota-live-price-refresh/Codex-History` was verified clean at `9f50d1cb` (`fix(analytics): clarify quota attribution`), seven commits ahead of the cached `origin/main` at `3dfa0405`. The feature branch is 20 commits behind local `main` and nine ahead; merge base `042d2aef`.

**Verified:**
- `origin/main..main` contains four live-pricing/quota commits (`de3c807e`, `17674129`, `db91a3bd`, `88f61201`) and three Economics commits (`544a0743`, `e1fe4e2d`, `9f50d1cb`). Economics UI/model correctness is main-owned and out of this branch review. Its shared seams remain integration scope: project membership, quota calibration, DB schema, search ingest, unified indexing, telemetry persistence/repricing, localization, docs and validators.
- The dirty tracked tree intersects 26 of the 72 paths changed from merge base to `main`; 22 dirty paths overlap the seven local-main commits. No untracked path collides with a path already present on `main`. This is path overlap, not a promise that the eventual committed merge has the same conflicts.
- The committed-ref merge simulation has actual conflict markers in `AgentSessionsTests/CodexUsageParserTests.swift`, `AgentSessionsTests/PriceManifestV2Tests.swift`, `docs/CHANGELOG.md` and `docs/summaries/2026-11.md`. `RunwayPriceTable.swift` changes on both sides but has no committed-ref marker.
- Prepared resolution evidence: the working `PriceManifestV2Tests.swift` is byte-identical to `main` and has the same 39 test declarations. `RunwayPriceTable.swift` matches `main` except for a temporary compatibility signature accepting ignored `now:` because branch callers still pass a `Date`. The focused manifest suite passed 39/39 on 2026-11-20: `.deriveddata-tests/Logs/Test/Run-AgentSessions-2026.11.20_14-16-06--0800.xcresult`. This is narrow pre-integration evidence, not a current full-suite result.
- `CodexUsageParserTests.swift` has 191 declarations versus 193 on `main`. Missing main tests: `testFailureGraceUsesPerWindowQuotaObservationsInsteadOfJSONLActivity` and `testUsageLimitAlertEvaluatorDoesNotUseNewerSessionTimeForOldWeeklyQuota`. Main also changes fixture timestamps, per-window assertions and `priceTable:` calls to immutable `prices:` snapshots. Other main-only seam tests exist in WeeklyQuota Bootstrap/Calibration, SessionTelemetryEngine and SearchIngest.
- All 20 untracked Swift sources/tests have references in `project.pbxproj`. The full project merge must also retain main's Economics files, Claude VS Code launcher/test, Macterm/TerminalKind coverage and build 91 metadata until the release workflow changes it.
- Localization requires a semantic merge: working catalog 1,703 keys, main 1,715, with 43 working-only and 55 main-only keys. Do not take either file wholesale. Build extraction and the validator must establish the merged key set, count and hash.
- The 33 untracked paths are not one shipping unit. They include 20 Swift sources/tests, a `published: false` blog draft, public-site assets and Economics mockups, internal review documents and plans. Pages configuration and `check_docs_publish.py` do not exclude or fully audit every HTML, asset or review path. Every path/hunk needs an explicit disposition: integrate, separately owned or local-only. Test the tracked committed candidate so untracked files cannot mask omissions.

**Sol 6.2 High plan review:** NO-GO on the first draft, no P0. The merge direction is sound after three P1 gaps are closed: ownership-safe recovery/checkpointing; live pricing resolved as one immutable snapshot/provider-revision contract across Runway, weekly calibration, bootstrap/ledger, callers and tests; and durable Economics-index seam validation across DB migration, parser-version invalidation, provider overlap, cancellation and transaction failure. The feature parser version is 16 while main's indexed Economics evidence is version 15, so warm v15 rows must be rejected/rebuilt safely rather than silently trusted.

**Decisions:**
- Merge the pinned local `main` into a clean, checkpointed `refactor/search-responsiveness` branch first. Do not merge the dirty feature tree directly into `main`. If `main` moves from `9f50d1cb`, repeat the overlap and conflict analysis.
- Treat Economics implementation as opaque main-owned work, but review and test its interaction with branch-owned indexing, telemetry, scrolling and persistence. Preserve the post-search-ingest failure boundary: telemetry failure must not roll back a valid search row. Verify same-DB cross-source overlap rather than relying only on the main callback-recording test.
- Resolve live pricing end to end: capture one immutable price snapshot, bind weekly calibration and provider revision to it, preserve request time and quota observation cutoffs, retain branch scheduling/parser work, convert remaining callers to the snapshot API, then remove the temporary ignored-`now:` compatibility parameter if unused.
- Changelog resolution takes main's 6.6 section verbatim and retains main's Economics/live-price Unreleased entries plus genuine 6.7 feature notes. Deduplicate only released pricing text; keep the distinct Antigravity response-model and Kimi incomplete-cache changes. The November summary keeps both current 6.7 history and main's dated entries.
- No push or publication without explicit authorization. Official `tools/release/deploy qa` fetches and requires clean `main == origin/main`; run equivalent component gates locally before any push, then run official QA only after authorized synchronization.

**Corrected merge plan:**
1. Freeze concurrent writers. Record exact refs, staged state, per-path/hunk ownership disposition, hashes and a verified recoverable copy before changing Git state. Do not use a stash as the only recovery point.
2. With explicit commit authorization, create reviewed logical feature commits on the existing branch. Confirm the tracked-only candidate contains every intended Swift source, test, project reference, document and asset; keep unrelated/local-only material out.
3. Recompute conflicts from the checkpointed commits. Merge pinned `main` into the feature branch and inspect the combined tree against both parents, not only conflict hunks.
4. Resolve the pricing/quota snapshot contract, DB/economics persistence seams, search/indexing concurrency, Resume/Macterm/VS Code routing, project membership, localization and public docs. Add the complete union of main and feature tests; compare test identities, fixtures and assertions, not just totals.
5. Validate focused seams first, then the tracked candidate: `git diff --check`; docs/deploy guards; localization unit/committed/extraction checks; pinned-Xcode no-signing Debug build; full stable XCTest with authoritative xcresult totals and explained name/count changes; Python release/script tests. Exercise copied temporary DBs for a 6.6 upgrade and main Economics v15 to feature v16, including warm/rebuild/stale/missing/incomplete evidence, multi-source overlap, cancellation and failed telemetry writes. Do not use the live support DB for destructive migration fixtures.
6. Repeat both optimized Release performance conditions: settled idle/scroll replay and indexing/Economics activity overlap. Record peak/p95 CPU, total/main-thread CPU, samples at or above 160%, Hangs above 250 ms and the prior 338.57 ms layout stall. Smoke search, large cold open, focused reload, quota refresh, Resume routes and localization.
7. Run a final read-only combined-tree review. P0/P1 blocks; verified P2/P3 goes to `docs/backlog.md`. Record the validated commit and artifact hashes.
8. If the clean main worktree still equals `9f50d1cb`, fast-forward it only to the exact validated feature commit. Re-run cheap status/build/smoke checks on main. Push and official networked release QA remain separate user-authorized actions.

**Next:** Obtain explicit authorization for the recovery/checkpoint commits, then execute the plan above. The current state is prepared for planning only, not ready to merge.

## 2026-11-07 · transcript-message-readability · implementation and performance gate complete
status: in-progress

**State:** Implemented locally on the existing `main` checkout, uncommitted. No branches, worktrees, commits or pushes were created. The 6.4 message findings are addressed through a Session-only projection: raw event text/kinds, Terminal, raw search and titles retain their existing inputs. Final validation passed; owner gallery acceptance remains pending. Updated QA app: `.deriveddata-manual/Build/Products/Debug/AgentSessions.app` (standalone Debug build passed after the performance correction).

**Verified:**
- Final message corpus: 1,117 sessions, 25,493 rows, zero M1–M5 violations and zero coverage failures; 15 sources have local sessions, Devin/fx do not. Two Codex sessions hit the unchanged 20-second deadline before emission (1% selected loss, within the 5% gate), and two files exceeded the inherited 50 MB cap. This is not a zero-loss claim. Tool corpus: 1,119 sessions, 34,695 invocations, 38,550 actions, zero violations and no coverage loss. Exact reports and summary: `.superpowers/sdd/2026-11-07-transcript-message-readability/task-8-report.md` and its named artifacts.
- UI integration: 56 cell tests +11 review-card tests passed; the first gallery run brought that exact selected total to 68/68. After correcting only capture instrumentation and duplicate selection, final gallery passed 1/1. Gallery: `scripts/probe_scan_output/message_gallery/index.html`, `index.txt`, 72 PNGs and six contact sheets. All 23 original finding rows have captures. Two extra subcases (Cursor/Hermes adjacent duplicates) have explicit scoped no-local-data with parsed candidate identities. Context-off absence and Context-on expansion, actual x5 OpenCode duplicates, light/dark window appearances and visible target identities are recorded. No global appearance change. Agent visual checks passed; owner review remains pending.
- Release open time, pinned 6.4 `4d8e36b9` vs current: Codex 78,018,481 bytes, 674.375 -> 625.411 ms, ratio 0.927394; Claude 45,457,895 bytes, 620.683 -> 621.643 ms, ratio 1.001546. Both pass <=1.05. Each variant ran twice interleaved, five samples/source/run; these are means of run medians, with no discarded samples. Parsing stayed outside timing; coalescing caches reset per open; current full message-group construction and actual table apply/layout/display stayed inside. Both native arm64 Release variants used `ENABLE_TESTABILITY=YES SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG ONLY_ACTIVE_ARCH=YES`. Pre/post size, nanosecond mtime and SHA256 matched across every run. Evidence: `scripts/probe_scan_output/message_perf/20261107-223109-comparison.json` and corresponding command/sample/fingerprint/XCResult artifacts; exact source/binary hashes: `.superpowers/sdd/2026-11-07-transcript-message-readability/task-9-performance-final-manifest.json`.
- The first honest performance gate failed Codex at 1.13153. Exact-PID diagnostic profiles showed substantial legacy preamble scanning. Session snapshots now reuse cached semantic origins for user-preamble membership; explicit typed instructions keep their first-prompt position. The legacy helper is unchanged for raw/default snapshots, and skip-off stays empty. Genuine RED caught five assertions; focused derived-state/windowing GREEN passed 56/56, two tests added and none removed. Narrow independent review found no Important issues. Failed gate/profiles/RED/GREEN remain retained; see `task-9-perf-fix-report.md` in the execution workspace.
- Standalone native Debug build passed after the performance correction. Native Release app preparation and the subsequent optimized build-for-testing passed; all four final benchmark runs passed. Final full suite passed: 4,484 total, 4,475 passed, 9 skipped, zero failures/expected failures. Exact bundle: `.deriveddata-tests/Logs/Test/Run-AgentSessions-2026.11.07_22-32-52--0800.xcresult`; summary: `.superpowers/sdd/2026-11-07-transcript-message-readability/final-full-suite-summary.json`; log: `/tmp/message-readability-final-full-suite.log`. Against released 6.4: executions 4,355 ->4,484 (+129), passes 4,349 ->4,475 (+126), skips 6 ->9 (+3 new opt-in checks). Declaration inventory: 4,367 ->4,496, 129 added and zero removed (`whole-test-inventory-final.json` in the execution workspace). The other six skip reasons are not relabelled as opt-in. Localization validator: 1,640 app keys and 6 InfoPlist keys with zh-Hans coverage; Python tests 27 passed; diff check clean.

**Independent review (2026-11-08, Claude):** 5 Important findings fixed with 6 regression tests: Claude `origin.kind = coordinator` + `isMeta` was hidden as context (now a visible peer; a visible-event text rule may now correct a hidden-context label, never to `.typed`); Codex `generic.turn_aborted` hid the interruption notice; side chats and forks showed the person's first prompt as "Task from parent session" (now only `effectiveRelationshipKind == .subagent`); current Claude slash commands (`<command-message>` first) were hidden or raw; parent tasks started no turn (new `LogicalBlock.startsTurn` for timing, pairing and the first-prompt jump; You ▲▼ stays typed-only). The 6 minors are fixed too: explicit human Claude messages drop leading reminders, pastes show as a labelled block, `<cross-session-message>` is a peer card; Context summaries use short labels; the table keeps old rows on session switch; hidden rows no longer split tool groups; a disclosure click re-measures only its row; JSON-only answers are a fenced json block in original key order. Full suite 4,391 / 0 failures; message corpus 0 violations, no coverage failures; QA build `.deriveddata-run/Build/Products/Debug/AgentSessions.app`. Localization pin 1656 keys.

**Decisions / next:**
- Spec: `docs/superpowers/specs/2026-11-07-transcript-message-readability-design.md`; plan: `docs/superpowers/plans/2026-11-07-transcript-message-readability.md`; execution ledger: `.superpowers/sdd/2026-11-07-transcript-message-readability/progress.md`.
- Context is independent of role filters; restoring all role filters does not enable Context. Explicit typed provenance wins over heuristics; child tasks are not You. Duplicate identities, Find and image/telemetry barriers share the canonical group index. Oversized structured/peer payloads retain the documented safe fallback; exact citation cleanup remains full-text. No classifier, encryption or control-marker shortcuts were used to pass performance.
- Owner reviews the gallery/QA app; no merge or release was requested. Commit or publish only if explicitly requested. The baseline export is `/private/tmp/message-readability-6.4-baseline`; its only task modification is the benchmark helper appended to the existing test file, with original bytes preserved.

## 2026-11-06 · transcript-tool-rendering · P0+P1 tool view shipped in 6.4
status: done

**State:** Shipped in 6.4 (build 89) on 2026-11-07: tag v6.4 at 4d8e36b9, appcast 1033076f, verify 0 errors. Test-count baseline is 4349. The price manifest did not change since 6.3, so `docs/prices-v2.released.json` needs no update. After the merge, 1e8264d8 shortened MCP names inside Codex scripts (`codex_apps` shows the tool alone) and labelled the script pane's link "Copy script". The owner will send marketing screenshots later. Earlier: merged to `main` by fast-forward (555fbfdd -> 3cf7055e, 57 commits). All 18 tasks are done and reviewed, and the final whole-branch review's findings are fixed; every execution ruling is in `docs/superpowers/plans/2026-11-04-transcript-tool-rendering-rulings.md` (the `.superpowers/sdd` workspace is deleted). The branch `feature/transcript-tool-rendering` and its worktree `.claude/worktrees/transcript-tool-rendering` are kept; remove them when no longer needed. Debug QA build: `.deriveddata-run/Build/Products/Debug/AgentSessions.app` in that worktree (same tree as `main`).

**Verified:**
- Full suite on merged `main`: 4248 executed, 6 skipped, 0 failures. Localization validator exits 0 (1599 keys).
- Corpus check (Task 17): 1,119 sessions, 30,763 invocations, 0 violations.
- L2 open on a 2.4 MB output: main thread 0.7-1.5 ms in `toggleInvocation` (limit 50 ms); body lands ~585 ms later, off main.
- Open time after the final fixes (Release, `-configuration Release ENABLE_TESTABILITY=YES SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG`, `main` 555fbfdd export vs the branch, 5 runs per run, medians; two `main` runs and two branch runs interleaved, mean of the run medians). Snapshot = coalescedBlocks + computeSnapshot (the Task 18 method). End to end = snapshot + the Session view's first table pass (apply, layout, display) on main, which the old method left out; the branch used to parse L1 summaries there.
  - Codex 78 MB: snapshot 612 -> 604 ms (0.99); first pass 88 -> 71 ms; end to end 698 -> 674 ms (0.96).
  - Claude 45 MB: snapshot 512 -> 538 ms (1.05, at the limit); first pass 104 -> 95 ms; end to end 617 -> 633 ms (1.03).
  - The machine was under outside load (load average 8-27); a third `main` run taken under load 27 (Codex 685 ms) is left out.
- Main-thread work (Debug, 78 MB Codex, 400-block tail window): L1 summaries 117 ms -> 0 (built off main, beside the preamble and anchor work, so the Debug snapshot stays 234 ms); first table pass 216 -> 105 ms (`main`: 105 ms); `emit` with cached summaries 0.8 ms. Claude session with a 2 MB `Write` input: summary 7.6 ms, first pass 17 -> 9.6 ms.
- L2 landing (Debug, 1.49 M UTF-16 Show-all body of a 2 MB output): body set + display 11 ms, one Find step 12-13 ms, clear 10 ms, worst main-thread stall during Show all 5.6 ms. A 180 K body full of paths: file-link scan 280 ms, now off main; adding ~2,000 links one edit at a time blocked main for 2.4 s, one batched edit now (stall 12 ms).
- Memory after opening the 78 MB Codex session (Debug, `phys_footprint`, own process each): `main` 159 MB (97 MB over the test host); branch 165 MB (104 MB over), 186 MB after the Find decode pass finished (125 MB over).
- Exec label pass (78 MB Codex, 1,809 `exec` calls): full parser only 375 ms Release; `callLabelArgument` with the fast path 85 ms Release. The fast path decides 1,360 calls; 448 calls with no `cmd` in their first call go to the parser.

**Decided / don't redo:**
- Spec: `docs/superpowers/specs/2026-11-04-transcript-tool-rendering-design.md`; plan: `docs/superpowers/plans/2026-11-04-transcript-tool-rendering-p0-p1.md`.
- Perf fixes done: inputs above 8 KB are scanned on a 16 KB prefix, and Codex `exec` labels use a UTF-8 fast path (`ExecFirstCommandScan`). The fast path returns nil, so `CodexExecScript.parse` runs, wherever it could read the script differently: a second `cmd`, input the parser rejects, or a spot where the parser's Characters differ from the bytes. A `cmd` that runs past the 16 KB prefix keeps the part that was read. A label for an input above 8 KB with no primary argument shows the start of the raw input, whitespace collapsed, with no full parse. Measured cost: see Verified.
- `exitCode(from: rawJSON)` over all blocks costs ~225 ms in Debug on Codex 78 MB, and it was already on `main`; it is the largest remaining coalesce cost if a later release wants more speed.
- Final review fixes: the Session view applies a snapshot only when it is the shown session's (no stale tool state after a switch); ⌘C and the menu Copy of an L2 selection write plain text without gutter or fold text; Find under a role filter follows the invocation row's rule; tail L1 summaries are built in `computeSnapshot` (`Snapshot.rowSummaries`) and only the tail window is covered, so a scroll-up window load still builds its summaries on main (worst 400-block window 178 ms Debug); a Codex output line over 5 MB becomes the call's result "Large event (N MB) not loaded".
- A P0-only point release cut at a503e2ad must cherry-pick 51977f24, 92c07346, 94d78f1c (call-label perf; one conflict in TranscriptToolSummary.swift around the old cardHeader) and re-run the Release open-time gate; word the changelog "Codex parallel outputs stay separate" for that release.
- P2 deferred: Claude rejected rows, process-poll collapse, per-action jump stops, JSON value unescaping in output panes, item_completed sidecar, persisted-output Open link, markdown/image rendering.

**Next:**
1. Owner QA with the build above: P0 screenshot session (Codex rollout 2026-11-04T11-32-12, "6 tool calls", readable commands, no `\/`); Claude session with parallel Bash calls (one row per call); one OpenCode, Hermes and Cursor session; light and dark; narrow and wide; Find for a quoted string inside an output (opens the fold, Esc closes); Errors filter and ▲▼; right-click on a row header and on its open body (Copy / Copy Command / Show Raw Event); live tail of a running session.
2. Push `main` when QA passes (merged locally, not pushed). Decide whether the Claude 45 MB snapshot-only ratio (1.05, end to end 1.03) is acceptable.

## 2026-11-02 11:25 · format-check-6.2 · Format-check workflow rebuilt and 2026-11-02 sweep recorded; 6.3 prep next
status: in-progress

**State:** The Codex run finished the workflow changes and the full sweep; the work is committed on `main`. 6.3 (Ghostty Resume + OpenCode Esc fix) needs release copy, then deploy.

**Verified:**
- Final sweep: twelve agents `supports_latest`; final weekly `scripts/probe_scan_output/agent_watch/20261102-223640-106544Z-p108/report.json`; Codex report `scripts/probe_scan_output/format-check-final-report-2026-11-02.md`.
- Tests after the nil-telemetry diagnostic: XCTest 4,047 total, 4,043 passed, 4 skipped, 0 failed; Python 638 passed + 5 subtests.
- Weekly LaunchAgent `com.agentsessions.agent-watch` installed (Mondays 09:00).
- Prices manifest raised to sequence 2026110201 (GPT-4o mini, Solar Mini 4, Kimi K3).

**Decided / don't redo:**
- The sweep updates agent CLIs itself; it does not wait for the owner.
- Kimi 2.4.1 is held on an account-level HTTP 429; a fresh tool turn after the allowance resets clears it.
- The one earlier Codex nil-telemetry replay result has no recorded reason; it stays an unproved backlog finding.

**Next:**
1. Write 6.3 release copy (README, `docs/index.html`, What's New catalog + xcstrings), set the test baseline to 4043, then deploy.
2. Owner resumes one real agent in Ghostty from the app before release.
3. Owner decides on the Hermes stash `hermes-update-autostash-20261021-044848`.

## 2026-10-26 · opencode-6.1.2-and-session-rates · 6.1.2 shipped; OpenCode per-session rates committed locally, owner QA next
status: in-progress

**State:** 6.1.2 (build 86, `43ff49f9`) is released for the OpenCode Quota Meter fixes. On top of it, `main` = `origin/main` = `8959c7b4` (10 commits pushed 2026-10-26): plan revs 1–5, the presence README, `b7b650e2` feat(opencode) per-session rates, `ca7d09cb` docs, `13ddcffc` idle rates + load bars, `8959c7b4` docs. Owner approved the look of `13ddcffc` in the running app. Suite 4001 passed, 0 failed.

**Verified:**
- `b7b650e2`: full suite 3995 passed, 0 failed, 4 skipped (baseline updated to 3995). Sampler tests clean over 10 iterations. Perf gate p95 1.45 ms for 8 sessions, 1 DB open per cycle (`TEST_RUNNER_AGENT_SESSIONS_PERF=1`). Localization keys 1529.
- One fresh whole-branch review; Critical/Important fixed RED→GREEN; Minors in `docs/backlog.md` → "OpenCode session rates: minor findings".

**Decided / don't redo:**
- v1 scope: rates for the root session only, no child-session trees, one shared sampler (`OpenCodeRateSampler.startShared`).
- Owner rulings (in the plan's Spec amendment): tokenless completed compactions = no usage; assistant rows with tokens but no `time.completed` count at row update time.
- Other implementation rulings: `docs/backlog.md`, same entry.
- Repo MCP: Pro profile is unavailable for now; use `--profile review` (Extra High). Plan reviewed 4 times, rev 5 accepted without a fifth review.
- 6.1.2 QA Gatekeeper kills of the test host were transient; see `docs/deployment.md` → Troubleshooting.

**Uncommitted / ownership:**
- `docs/backlog.md`, `docs/deployment.md` — this session's notes; uncommitted.
- `Marketing/POST_READY_REDDIT_OPENCODE_6_1_2_2026-10-26.md` + `v612-opencode-presence-flow.svg` (gitignored): owner edited and removed "2.x" from the SVG. Open suggestion: restore "2.x" and add "Needs OpenCode 2.x; 1.x sessions get no live status". Posting is owner-only.

**Next:**
1. Owner checks OpenCode rates in the Quota Meter (tk/h after ~60 s of completed requests; $ lens shows $/h or Free; Always Off / collapsed strip hides rates; CPU calm).
2. Rates ship in 6.2 (pushed, not released).
3. Decide on the "2.x" wording in the Reddit draft.

## 2026-10-21 16:39 · format-check-6.0.1 · 6.0.1 released and verified; real-app smoke owed
status: in-progress

**State:** Agent Sessions 6.0.1 (build 83) is published and verified. `main` = `origin/main` = `67d1af54`. Only the manual real-app check of the new readers remains.

**Verified:**
- Release `v6.0.1`: GitHub release (DMG + sha256), appcast item 6.0.1/83 with EdDSA signature, Homebrew cask 6.0.1. `deploy verify 6.0.1` 0 errors after re-running the Pages deploy (run 39693832828; first attempt was a GitHub 500).
- Release QA on the release HEAD: 3802 passed, 0 failed, 3 skipped; pytest 555.
- Commits this release: `9e71cf12` (changelog, README, site links), `2ef2906c` (bump), `27ba9967` (baseline = passed count 3802), `4570ac46` (appcast), `67d1af54` (prices-v2.released = sequence 2026102101, fingerprint `653bb5c9…d7ec`). Live site serves prices sequence 2026102101.

**Decided / don't redo:**
- 6.0.1, not 6.1: the user asked to keep 6.0's notes and intro and only add format updates. The intro keys on major.minor; the notes generator appends "Reminder: What You Got in 6.0". `WhatsNewCatalog.swift` untouched.
- `test-count-baseline.txt` is the passed count, not the total with skips.
- Review-hardening fixes to code new in 6.0.1 are listed under Maintenance, not Bug Fixes.
- Host changes and Repo MCP run IDs from earlier today: see the superseded 15:59 entry below.

**Recovery:**
- `~/.hermes/config.yaml.bak-20261020-as-prebump` — Hermes config before the model change; drop once Hermes runs fine.

**Uncommitted / ownership:**
- `RepoHandover.md` — these entries; uncommitted.
- `docs/PROMPT_QUOTA_METER_OPENCODE_RUNNING_SESSIONS.md` — untracked, owned by another session; leave alone.

**Next:**
1. Owner runs 6.0.1: OpenClaw SQLite sessions list, Claude transcripts without repeats, first-launch Claude re-index v2 and `openclaw_preview_digest` migration on the live index.
2. fx schema 4 waits for a steward's real 0.0.8+ session (issue #83).
3. Repo MCP task `agent-sessions-pricing-review-20261014` is still in coding phase; finish or move it.

## 2026-10-21 15:59 · format-check-6.0.1 · All-agent format and pricing pass after 6.0; shipped as 6.0.1
status: superseded-by:2026-10-21 16:39

**State:** 6.0.1 (build 83) is released and verified. `main` at `67d1af54` (pushed). Release notes = 6.0.1 format/fix section + the generator's "Reminder: What You Got in 6.0"; the 6.0 intro and What's New are unchanged (keyed on major.minor).

**Verified:**
- Release: tag `v6.0.1`, GitHub release with DMG + sha256, appcast item 6.0.1/83 with EdDSA signature, Homebrew cask 6.0.1; `deploy verify 6.0.1` 0 errors after a re-run of the Pages deploy (first attempt hit a GitHub 500).
- Release QA: 3802 passed, 0 failed, 3 skipped; pytest 555. Test baseline is the passed count: 3802 (`27ba9967`).
- `docs/prices-v2.released.json` = sequence 2026102101, fingerprint `653bb5c9…d7ec` (`67d1af54`); live site serves 2026102101. Fingerprint computed with Swift JSONSerialization sortedKeys + SHA-256; the same method reproduced the 6.0 value.
- On `3a8f51c8`: full Xcode suite 3805 total, 0 failed, 3 skipped; pytest 555 passed. Mutation checks failed each new or changed test on mutated code.
- Weekly verdicts supports_latest: codex 0.163.0, claude 2.1.306, opencode 2.1.2, hermes 0.22.4, copilot 1.0.102, openclaw 2026.10.5, cursor 2026.10.19, pi 1.3.0, kimi 2.3.0, grok 1.0.62, cline 3.0.73 (desktop 0.0.48), deepseek_harness 0.2.1-rc.2.
- Held: antigravity 1.1.27 (weekly says 1.4.4 works, weak evidence); qwen 0.14.3 (source-reviewed through 0.25.3). Steward-owned: devin 3000.6.7 (upstream 3000.11.92), fx 0.0.7 (upstream 0.0.14); requests on jazzyalex/agent-sessions#83 (comments 6323434978, 6324278186).
- Repo MCP runs, all completed and archived: reviews `cc1240f3`, `9cfc2dad`; coding `ff848169`, `29e2fc7c`. Task `agent-sessions-pricing-review-20261014` left in **coding** phase; workspace `6b10c45c…` revoked.

**Recovery:**
- `~/.hermes/config.yaml.bak-20261020-as-prebump` — Hermes config before model change (gpt-5.5→gpt-6-luna, fallback gpt-5-mini→claude-haiku-5.5). Drop once Hermes runs fine.
- `hermes update` stashed local edits in `~/.hermes/hermes-agent`; re-apply command was in the update output.

**Decided / don't redo:**
- Stewards may open PRs for their agents, monthly, unprompted — preferred, not mandatory; they may opt out and do only format updates (STEWARDS.md, `243eb191`).
- Other host changes this session: `~/.local/bin/grok` → grok-1.0.62; `openclaw doctor --fix` run; Cline Desktop provider = Cline Usage-Billing; OpenCode desktop model = DeepSeek V4.1 Flash Free.
- Review/coding notes: scratchpad `repo-mcp-review-2026-10-21.md`, `…-fixes.md`, `repo-mcp-coding-2026-10-21.md` (session-temporary).

**Uncommitted / ownership:**
- `docs/PROMPT_QUOTA_METER_OPENCODE_RUNNING_SESSIONS.md` — untracked, owned by another session; not part of this release.

**Next:**
1. Real-app smoke of 6.0.1 is still owed: OpenClaw SQLite sessions, Claude re-index v2 on the live index, `openclaw_preview_digest` migration. fx schema 4 needs a steward's real 0.0.8+ session.
2. Move the Repo MCP task out of coding phase or finish it.

## 2026-10-14 · format-checks-10-09-to-10-14 + codex-zst · Compressed Codex rollouts supported and reviewed to SHIP; 5.6.1 QA next
status: in-progress

**State:** Format checks 10-09…10-14 and Codex `.jsonl.zst` support (`3a3bd27b`) plus its review fixes are committed and pushed. Six Repo MCP review rounds: Sol Pro (round 1), then Sol Extra High rounds 2–6; round 6 returned SHIP. 5.6.1 changelog drafted; `deploy qa --version 5.6.1` is next; deploy waits for the user.

**Verified:**
- Commits on `main`: 424e4c25 (prices), e4376c7a (Codex probe fix), 5c02bbb9, 6467bbe0, 8d093ae2 (prebump drivers), 7a21734c (10-13 bumps), 093acb15 (ledger YAML fix), 3a3bd27b (compression support).
- Matrix ceilings: Codex 0.162.1, Claude 2.1.296, Copilot 1.0.97, Pi 1.1.0, OpenCode 1.19.0, Hermes 0.21.5, Grok 1.0.44. Held: Antigravity 1.1.27, Cursor 2026.9.8, OpenClaw 2026.7.1.
- Codex `local_thread_store_compression`: a throwaway `CODEX_HOME` with `codex exec -c features.local_thread_store_compression=true` compressed 4 rollouts (~75% smaller, byte-identical decode). CLI default is off; the desktop app turns it on.

**Decided / don't redo:**
- Compressed sessions keep the canonical `.jsonl` path (session id = SHA-256 of path). All access goes through `AgentSessions/Utilities/CodexRolloutStorage.swift`.
- Repo MCP review uses generic `chatgpt-run prepare --kind review --profile review-critical --surface chat`, not `coord review prepare-or-join`. Reason: the shared path fails "Target fingerprint is unavailable" because `unsafeInventorySkipped` (repo-mcp `src/review-target.ts`) counts the tracked symlink `tools/claude_usage_capture.sh`.
- Model evidence: `--control-label "5.6 Pro" --model-label "GPT-5.6 Sol Pro"`. "GPT-5.6 Sol" alone gives MODEL_MISMATCH. Selections expire 2 min after prepare; observed-at needs ms precision.

**Review of all changes since v5.6 (2026-10-15):** internal 4-area diff review with skeptic verification (workflow `wf_5d1c35aa-c57`), then Sol Extra High on the pricing pipeline (Repo MCP task `agent-sessions-pricing-review-20261014`: run `5498be48` NO-SHIP on negative manifest prices, run `6c3d4b77` **SHIP**). Fixed: Kimi `moonshot-ai/` prefix (cost never shown), Claude bootstrap Haiku 5.5 long-context tier, manifest numeric validation, probe menu guard until Enter, price-note text (sequence 2026101501), OpenClaw CI test needing a real CLI (CI red since before 5.6). Backlog: dated price rows before 2027-01-01; Runway long-context for Claude rows.

**Review rounds (task `agent-sessions-zst-review-20261014`, base = HEAD `3a3bd27b`, worktree diff):**
- R2 `cc31d380` NO-SHIP (P1 stale-archive fast path, P2 no-follow, monitor abort, old-CLI resume). R3 `deaa4650` NO-SHIP (image prefilter, late model/tail, size guarantee, resume UX). R4 `701eba28` NO-SHIP (matcher followed a symlink; stale `.error`). R5 `59d2bf47` NO-SHIP (stale `lastError` text). R6 `4858122e` **SHIP**, output sha `01e95dfd…0d09`.
- Kept on purpose: the full parse keeps the first model it sees (pre-existing, same for plain `.jsonl`); no global decode budget for the lightweight parse (16 MiB decoded per new or changed file).
- Run R4's recorded submission is ~30 s before the real send (the first click only expanded the composer).

**Round 1 result (completed 21:26Z):** NOT TESTABLE. Repo MCP `git_diff` cannot diff base→HEAD (no base_ref; full diff > 64 MiB with vendored libzstd), so it was a current-HEAD audit. Findings: P1 pinning a compressed-only Codex session creates no archive (SessionArchiveManager early return); P2 image items keep evictable cache URLs; P2 cache materialization race/tmp leak/cap; P2 fallback resume + health check get the absent `.jsonl`; P2 truncated `.zst` parse replaces a good transcript; P2 lightweight parse decodes whole stream; P2 zero-byte `.zst` accepted; P3 `fileSizeBytes` line-count vs decoded; P3 agent_watch samples both forms. Output `scratchpad/rmcp_output_raw.txt`, sha `2988099f…e783`, outcome `completed`. Fixes await the user's go; 5.6.1 changelog drafted (uncommitted), QA/bump after fixes.

**Live review IDs:**
- Task `agent-sessions-zst-review-20261014`, run `00b82bf5-125d-401a-89e0-4911b822b222` (submitted), prompt_sha256 `5befba09…3ba3`, base `19a7a706`, session-id `CB04D14E-9AD6-4D4D-AED0-AF87B73D5EE8`, submission_event_sha256 `ffec7579…7c66`.
- Conversation https://chatgpt.com/c/6acfeb38-d6b4-83e8-b07c-68c4e995f20e. Earlier runs af260e61 (SELECTION_EXPIRED) and f71f83e4 (MODEL_LABEL_RETRY) failed before submit.

**Done on the user's answers:**
- `scripts/agent_captures` (31 GB) moved to `~/.Trash/agent_captures-codex-history-20261014`; the user empties the Trash.
- Live check: `~/.codex/sessions/2026/09/22/rollout-2026-09-22T19-44-17-01a0cc26-….jsonl` compressed in place (backup in the session scratchpad `zst-live-check/`). Reverse with `zstd -d` + `touch -r`, or let Codex restore it on resume.
- Python 3.15 got pytest 9.1.1 (`--user`), so `deploy qa`'s `python3 -m pytest` runs.

**Next:**
1. `tools/release/deploy qa --version 5.6.1` (the untracked quota-meter spec belongs to another session; move it aside only for QA and put it back). Deploy only on the user's go.
2. Recheck Codex desktop once ChatGPT.app updates past 26.1007 (bundled codex 0.162.0-alpha.17.2 has not compressed anything yet).
3. Plan doc `docs/superpowers/plans/2026-10-11-agent-format-update-plan.md` status stops at 10-11; the 10-12…14 bumps live in matrix/ledger/tracker.

## 2026-09-29 13:59 · format-check-5.5.2-release · Current formats verified and 5.5.2 released
status: done

**State:** Current agent formats are verified, committed, pushed, and shipped in Agent Sessions 5.5.2 build 78.

**Verified:**
- `main` and `origin/main` are synchronized at `296e3a3c77d3cd639ae18f08bbfdb5e7425663aa` (`chore(release): update appcast for 5.5.2`); the bounded handover snapshot was otherwise clean.
- Format work is in `358f53a3`; Oracle GPT-5.6 Sol Extra High returned SHIP with no actionable correctness, privacy, schema, resource, pricing, evidence, or test-integrity findings.
- Release QA reported 3,197 passed, 3 skipped, 0 failed, plus 413 passing Python checks. Apple notarization/stapling, DMG smoke tests, Sparkle appcast verification, Homebrew cask update, and final deployment verification passed.
- Production release: https://github.com/jazzyalex/agent-sessions/releases/tag/v5.5.2; DMG SHA-256 `52f40cef0b0c361755b8760de309974610ff9b31879fa2386d018b8a141b882f`.

**Decided / don't redo:**
- Do not rerun the format sweep, Oracle review, or release pipeline unless source or published artifacts change. The strict final weekly verdict keeps Kimi at `supports_latest`; equal-version GitHub-backed agents remain conservatively installed-only when their latest-source read is cached.

**Uncommitted / ownership:**
- `RepoHandover.md` — this user-authorized checkpoint; intentionally remains uncommitted and unpushed.

**Key files:**
- `docs/agent-support/agent-support-matrix.yml` and `docs/agent-support/agent-format-tracker.jsonl` — verified ceilings, blockers, all-session evidence, and append-only version advances.
- `docs/CHANGELOG.md`, `README.md`, `docs/index.html`, and `appcast.xml` — 5.5.2 public notes, download links, and signed update feed.

**Next:**
1. Optional manual follow-up: clean-machine install and upgrade testing from 5.5.1 through Sparkle and Homebrew.

## 2026-09-21 17:29 · transcript-rich-jump-controls · Rich transcript jump controls fixed and pushed
status: done

**State:** Rich/block transcript jump controls now share viewport proximity reporting and a consumable jump-to-latest intent; the fix is committed and pushed.

**Verified:**
- `main` and `origin/main` are synchronized at `1b0459384f6aee3114ed8c71b5a91a4d12154c4f` (`fix(transcript): restore Rich jump controls`).
- Stable xcresult reports 3,135 passed, 3 skipped, 0 failed, 3,138 total; the Debug build succeeded.
- Oracle GPT-5.6 Sol Extra High returned SHIP with no confirmed defects; the user confirmed the Rich arrows work in the running build.

**Decided / don't redo:**
- Do not rerun the full suite or review unless source changes; the pushed source is unchanged after validation.
- Legacy Terminal is not UI-reachable in this checkout; persisted `.terminal` resolves to Rich, so it was not independently click-tested.

**Uncommitted / ownership:**
- `RepoHandover.md` — this user-authorized checkpoint; intentionally remains uncommitted and unpushed.

**Key files:**
- `AgentSessions/Views/TranscriptBlockListView.swift` — Rich proximity callbacks, token consumption, layout deferral, and generation guards.
- `AgentSessions/Views/TranscriptPlainView.swift` — shared parent state and Rich wiring.
- `AgentSessionsTests/TranscriptBlockWindowingTests.swift` and `AgentSessionsTests/TranscriptRenderGenerationGateTests.swift` — focused contract coverage.

## 2026-09-21 15:54 · pr74-acp-clean-rebuild · ACP persistence remediation
status: done

**State:** PR #74's ACP-only remediation is fixed, independently re-reviewed as SHIP, and committed locally.

**Verified:**
- Branch `fix/acp-clean-rebuild`, HEAD `3fe65b58224f5526939c0090eb359dc00a60fe7b` (`fix: harden Cursor ACP persistence`).
- Final Oracle GPT-5.6 Sol Extra High review returned SHIP with no confirmed production defects.
- Stable xcresult `.deriveddata-tests/Logs/Test/Run-AgentSessions-2026.09.20_23-36-08--0700.xcresult` reports 3,132 passed, 3 skipped, 0 failed, total 3,135.
- Test inventory versus `origin/main`: 2,977 baseline, 0 removed, 88 added. No push or external PR update was performed.

**Decided / don't redo:**
- Keep the ACP fix on the current branch and commit; do not rerun the full review suite unless source changes.
- Do not push or update PR #74 without explicit authorization.

**Ownership:**
- `RepoHandover.md` — this handover entry is included in the cleanup commit; the remediation commit itself is already recorded separately.

**Key files:**
- `AgentSessions/Services/CursorSessionIndexer.swift` — focused ACP reload provenance, root, and stat publication guards.
- `AgentSessions/Services/SessionArchiveManager.swift` — locked archive revalidation and first-sync staging cleanup.
- `AgentSessionsTests/CursorSessionParserTests.swift` — ACP race regressions.

**Next:**
1. Review `3fe65b58` and push only if explicitly requested.

## 2026-09-19 19:40 · pr75-merge-pr74-review · PR #75 merge and PR #74 review checkpoint
status: blocked

**State:** PR #75 is merged and reviewed; PR #74 is NO-SHIP, with fixes paused until its target branch strategy is chosen.

**Verified:**
- PR #75 merged at `326b8a4b0d5ad302e0c54a1e337769f11d2c2052`; its build and test checks passed.
- Current checkout is `main` at local `36b54397352cec400dd0b6dd2be01fe87561c2c6` (`chore: version deploy agent skill`); `origin/main` remains `ad06d49c2fefdc5db5149259ca9ae1237cd4d626`, so the local commit is unpushed.
- Packet-backed Oracle High and Extra High reviews used GPT-5.6 Sol at the requested efforts and both returned NO-SHIP; Extra High confirmed eight issues.
- Against the current-main review snapshot, PR #74 had 161 changed paths, 39,186 deletions, and three merge conflicts. The format scan report is `scripts/probe_scan_output/agent_watch/20260920-015953-672080Z-p15763/report.json`.

**Decided / don't redo:**
- Do not edit current `main` or the remote PR #74 branch until choosing between updating `yicone:pr/cursor-acp-persisted-sessions` and creating a clean ACP-only patch.
- No PR #74 fix, commit, push, or merge was performed.

**Uncommitted / ownership:**
- `RepoHandover.md` — existing shared handover history plus this intentionally uncommitted checkpoint.

**Key files:**
- `AgentSessions/Services/CursorSessionParser.swift`, `CursorSessionIndexer.swift`, `CursorSessionDiscovery.swift`, `CursorSourceDescriptor.swift`, and `SessionArchiveManager.swift` — reviewed ACP/parser/archive boundaries.
- `/tmp/oracle-pr74-packet.a7xDDK` — exact local packet used for the valid Oracle reviews; temporary and not repository state.

**Next:**
1. Choose the PR #74 update strategy, then re-review the resolved head before applying fixes and running the required build/tests.

## 2026-09-19 19:11 · deploy-ci-hardening · Deploy QA aligned with CI
status: done

**State:** Deploy QA hardening is committed and pushed; GitHub CI passed for the resulting `main` commit, and no production release was performed.

**Verified:**
- `main` and `origin/main` are `ad06d49c2fefdc5db5149259ca9ae1237cd4d626` (`chore: align deploy QA with CI`).
- CI run [35482990672](https://github.com/jazzyalex/agent-sessions/actions/runs/35482990672) completed successfully; both `build` and `test` jobs passed.
- The final local checks included the Xcode 26.3 parity check, deploy-policy tests, the Python suite, localization validation, docs guards, and a no-signing Debug build.

**Decided / don't redo:**
- Release QA now pins the CI Xcode toolchain, validates localization extraction drift, invalidates stale QA stamps, and requires the exact-version QA stamp before `deploy bump` changes metadata.
- Do not use the manual deployment fallback to bypass a failed or omitted QA/extraction gate. A future release must follow `docs/deployment.md` from a clean, synchronized `main` checkout.

**Uncommitted / ownership:**
- `RepoHandover.md` and `AGENTS.md` — this handover checkpoint; intentionally uncommitted. No other dirty files were present at capture.

**Key files:**
- `tools/release/deploy` — canonical QA, bump, release, and resume gates.
- `.github/workflows/ci.yml`, `tools/release/ci-xcode-version.txt`, and `scripts/check_xcode_version.py` — CI/local Xcode parity.
- `docs/deployment.md` and `.claude/skills/deploy.md` — release procedure and operator guidance.

**Next:**
1. For a production release, run `tools/release/deploy qa --version <VERSION>` on this exact clean `main`, then follow the canonical runbook; do not skip QA.

## 2026-09-10 21:06 · quota-runway-refresh-regression · Intermittent Codex runway refresh fixed
status: done

**State:** The `n/a` → spinner/clock → disappearance sequence is fixed locally, independently reviewed, fully tested, and running from a fresh Debug build; no commit, push, or release was performed.

**Verified:**
- Branch `main`, HEAD `d75d7138a89103ce7a209a59bf37455dc4391d32`; final XCResult `.deriveddata-tests/Logs/Test/Run-AgentSessions-2026.09.10_17-14-15--0700.xcresult` reports 2,720 total / 2,717 passed / 3 skipped / 0 failed.
- Manual Debug build succeeded and was relaunched as PID `14918`; the user confirmed the display looked fine.
- Final live capture performed one 17-second Codex bootstrap across 12 files / 638 matched turns. OAuth → CLI-RPC fallback did not start a duplicate, and the later minute refresh reused the stored result.
- Independent review found transient request clearing and incomplete scan cancellation; both were fixed, and re-review returned no actionable findings.

**Decided / don't redo:**
- OAuth and CLI-RPC are compatible authoritative Codex calibration transports, but account-less transcript evidence remains barred from historical account attribution even when it powers the live runway.
- Refresh is one stable serial five-second loop. Transient empty or unavailable requests preserve active Auto rows as pending/unavailable instead of replacing the snapshot with `nil`.
- Post-bootstrap profiling still sees brief CPU bursts in the separate live-session tail scanner; it does not restart quota bootstrap and was not widened into a second optimization task.

**Uncommitted / ownership:**
- `AgentSessions/CodexStatus/{CodexRunwayModel,WeeklyQuotaBootstrap,WeeklyQuotaCalibration}.swift`, `AgentSessions/Telemetry/SessionTelemetryEngine.swift`, `AgentSessions/Views/AgentCockpitHUDView.swift`, the four matching test files, `docs/CHANGELOG.md`, and `docs/summaries/2026-09.md` — this completed Quota Meter task; preserve together.
- `RepoHandover.md` — shared existing handovers plus this checkpoint. `agents.md` and `docs/superpowers/plans/2026-09-10-session-info-inspector-*` / `assets/` belong to the concurrent Session Info work and were preserved.

**Key files:**
- `AgentSessions/CodexStatus/WeeklyQuotaCalibration.swift` and `WeeklyQuotaBootstrap.swift` — transport-compatible scope, attribution boundary, bootstrap cancellation.
- `AgentSessions/CodexStatus/CodexRunwayModel.swift` and `AgentSessions/Views/AgentCockpitHUDView.swift` — snapshot replacement and stable refresh loop.

## 2026-09-09 16:27 · public-docs-refresh · README and GitHub Pages aligned and live
status: done

**State:** The approved README, GitHub Pages, Quota Meter screenshots, trust copy, and Cursor support wording are committed, pushed, deployed, and verified live.

**Verified:**
- `main` and `origin/main` are `33ebf94301735ab57df5d4e3051b5145dcbe2f48` (`docs: refresh public product proof`); the push also included parent `d45e3698` (`fix: close agent format verification gaps`).
- GitHub Pages run `34416637971` succeeded. CI run `34416639174` succeeded: build, tests, test count, docs guard, localization validation, and extraction-drift checks all passed.
- Live homepage and README reference `sessions-main-window-with-current-quota.png`; downloaded hero and Quota Meter asset SHA-256 values matched the committed files exactly.

**Decided / don't redo:**
- README and Pages share one main hero composed from the sessions window plus the user-approved current Quota Meter screenshot; the standalone Quota Meter image includes Codex and Claude sessions.
- Trust line is `Open source. Your session history stays on your Mac. No telemetry.`
- Cursor support is `Agents Window · CLI`. IDE sidepane chats without Agent transcript JSONL are outside the supported boundary.

**Uncommitted / ownership:**
- `RepoHandover.md` — existing handover edits plus this checkpoint; intentionally uncommitted.
- `docs/CHANGELOG.md`, `docs/summaries/2026-09.md`, `docs/_data/session_bench.yml`, `docs/bench/index.md`, and `scripts/session_bench/*` — unrelated Session Bench task; preserved without staging or cleanup.

**Key files:**
- `README.md` and `docs/index.html` — aligned public entry points and shared imagery.
- `docs/guides/cursor-agent-local-history.html` — exact Cursor support boundary.
- `scripts/check_docs_publish.py` — guards the shared assets and Cursor wording.

## 2026-09-09 15:36 · top-slot-card-lifecycle · Localized contributor cards hardened and shipped
status: done

**State:** The localization contributor card and full seven-card lifecycle/design audit are committed and pushed; no release was performed.

**Verified:**
- Current `main` is `d801b4974d85584c203437d7a8c2c03b2180a0b0` (`docs: share one hero composition`), aligned with `origin/main` except for this handover edit; it contains this session's pushed `5026fa4b` commit.
- Final XCResult for the committed snapshot: 2,677 total / 2,674 passed / 3 skipped / 0 failed. Python validation: 290 passed plus 5 subtests. The docs publication guard passed.
- `5026fa4b` committed all 45 pending cross-session files (2,228 insertions / 755 deletions) and was pushed with the previously local `38633bbb`; a later session advanced `main` to the current HEAD.

**Decided / don't redo:**
- Top-slot selection waits for every active source to finish or error, freezes one card per launch, and leaves five quiet days before switching card types; a card's own bounded round may continue on consecutive launches.
- Star, translation, and add-agent session gates are 25 / 40 / 60 distinct locally hashed session IDs. All seven cards have terminal exits and bounded silence; every round transition is idempotent within a launch.
- Impressions count on render because the slot is pinned above the scrolling table. All production and forced-debug cards share the measured adaptive-width layout.

**Uncommitted / ownership:**
- `RepoHandover.md` — this checkpoint only; intentionally uncommitted by the handover skill.

**Key files:**
- `AgentSessions/Onboarding/Models/OnboardingCoordinator.swift` — targeting, five-day pacing, priorities, and lifecycle state machines.
- `AgentSessions/Onboarding/Views/OnboardingListTopSlot.swift` — launch-frozen selection and shared adaptive card presentation.
- `AgentSessionsTests/Onboarding*Tests.swift` — audience, frequency, cooldown, exit, locale, layout, and idempotency coverage.

## 2026-09-08 15:35 · qm-weekly-calibration-integrity · Weekly runway calibration corrected
status: done

**State:** Quota Meter weekly calibration and Astra pricing are committed locally on `main`; the corrected standalone Debug app was built and launched, with no push or release.

**Verified:**
- `HEAD` is `abafc2fc284b9b6fc9eeb2c0849f286d92e9c246` (`fix: harden quota meter weekly runway`), 18 files, 1,050 insertions / 174 deletions.
- Clean full XCResult: 2,651 total / 2,648 passed / 3 skipped / 0 failed. The final prefix-removal change separately passed all 6 `WeeklyQuotaDisplayTests`.
- Standalone `.deriveddata-manual` Debug build succeeded, passed strict codesign verification, and was launched as PID `79318` when last checked.

**Decided / don't redo:**
- Historical and live Codex calibration now share cumulative accounting, weekly-anchor boundaries, event-time semantics, adaptive history coverage, fail-closed long-context handling, and revision-6 persistence. Do not restore the conflicting legacy denominators.
- Weekly rows intentionally show plain values such as `2.2%/h`, with no `~` or other prefix; the tooltip carries the five-minute-estimate explanation.
- The coordinated immutable-evidence/persistence redesign is deferred as the separate open Quota Meter v2 item at `docs/backlog.md`; it is not a blocker for this correction.
- `docs/_site/` was excluded from the commit because it is a pre-existing 42 MB generated-site artifact, not source.

**Uncommitted / ownership:**
- `RepoHandover.md` — this checkpoint; intentionally uncommitted. `docs/_site/` — pre-existing generated output, owner unverified.

**Key files:**
- `AgentSessions/CodexStatus/WeeklyQuotaCalibration.swift`, `WeeklyQuotaBootstrap.swift`, and `CodexRunwayModel.swift` — calibration contract and ingestion.
- `docs/superpowers/specs/2026-09-08-codex-weekly-calibration-integrity.md`, matching plan, and `docs/backlog.md` — evidence, implementation record, and v2 follow-up.

## 2026-09-08 12:38 · steward-sample-reporting · Unified optional sample reporting committed
status: done

**State:** The small reporting fix is committed locally; issue #72 was closed with the agreed resolution. No push or release was performed.

**Verified:**
- Branch `main`, HEAD `9ad98b6886603969bf0404674ee1d67947a1b60c` (`fix: clarify optional steward sample outcomes`); five files committed, 73 insertions / 11 deletions, with unrelated documentation hunks excluded.
- Completed validation before commit: `python3 -m pytest -q scripts/tests` reported 274 passed and 5 subtests passed. Includes 56 new cases (14 agents x four outcomes); no existing test names removed. Extraction is controlled in these cases, so this is not live exporter validation. No tests rerun for this handover.
- GitHub update returned #72 `closed`, reason `completed`, with a resolution stating the commit is not pushed/released. URL: https://github.com/jazzyalex/agent-sessions/issues/72. Not refreshed during handover.

**Decided / don't redo:**
- All agents use the same generated/withheld/unavailable/disabled sample reporting. Samples are optional for reporting drift; maintainers decide whether more evidence is needed. No hand-redaction requests. Format verdicts, redaction rules, registries and exporters remain unchanged.
- The user rejected architectural expansion from the fx follow-up. Earlier registry additions, privacy filtering, onboarding requirements and synthetic fx fixture changes were fully rolled back. Do not revive the shared-corpus/registry redesign as required work for #72; its original proposal is explicitly superseded by the narrow reporting resolution.
- fx verification remains 0.0.7 from earlier commit `e3db75d4`; the five-field fixture refresh was rolled back and remains outside this completed reporting fix.

**Uncommitted / ownership:**
- `AgentSessions/CodexStatus/RunwayPriceTable.swift`, `AgentSessionsTests/CodexUsageParserTests.swift`, `docs/prices.json`, and remaining `docs/CHANGELOG.md` / `docs/summaries/2026-09.md` hunks — concurrent Astra pricing task; preserved.
- `agents.md` — concurrent removal of sizing instructions, not this task. `docs/_site/` — pre-existing untracked generated site, owner unverified. `RepoHandover.md` — this checkpoint, intentionally uncommitted.

**Key files:**
- `scripts/steward_check.py` — shared sample status in `_issue_body`, with `write_sample` forwarded by `_report`.
- `scripts/tests/test_steward_check.py` — common four-outcome contract test for every monitored agent; `STEWARDS.md` — contributor guidance on optional samples.

## 2026-09-03 19:44 · quota-meter-weekly-burn · Weekly burn parser fixed and verified
status: done

**State:** The Quota Meter Wk path now reports sustained, correctly priced per-session burn; the repaired Debug build is running locally and the work remains uncommitted.

**Verified:**
- `HEAD` is `c6a14ca61a1f98e7edf3b0ee8ead4e47919d89dd` on `main`; no branch, commit, push, or deploy was performed.
- Final stable suite: 2605 total / 2602 passed / 3 skipped / 0 failed in `.deriveddata-tests/Logs/Test/Run-AgentSessions-2026.09.03_19-38-46--0700.xcresult`.
- Final Debug build succeeded, passed `codesign --verify --deep --strict`, and was relaunched as PID `81126`; `AgentSessions.debug.dylib` SHA-256 is `1999e4230352d9cf35be0f40cf1480ce62c82b1f3438c6fa421673bc72bcd494`.
- Screenshot-cutoff replay is 13.3061915364%/h for Diagnose and 3.0550551429%/h for Social, formatting as 13%/h and 3.1%/h.

**Decided / don't redo:**
- The new-build 4.36x Ultra-plus-subagents versus light-solo gap is supported by telemetry; the old 479-943%/h readings were parser/snapshot inflation.
- Wk uses cumulative `token_count` only, a one-minute evidence floor and five-minute decay, append-aware large-log history, request-aware long-context pricing, and chronology-safe model attribution. Codex calibration revision 4 rejects every earlier denominator.

**Uncommitted / ownership:**
- `AgentSessions/ClaudeStatus/*`, `AgentSessions/CodexStatus/*`, `AgentSessions/Views/AgentCockpitHUDView.swift`, and the two quota test files — this Quota Meter task; preserve together.
- `docs/CHANGELOG.md`, `docs/prices.json`, `docs/summaries/2026-09.md`, and the Quota Meter portion of `docs/backlog.md` — this task; `docs/backlog.md` also contains an older unrelated edit, so preserve its full diff.
- `docs/index.html`, `docs/assets/social-banners/`, and `docs/social-banners/` — concurrent social-banner session, not this task; do not alter or absorb.
- `RepoHandover.md` — this checkpoint; intentionally uncommitted.

**Key files:**
- `AgentSessions/CodexStatus/CodexRunwayModel.swift` — cumulative parser, weekly history, model-boundary cache, and burn calculation.
- `AgentSessions/CodexStatus/WeeklyQuotaCalibration.swift` — calibration selection, persistence, and accounting revision 4.
- `AgentSessionsTests/CodexUsageParserTests.swift` and `AgentSessionsTests/WeeklyQuotaCalibrationTests.swift` — regression coverage and revision gates.

## 2026-09-03 12:24 · quota-meter-claude-access · Claude unavailable state and provider visibility shipped
status: done

**State:** Quota Meter now exits Claude's eternal reconnecting state, preserves long server retry schedules, and lets each supported provider be hidden independently without disabling tracking.

**Verified:**
- `HEAD` is `4c922508bc55afc060b22d33590d369089234212` on `main`; push `e55b0614..4c922508` to `origin/main` succeeded.
- The focused `QuotaDataPresentationTests` run passed 7 tests with 0 failures, and the manual Debug app build succeeded before the final rebase onto upstream localization commits.
- The user confirmed the freshly launched app no longer reconnects forever and displays the Claude rate-limit state.

**Decided / don't redo:**
- Claude's compact row says `rate limited · check plan`; help text explains that the subscription may be inactive or Claude may be temporarily rate limiting. Codex retains `rate limited`.
- Provider visibility is Quota Meter-only. Tracking, the main-window footer, menu-bar data, and session indexing remain unchanged.
- The final rebased `HEAD` was not rebuilt after integrating upstream localization commits; do not describe it as post-rebase build-verified.

**Uncommitted / ownership:**
- `docs/backlog.md` — pre-existing unrelated edit owned by another session; preserve it.
- `RepoHandover.md` and `AGENTS.md` — this handover checkpoint and required startup pointer; intentionally uncommitted.

**Key files:**
- `AgentSessions/Views/AgentCockpitHUDView.swift` — Claude inactive/rate-limited presentation and inline provider Hide action.
- `AgentSessions/Views/Preferences/PreferencesView+Usage.swift` — provider visibility controls under Usage Tracking.

## 2026-08-31 19:30 · telemetry-core-review · CI green again, test runs isolated from the live index
status: in-progress

**State:** The colour fix turned `main` green on the macOS 26 runner, test runs no longer
touch the real index, and the telemetry core got a review that produced two proven defects,
both since fixed. Three commits are unpushed and a parallel session is mid-fix on Copilot.

**Verified:**
- CI run `33461241930` on `61d8cd40`: **build success, test success**, 2527 total / 2524
  passed / 3 skipped / 0 failures — the same numbers measured locally on macOS 15.7.9.
  First green since the test job was added, so the gate itself is now proven end to end.
- `HEAD` = `bb4e308d` on `main`, **3 ahead of `origin/main`** (`ab1201a2`, `72dbcd83`,
  `bb4e308d`). `61d8cd40` and earlier are pushed.
- Test-host isolation measured on a full run: opens of the real
  `~/Library/Application Support/AgentSessions/index.db` went **18 → 0**, sandbox opens 21.
  2530 total / 2527 passed / 3 skipped / 0 failures.

**Unverified:**
- The three unpushed commits have never run on CI. `72dbcd83` changes DB path resolution
  under `#if DEBUG`, so a runner difference would show up as an unexpected sandbox path.
- The parallel session's uncommitted Copilot tests appear to fail against the committed
  accumulator (see Uncommitted). Not run — a handover authorizes no test runs.

**Decided / don't redo:**
- **Brand hues are literals now, not Apple's palette.** Antigravity and opencode each had
  *two* system dependencies — `brandHue` and a separate `PillSpec(color: .teal/.purple)`.
  Light mode is byte-identical to macOS 15; dark necessarily changed, since `.calibrated`
  derives dark via `adaptiveBrand` instead of using Apple's variant. Re-recording the
  goldens on macOS 26 was rejected — it only moves the breakage to the local machine.
- **`.calibrated` is the calibrated RGB space, not sRGB.** Copying an sRGB golden into it
  shifts the colour visibly (0.349020 → 0.412452). Convert and round-trip.
- **Two telemetry defects were found by review and proven with throwaway probes**, not by
  reading: Codex double-counted when `turn.completed` preceded `token_count` (fixed in
  `ab1201a2` with separate per-family tables), and Copilot discarded a whole process's
  tokens when `modelMetrics[*].usage` was an empty shell (fixed in `bb4e308d`).

**Uncommitted / ownership:**
- `AgentSessionsTests/CopilotTelemetryAccumulatorTests.swift` — **parallel session, in
  flight.** Two added tests take the empty-`usage` fix a step further: `usage` carrying the
  real keys with all-zero values. The committed accumulator gates on "did the keys parse",
  so `testAllZeroUsageValuesFallBackToTokenDetails` expects 115 where that gate yields 0.
  The gate has to become "did this produce any tokens". Leave it to that session.

**Key files:**
- `AgentSessions/Indexing/DB.swift:48` — `resolveApplicationSupportDirectoryURL`, the single
  choke point where an unprovided `IndexDB` is redirected under XCTest.
- `AgentSessions/Telemetry/CopilotTelemetryAccumulator.swift:86` — the `usageKeys` gate.

**Next:**
1. Push the three commits and confirm CI stays green.
2. Let the parallel session finish the Copilot zero-value gate; the test is already written.

## 2026-08-31 18:20 · pr-65-mtime-review · Merged PR #65, added the missing CI test gate
status: done

**State:** PR #65 (external, Rajeev-SG) fixes a real millisecond/seconds unit split in
`session_meta.mtime`. Revision 1 was sent back with two defects; revision `da912919` fixes
all of them and verifies clean. **Merged as `ccd6707e`** (merge commit, parents `c32f61bf` +
`da912919` — exactly the pair verified together below).
Separately: this repo had **no automated test gate at all** until today, and the one just
added is red on `main` for a reason unrelated to any code here.

**Verified:**
- `da912919` merged onto `origin/main` locally: **2452 tests, 2449 passed, 3 skipped,
  0 failures**, `** TEST SUCCEEDED **`. Main's own count is 2451, so the count moved by
  exactly the +1 test the PR adds — the `agents.md` invariant holds.
- The regression from revision 1 is gone:
  `SessionParserTests/testOpenCodeSQLiteSearchIngestTracksIdentityUpdatesAndRemoval`
  passes. `identityIsCurrent` is byte-identical to main's again (full `ContentRevision`
  equality, `extent` restored).
- `normalizedMtime` is applied at exactly one site — the `SessionMetaRow` write. Lines 583
  and 589 (`session_search`, `session_tool_io`) still carry the millisecond identity
  revision, which is required: `sessionSearchIdentityStatesByID` reads `session_search.mtime`
  back *as* `updatedMillis`. `upsertSessionMeta` has one callsite, so the fix is total.
- `files.mtime` was never contaminated — `upsertFile` takes `file.mtime` (the physical stat),
  never `file.searchMtime`. The defect really was confined to `session_meta.mtime`.
- Migration `session_meta_mtime_seconds_v1` is the source-agnostic in-place
  `UPDATE session_meta SET mtime = mtime / 1000 WHERE mtime >= 1000000000000;`.
  Threshold is safe in both directions: seconds reach 1e12 in the year 33658, and ms values
  below 1e12 predate 2001-09-09.
- The PR's new migration test pins both directions — opencode+hermes ms rows converted,
  opencode+claude seconds rows untouched, all four table counts unchanged, `session_search`
  revisions still ms, and `findSessionsNeedingDayUpdate` returning exactly the two migrated
  sessions and nothing for claude. Stronger than what the review asked for.

**Unverified:**
- CI has not yet reported on the merge commit. It is expected to fail on exactly the two
  colour-golden tests in hazard 1 and nothing else.

**Decided / don't redo:**
- **The reported symptom was never reproducible, and that is settled.** Every consumer reads
  `COALESCE(end_ts, mtime)` and `end_ts` is non-null in all 5364 rows, so `mtime` is never
  reached; `fetchSessionMeta` has no production callers; `session_days.meta_mtime` is a
  change-detection token and scale-agnostic. This is a latent unit inconsistency worth
  fixing, **not** user-visible misdating. The author has removed that claim from the PR text.
- **Scope is opencode + hermes + devin, not opencode alone.** `parseFullByIdentity` and
  `searchUsesIdentityAtURL` are non-nil for exactly those three. Revision 1's migration was
  scoped to `["opencode"]`, which would have stranded the other two permanently.
- **A `DELETE`-based migration was rejected** in favour of the in-place `UPDATE`: no
  re-ingest, no window where sessions vanish from the list, the corpus is preserved by
  construction rather than by test, and it repairs sources that are currently *disabled*
  (the refresh loop is gated on `isAgentEnabled`, so deleted rows would not be rebuilt).
- **Revision 1's "legacy detection" clause was a tautology** — `normalizedMtime(v) == v ||
  v >= 1_000_000_000_000` is true for every `Int64`; 0 falses over 200,009 values including
  both boundaries and `Int64.min`/`.max`. Removed, not repaired.
- **The fork-PR approval policy is now `first_time_contributors_new_to_github`** (was
  GitHub's `first_time_contributors` default), so known contributors no longer wait on a
  click. The endpoint is undocumented in the obvious REST pages and was found by probing:
  `repos/{owner}/{repo}/actions/permissions/fork-pr-contributor-approval`. Accepted values:
  `first_time_contributors_new_to_github`, `first_time_contributors`,
  `all_external_contributors`. Three wrong guesses first: `fork-pr-workflows` → 404,
  `access` → 422 (private only), `fork-pr-workflows-private-repos` → 422 (public not allowed).

**Two hazards found along the way — both new, both worth acting on:**

1. **CI is red on `main`, and it is an OS-palette drift, not a regression.**
   `SessionSourceRegistryTests.testBrandAccentMatchesPinnedGoldens` and
   `testOtherAgentPillColorsMatchPinnedGoldens` fail on the GitHub runner (macOS 26) and
   pass locally (macOS 15.7.9). Only **antigravity** fails, in both tests, on component 0:
   expected `0.349020`, got `0.0`. Antigravity's brand accent is a passthrough to
   `NSColor.systemTeal`, and Apple changed `systemTeal` in macOS 26. Confirmed by resolving
   it directly: local aqua = `0.349020 0.678431 0.768627`, exactly the pinned golden.
   OpenCode passes because `systemPurple` is unchanged. **The goldens pin Apple's system
   colors, so they are OS-version-dependent by construction** — the two rows that are
   passthroughs to system colors are the only fragile ones.

   **Resolved in `7a1b4e14`:** both now work like the other thirteen — a calibrated triple
   through `adaptiveBrand`, pill derived from the resolved brand accent. Each had *two*
   system dependencies, the `brandHue` and a separate `PillSpec(color: .teal/.purple)`,
   which is why both tests failed rather than one. The literals are not the goldens copied
   across: `.calibrated` is the calibrated RGB space, so each sRGB target was converted into
   it and round-tripped, leaving light mode byte-identical. Dark mode necessarily changes
   (one light value in, `adaptiveBrand`'s HSB derivation out instead of Apple's dark
   variant). `testSystemPassthroughSourcesAreExactlyAntigravityAndOpencode` was inverted to
   `testNoSourceUsesASystemPassthroughBrandHue` rather than deleted. Re-recording the
   goldens on macOS 26 was rejected — that only moves the breakage to the local machine.
   Still unproven on macOS 26 itself; CI is the proof.

2. **`xcodebuild test` mutates the real production index.** The test *host* is
   `AgentSessions.app`, and its normal startup opens
   `~/Library/Application Support/AgentSessions/index.db` before any per-test
   `IndexDBTestHooks.applicationSupportDirectoryProvider` redirect applies — 18 opens of the
   real path in a single full-suite log. Running the suite from the PR worktree therefore
   applied `session_meta_mtime_seconds_v1` to the live 699 MB database. Sanity-checked
   clean afterwards: 5364 rows, min mtime `1763585922`, max `1788225216`, zero rows below
   1e9 (no double division) and zero at or above 1e12 (repair complete), `end_ts` non-null
   in all 5364 so `COALESCE` behaviour is unchanged. Harmless here because the migration is
   the fix that is shipping anyway and is marker-guarded, but the general hazard is real:
   **any test run can migrate, or corrupt, the user's live index.**

**Key files:**
- `AgentSessions/Search/SearchIngestService.swift:77` — `searchMtime`, the shared root of the
  defect for all three identity sources.
- `AgentSessions/Indexing/DB.swift:896` — `sessionSearchIdentityStatesByID`, the reason
  `session_search.mtime` must stay on the millisecond scale.
- `.github/workflows/ci.yml` — the `test` job added in `5e4e59c7`, with a `Test count` step
  that reads the `.xcresult` bundle rather than stdout (stdout reports per-bundle totals).

**Next:**
1. Confirm CI goes green on macOS 26 now that the colour goldens no longer track Apple's
   palette. That is the only unproven half of `7a1b4e14`.
2. **Codex telemetry double-counts when `turn.completed` precedes `token_count`.** Landed
   knowingly in `1afdbcdf`, filed here rather than fixed. `CodexTelemetryAccumulator` skips
   `turn.completed` slices only while `sawCumulativeFamily` is still false, so the "cumulative
   family wins outright" rule holds only for the ordering its test happens to use. Reversing
   the two lines in `testBothFamiliesNeverDoubleCounted` yields exactly double — 200 vs 100
   fresh input, 20 vs 10 output. `usageFamilyConflict` flags the collision, but the slices,
   and any cost derived from them, are still inflated. Fix is either a second pass or
   discarding `turn.completed` slices in `finish()` when `sawCumulativeFamily`. Nothing calls
   the engine yet, so this is latent.
3. Consider hazard 2: redirect the app host's startup `IndexDB` under `XCTestConfiguration`
   so a test run can never touch the user's real database.

## 2026-08-31 14:37 · release-5-1-1 · 5.1.1 shipped, then hardened the release tooling
status: done

**State:** 5.1.1 is live and the owner confirmed it installs. Five shipped fixes had no
changelog entry until this session. The release then failed once on a false "DMG is
corrupted" error; that fix was reviewed, found to be buggy itself, and rewritten as a
shared helper.

**Verified:**
- `c32f61bf` on `main`, tree clean, nothing unpushed.
- GitHub release `v5.1.1` published 2026-08-31T21:00:46Z, not draft; assets
  `AgentSessions-5.1.1.dmg` (23,555,312 B) + `.sha256`. Remote tag → `75afd701`.
- `deploy verify 5.1.1`: 0 errors, 0 warnings. Appcast 5.1.1 / build 72, edSignature present.
- Suite **2448 pass / 3 skipped / 0 failures**, read from the `.xcresult` bundle. 186 Python
  tests pass. stdout said 2396 — the per-bundle trap `agents.md` documents.

**Unverified:**
- **The DMG detach guard has never fired in a real release.** The race did not recur on the
  retry, so it passed for the same reason 5.1 did — luck. The helper itself was tested
  directly (mounted, unmounted, missing dir, missing DMG, path with a space, `hdiutil`
  returning non-zero, all under `set -euo pipefail`). A run logging `==> Detaching stale
  mount` would settle it.
- Sparkle auto-update 5.1 → 5.1.1 and `brew upgrade` were not exercised.

**Decided / don't redo:**
- **"5.15" resolved to 5.1.1**, not 5.1.5 — `bump` only does major/minor/patch. Owner
  rejected 5.2 despite two real features; copy leads on the fix weight instead.
- **Site meta descriptions stay de-versioned.** The deploy skill demanded a version string
  there and the 2026-08-29 SEO work had removed it; the skill was wrong and is now fixed in
  all three places it said so. Do not re-add a version to those tags.
- **Test count warns, never blocks** (owner call). A surprise release halt costs more than
  the check saves — but a deleted suite still exits 0, so the warning must actually be read.
- **Two fixes are deliberately absent from the changelog**: the `MainActor.assumeIsolated`
  trap (`e27ea63b`) and the Antigravity discovery race (`dd10c1b5`) were both introduced
  inside this cycle, so no released version carried them.
- **`hdiutil verify` needs an exclusive handle.** "Resource temporarily unavailable" means
  the image is mounted, not damaged. Both call sites now detach first.

**Key files:**
- `tools/release/dmg-verify.sh` — new, sourced by both the build script and the deploy smoke
  test. The earlier inline version ended in a pipeline and could itself abort the release
  under `set -e`, and matched the image path on awk `$3` (breaks on any path with a space).
- `tools/release/test-count-baseline.txt` — holds `2448`. Update it in the same release that
  legitimately changes the count.

**Next:**
1. Four Sendable warnings are filed in `docs/backlog.md` (Agent Source Plumbing). Only the
   new one is a safe one-word `@Sendable`; the three older captures need their isolation
   decided, not annotated away.
2. `RepoHandover.md` is 1574 lines, past the ~1000 lint warn. Rotation needs its own request.

## 2026-08-31 11:54 · seo-discovery-and-qwen-outreach · Site SEO, IndexNow, Qwen listing + steward ask
status: in-progress

**State:** Site SEO work is shipped and live (4 commits pushed). All 24 URLs submitted to
Google (three days of the 11/day cap) and to IndexNow. Qwen listing PR and Q&A discussion are
both open upstream; the discussion got a substantive answer. A brief for the Qwen parser work
is written but unimplemented.

**Decided / don't redo:**
- **GSC sitemap is a dead end.** Tried resubmit, remove-and-re-add, and full XSD validation.
  File is provably valid (200, `application/xml`, no BOM, validates, all locs in scope). Google
  read it once on 8/29, failed, and hasn't re-fetched since. Stop working it — manual requests
  and IndexNow both bypass it.
- **Request-indexing quota is ~11 per property on a rolling ~24h window, NOT a midnight reset.**
  I claimed midnight twice and was wrong both times. Verify by attempting one request.
- **In `QwenLM/qwen-code`, listing issues rot and docs PRs merge fast** (#8629 open 24d, #9294
  13d; #8710 merged in 32 min). File the issue for the CONTRIBUTING rule, then send the PR.
- **Never overclaim their triage bot.** Its "accept for exploration ✅" is automation, not a
  maintainer decision. Disclosing self-authorship is what the bot thanked us for.
- **Third-party READMEs override our LINK_TAGGING rule** — match the host repo's convention
  (plain repo URL), accept the attribution loss.

**Key files:**
- `docs/superpowers/plans/2026-08-31-qwen-0.22-format-brief.md` — self-contained brief for the
  Qwen work; 4 tasks, evidence-tiered. Unimplemented.
- `scripts/indexnow_submit.py` — re-run after publishing anything. Key file is
  `docs/563a54b780ff51acf6824e405649d31c.txt`; deleting it revokes submission.
- `scripts/check_docs_publish.py` — new CI gate; blocks root `docs/*.md` leaks and off-site links.

**Next:**
1. Hand the Qwen brief to a fresh session (Task 1, the `QWEN_HOME` fallback, is a real bug).
2. Watch [PR #10578](https://github.com/QwenLM/qwen-code/pull/10578) — 0 findings, awaiting a
   human. Give it a few days before nudging.
3. Ask Johannes on [discussion #10579](https://github.com/QwenLM/qwen-code/discussions/10579)
   for a real 0.22.x transcript — it unblocks the whole Tier B list.
4. Re-check GSC indexing in a few days; nothing from the 24 requests has been crawled yet.

## 2026-08-31 09:59 · runway-claude-pricing · Cache-write TTL + fast-mode pricing
status: done

**State:** Shipped and pushed — `c1dcb058` on `main`. Suite **2436 pass / 3 skipped / 0
failures**; 13 tests added, none removed. The Claude `$` view was 16.6% under because every
cache write was charged the 5-minute 1.25x rate; 1-hour writes now price at 2x input.

**Decided / don't redo:**
- **The `cache_creation` sub-object REPLACES the flat total, never adds to it.** Real records
  carry both `cache_creation_input_tokens: N` and `cache_creation: {5m, 1h}` summing to that
  same N — reading both doubles the bill. Flat stays the fallback; 12 of 156 records in a
  sampled transcript have no sub-object.
- **Fast mode is a whole second rate set, not a 2x multiplier.** Output is 2x only by
  coincidence of the current price list; cache multipliers are defined off the *fast* $10
  input base. Only `claude-opus-5` / `claude-opus-4-8` carry `fast`, so a 4.6/4.7 record
  reporting fast drops out of `$` rather than billing double. Gate on observed
  `usage.speed` (confirmed at `message.usage.speed`), never the model name.
- **Fast cache rates are derived, not published** — Anthropic documents only $10/$50. Latent:
  `speed` is `"standard"` in every local record.
- **Scope was widened past the backlog entry deliberately** — the weekly calibration ledger and
  the Claude branch of the weekly bootstrap price the same tokens. Leaving them would carry two
  different Claude dollar levels in one app, and `dollarsPerHour` weights weekly `%/h`.

**Key files:**
- `AgentSessions/ClaudeStatus/ClaudeRunwayLogIO.swift` — `cacheCreation(usage:)`, the single
  shared TTL resolution. Runway and bootstrap must both use it or they silently drift.
- `docs/prices.json` + `RunwayPriceTable.bundledJSON` — must stay identical with `updated`
  advanced together; pinned by `testServedManifestMatchesTheBundledTable`.

**Next:**
1. Close the two `docs/backlog.md` entries against `c1dcb058` — still marked `open · sev: high`.
2. Eight uncommitted files in the tree are **not mine** (`Stage0GoldenFixturesTests.swift`,
   `agent_watch.py`, 2 stage0 fixtures, 3 `docs/agent-support`/tracking files, this file).
   Commit with explicit paths.

## 2026-08-30 22:43 · claude-search-ingest · Claude search corpus frozen since Aug 21
status: done

**State:** Shipped and pushed — `c11842db`, `f49df430`, `3e3859b6`, `e27ea63b` on `main`.
Suite **2420 pass / 3 skipped / 0 failures**. Claude corpus backfilled 2808 → 3068 rows,
**0 unindexed**; updated users self-heal on first launch, no re-index needed.

**Decided / don't redo:**
- **The session list was never broken.** `session_meta` stayed current the whole time because
  the core indexer writes it directly via `upsertSessionMetaCore`. Only `session_search`/FTS
  froze (Aug 21 12:11). Symptom = Claude sessions visible but unsearchable. Don't chase the
  list or discovery — check `session_search` vs `session_meta` coverage first.
- **Root cause:** `ClaudeSessionIndexer.refresh()` published `isIndexing` inside
  `publishAfterCurrentUpdate`. `performProviderRefresh` polls `currentIsIndexing()` right
  after `refresh()` returns, so the poll read `false`, the wait loop exited after **zero**
  iterations, and the kick ran against the pre-refresh list — empty at launch, and identical
  across the monitor path's before/after fingerprints, which suppressed the kick outright.
  The corpus could only advance on a manual refresh that happened to land after the list
  populated. Claude was the only indexer that deferred the flag.
- **The contract is now documented on `ProviderHandle.refresh`** — it binds all 15 providers
  and fails silently. Executable assertion is deliberately Claude-only: looping it over
  `allCases` would run 15 real refreshes against 15 real discovery roots per suite run.
- **Don't use `MainActor.assumeIsolated` for the probe-cleanup sink.** Tried it; it's a
  precondition guarded only by conventions nothing type-checks (`.receive(on:)` + the poster's
  own main-thread hop), so it trades a thread-safety question for a crash. `Task { @MainActor in }`.
- **`IndexDB()` has no test seam of its own** — it opens the real 700MB index and is NOT
  scoped by `claudeSessionsRootOverride` (that only bounds filesystem discovery). Use
  `IndexDBTestHooks.applicationSupportDirectoryProvider`.
- **Reading test counts: pin the newest `.xcresult`.** `clean test` leaves old bundles behind
  and `Run-*.xcresult` hands `xcresulttool` the oldest alphabetically. Cost an hour of chasing
  a phantom count drop. Use `ls -1d … | sort | tail -1`.

**Key files:**
- `AgentSessions/Services/ClaudeSessionIndexer.swift` — sync state block, `@MainActor refresh()`
- `AgentSessions/Services/UnifiedSessionIndexer.swift:130` — the contract, on `ProviderHandle.refresh`
- `AgentSessionsTests/SessionProviderCatalogTests.swift` — both tests + `withSandboxedClaudeEnvironment`

**Next:**
1. **Claude cache writes are billed at the 5-minute rate but are 100% 1-hour** — measured
   16.6% understatement of Claude spend in the `$` view, live today. Backlog entry in
   `docs/backlog.md` has the fix shape. Highest-value follow-up.
2. Fast-mode `usage.speed` doubles Opus rates and nothing reads it — latent, can wait.

## 2026-08-30 16:40 · weekly-quota-calibration · Account-scope completeness pass
status: in-progress

**State:** Uncommitted, on top of `cb296eaf`. Suite **2352 pass / 3 skipped / 0 failures**,
build clean. Second Codex review returned NO-SHIP on `cb296eaf` for incomplete account-scope
protection; five findings accepted and fixed, one citation corrected, one doc claim rejected.

**Decided / don't redo:**
- **The midpoint belongs to the measurement, not to a code path.** It lived only in
  `freshenedBootstrapRatio`, so a carried-over bootstrap served the raw floor while a
  current-window one served the midpoint. Now `calibratedPercentPointsPerDollar`.
  `percentPointsPerDollar` is kept as the VALIDITY test (nil when dollars/used <= 0).
- **Claude was claiming `hasExactPercent: true`** in `ClaudeUsageModel`, which dropped its
  acceptance floor to 0.25pp on an integer-quantized source. Now `false`. The old comment
  asserting a "FRACTIONAL weekly percent" was simply wrong.
- **`restored` holds full defaults keys**, so `restored.remove(provider)` removed nothing —
  A -> B -> A skipped A's restore. Now filtered by key prefix.
- **A scan can outlive its account.** Results carry a scope generation captured at dispatch;
  a mismatched completion is discarded. The dictionaries are keyed by provider, so nothing
  else would have stopped it.
- **Bootstraps are stamped** with `priceRevision` + `limitShape`; incompatible ones are not
  restored or migrated. Unstamped legacy records are still accepted on purpose — rejecting
  them would throw away the completed windows this cache exists to keep.
- **A provider-level Boolean cannot test a retry.** `dispatchedScans` is now a count; the
  retry test asserts 1 then 2. This is the same defect class as the `/nonexistent` test.
- **The 3.6x cross-provider figure was not midpoint-consistent.** Floors give 3.61x, midpoints
  give 4.03x, and the app serves midpoints. Documented as a 3.6-4.0x snapshot with the Codex
  numerator's +/-12% quantization band, not as a constant.
- **DSH archive capability: the review's cited URL 404s, but the claim is right.** Real source
  is `.agents/notes/implemented/feature/2026-07-31-session-archive-global-set.md` in
  deepseek-ai/deepseek-harness: `workspace.archiveSession` writes `archivedSessionIds` and the
  session log is retained. DSH ships no unarchive surface — the AS gap-fill case. PREP's
  "Archived history: none" was wrong and is now "investigate".
- **DSH resume is undecided, not `dsh --resume=<id>`.** Upstream CLI README shows
  `dsh --profile tui --resume <id>` and labels it a hypothetical example. Verified by fetch.

**Key files:**
- `AgentSessions/CodexStatus/WeeklyQuotaBootstrap.swift` — `calibratedPercentPointsPerDollar`,
  `isCompatible`, `priceRevision`/`limitShape` stamps
- `AgentSessions/CodexStatus/WeeklyQuotaCalibration.swift` — `scopeGenerations`, prefix-filtered
  `restored`, compatibility filtering in restore + migration
- `AgentSessions/ClaudeStatus/ClaudeUsageModel.swift` — `hasExactPercent: false`, `limitShape`

**Next:**
1. Owner to review; nothing committed. `main` is 4 ahead of origin, unpushed.
2. Codex's carry-over slot still holds the current window only (4pp) — no completed Codex
   window is cached. Restate the cross-provider figure once there is one.
3. Claude's bootstrap still persists under the literal scope `unscoped`; two Claude accounts
   on one machine would share the slot. Needs an account identifier to fix properly.

## 2026-08-30 15:12 · weekly-quota-calibration · Bootstrap cache fixes from external review
status: superseded-by:2026-08-30 16:40

**State:** Uncommitted on `main`. Suite **2349 pass / 3 skipped / 0 failures**, build clean
(the two optional-interpolation warnings in `CodexStatusService` are fixed). Codex ran three
reviews of `792161fe` + the uncommitted age-trigger patch; findings verified one by one, five
accepted and one rejected on evidence. Live app relaunched and the fix confirmed working.

**Decided / don't redo:**
- **Claude quantizes weekly percent to whole points, same as Codex.** Fetched the live payload:
  `five_hour.utilization 27.0`, `seven_day.utilization 11.0`, `limits[].percent: 27` (literal
  JSON integer). `weeklyUsedRatio` is a `Double` only because the normalizer divides by 100.
  The `+0.5` midpoint is CORRECT for both providers — the review's claim that Claude is exact
  and wrongly midpointed is **rejected**. Do not remove it.
- **Root cause of the Claude understatement: restore read only two keys** (the carry-over slot
  and the current anchor's cache), so a completed week already on disk was never seen. Live:
  77pp/$1239.62 = 0.0621 pp/$ ignored in favour of 7pp/$142.71 = 0.0491. Fixed by sweeping every
  `quotaMeter.weeklyBootstrap.<provider>.<scope>.*` key once per process. Confirmed live —
  `BOOTSTRAP MIGRATED provider=claude used=77.0pp ppPerDollar=0.062115…` at 21:59:13Z, and the
  persisted best slot now reads 0.06212.
- My earlier claim to the owner that "Claude can only be fixed prospectively" was **wrong**; the
  measurement was already captured and merely unread.
- **Anchors record scan SUCCESSES, never dispatches.** Marking on dispatch meant every failure
  path retired that refresh bucket permanently, plus a startup dead zone (0pp is rejected by the
  scanner, and 0/1/2pp share a bucket, so nothing retried until 3pp). Failures back off 10 min.
- **Freshening must not cross a window boundary.** It pairs the current reported percent with a
  stored denominator, and the stored one may be a carried-over previous week.
- A test that scans `/nonexistent` and asserts only that a scan launched proves nothing — that
  scan MUST fail. Dispatch and success are now separate test observations.
- Cross-provider answer for the owner: Codex burns ~**3.6x** more weekly quota per
  API-equivalent dollar than Claude on the same $100/mo tier. Real, not an artifact — both
  windows ran 93–98% cache reads. The app previously showed ~6x because Claude read 27% low and
  Codex ~32% high.

**Key files:**
- `AgentSessions/CodexStatus/WeeklyQuotaCalibration.swift` — `migrateHistoricalBootstraps`,
  anchor guard in `freshenedBootstrapRatio`, success-only `scannedAnchors` + `scanCooldownUntil`,
  scope-change clearing
- `AgentSessionsTests/WeeklyQuotaCalibrationTests.swift` — new `WeeklyQuotaBootstrapCacheTests`
  (7 tests). Fixture gotcha: the scanner requires `windowStart < now` and turns `at <= now`, so a
  fixture turn must sit strictly inside the elapsed part of the window.
- `docs/superpowers/plans/2026-08-29-weekly-quota-calibration-SPEC.md` — §4, §7, §8, §9 updated;
  the "agree within quantization" claim is withdrawn (the two Claude windows differ by 26%).

**Next:**
1. Owner to review and say whether to commit — nothing is committed or pushed.
2. Codex's carry-over slot still holds only the current window (4pp/$13.56). It will improve as
   the week accrues now that the growth and age triggers both work; no completed Codex window is
   cached to migrate.
3. Open by design: the ~30s sampling window makes displayed rates spiky (9x on Codex, 3x on
   Claude vs a 20-min average); `#if DEBUG` logging to `/tmp/agentsessions-wkcal.log` retained.
4. Known gap, not fixed: Claude's bootstrap persists under the literal scope `unscoped`, so two
   Claude accounts on one machine would share the slot.

## 2026-08-30 13:43 · weekly-quota-calibration · Wk shows estimated per-session weekly burn
status: superseded-by:2026-08-30 15:12

**State:** Committed `792161fe` (15 files, +3125/-122), suite 2340 green, Release relaunched.
Not pushed. Spec rewritten to match what shipped:
`docs/superpowers/plans/2026-08-29-weekly-quota-calibration-SPEC.md`.

**Decided / don't redo:**
- Waiting for a live quota tick cannot produce a first number: Codex weekly percent is
  integer-only, so the smallest drop is 1pp of a *weekly* quota (~12h). Verified across every
  local transcript — there is no fractional weekly percent hiding anywhere.
- The conversion comes from history instead: Codex `token_count` lines carry `rate_limits`
  beside their own token usage, so a transcript is a full quota trace.
- The 5h-window bridge is a dead end: the 5h:weekly quota ratio is only observable by watching
  a weekly tick, i.e. the bottleneck being avoided.
- Search BOTH `primary` and `secondary` slots by declared length. The 5h window is
  plan-dependent (Plus has it, Pro-lite does not), so weekly moves slots per plan.
- Trust the largest numerator, not the newest window — a 2pp sliver swung 2.6x inside one
  integer quantum. This is also what carries the conversion across a weekly reset.
- Do NOT test against `WeeklyQuotaCalibrationStore.shared`; use `makeForTesting()`. It carries
  a launch timestamp from whenever the first test touched it, so budget assertions pass alone
  and fail in the suite.
- Hand-rolled byte matching in the scanner was tried and is ~1 MB/s — use stdlib
  `String(decoding:)` + `split` + `contains`.

**Key files:**
- `AgentSessions/CodexStatus/WeeklyQuotaCalibration.swift` — tracker, ledger, store, resolution order
- `AgentSessions/CodexStatus/WeeklyQuotaBootstrap.swift` — historical scanners (Codex + Claude)
- `AgentSessions/Views/AgentCockpitHUDView.swift` — formatter, `RunwayLoadBarFill`, clock

**Next:**
1. Push when ready — nothing is pushed.
2. Open: per-session rates use a ~30s sampling window, so they stay spikier than a weekly
   quantity warrants; the 150s hold masks it rather than fixing it.
3. Codex weekly path was never live-profiled with an *active* Codex session — every live
   verification ran against Claude. Same code path, unit-tested, but weaker evidence.
4. `#if DEBUG` logging to `/tmp/agentsessions-wkcal.log` is still in (no-op in Release).

## 2026-08-29 22:03 · rollout-blog-fixes · Rollout #3 corrected, CTAs tagged, #4 retracted and replaced
status: done

**State:** Six commits pushed to `main` (`0b9a0ee1`, `88f38896`, `6dceeae5`, `e828234a`,
`3c8dfad4`, `43840697`), CI and Pages green, blog verified live. All blog work finished and
nothing of mine is uncommitted. Also pushed a parallel session's `f73a57ab` onboarding commit
at the owner's request; their weekly-quota SPECs remain untracked and untouched.

**Decided / don't redo:**
- **Rollout #3 had shipped with leaked tool markup** (`</content></invoke>`) rendering on the
  public page since 2026-07-17, plus three false claims. All fixed. The worst: we claimed
  Agent Sessions lists archived OpenCode rows — `OpenCodeSqliteReader` filters
  `WHERE time_archived IS NULL` and `SessionParserTests.swift:3029` pins the opposite.
- **Rollout #4 was written, published, and retracted the same day.** It duplicated 07-11 and
  07-14 and had no hook. Do not rewrite it in that shape; post-mortem in `GROWTH_ANGLES.md`.
- **The "read-only hides WAL rows" belief is FALSE**, and the FIRST correction was wrong too
  — this cost two rounds. Final measured rule: **the `-wal`'s presence is necessary and
  sufficient**; the `-shm` is neither and directory writability is irrelevant. A read-only
  reader that cannot reach the log fails LOUDLY (error 14, at first query — SQLite opens
  lazily). Only `immutable=1` and a read-WRITE open of a bare `.db` copy answer silently
  wrong. The published post asserted the `-shm` mechanism and was corrected in `43840697`.
  Its embedded repro had the same bug shape: one copy probed read-write then read-only, and
  the read-write open created the empty `-wal` that let the read-only probe pass.
- **`{% post_url %}` omits the baseurl** — six cross-post links were 404ing live. Now wrapped
  in `{{ site.baseurl }}`. Never use bare `post_url` in a link.
- Owner's read on the new post: "very niche… nothing special." Published on that basis;
  expect a modest SEO floor. It is the best HN candidate under the parked-HN rule.

**Key files:**
- `Marketing/STATUS.md` + `GROWTH_ANGLES.md` — full post-mortem, the two repeatable lessons,
  and the corrected Discord drafts (owner posts; draft B's plug was removed as a judgment call).
- `docs/_posts/2026-08-29-sqlite-wal-missing-rows.md` — the live replacement post.

**Next:**
1. **Hermes indexes zero sessions** — still true, still unexplained. My "read-only open fails"
   diagnosis was WRONG (the `-wal` was merely absent at measurement time; with sidecars present
   the read-only open works and returns 36 tables). Deferred by the owner; a corrected task chip
   is queued. Cheapest first check: whether the Hermes source is simply disabled/unavailable,
   in which case zero rows is correct behaviour and there is no bug.
2. Owner to re-read the two Discord drafts before posting either.
3. Done: `docs/guides/index.html` had the same baseurl-less link (it was already committed and
   live, not untracked as I first said); fixed and pushed in `3c8dfad4`. The built site now has
   zero baseurl-less internal links.
4. Unrelated and still open from the previous handover: ship 5.1.1.

## 2026-08-28 19:36 · scoped-weekly-and-patch-fixes · Claude scoped weekly limit + 5.1.1 fix batch, all pushed
status: in-progress

**State:** 15 commits pushed to `main` (`0a81ad41..b7344f93`), CI and Pages both green, tree
clean. Suite 2275/0. App running from `.deriveddata-run`. The 5.1.1 release itself has NOT
been done — only the fixes that will go in it.

**Decided / don't redo:**
- **Droid is unsupported until a steward exists.** Its Preferences pane stays out of the
  sidebar (correct as-is), and `defaultEnabled` moved `.always` → `.whenAvailable` so it is
  off for anyone without it. Droid keeps its on/off row in Settings → General.
- **Fable (Claude model-scoped weekly) placement is settled.** `Wk:` in the compact QM row
  stays the all-models figure at ALL times — non-negotiable. Fable is an on-demand line under
  the Claude provider row, gated on `showsChrome`, mirroring Codex's reset-credits line.
  **Do not put it in the provider row** — that was tried, changed shared layout code for both
  providers, and was rejected.
- QM right-click → `demandRevealed` → `resolvedShowsCompactToolbar` → passed on as
  `showsChrome` into `HUDLimitsRowsPanel`, which gates the extra per-provider rows. It is NOT
  toolbar-only; I asserted that twice and was wrong both times.
- Fable threshold is **70% REMAINING** (not 70% used — opposite readings). Pinned by
  `ScopedWeeklyWindowVisibilityTests` because it was implemented backwards once.
- A real Claude usage payload is readable at `/tmp/claude/statusline-usage-cache.json` — use
  it rather than building to a quoted shape. `seven_day_opus`/`seven_day_sonnet` are null on a
  current account; the scoped window only exists in the `limits` array.
- The `growth-1k-stars` entry below says its docs are uncommitted — they are committed now
  (`232575a7`), as is its handover (`fd9e9a90`).

**Key files:**
- `docs/superpowers/plans/2026-08-28-codex-usage-cooldown-PROMPT.md` — ready-to-paste prompt
  for the Codex cooldown lockout, full automated testing expected of that session.
- `docs/CHANGELOG.md` `[Unreleased]` — four user-visible entries, ready for the bump.

**Next:**
1. Ship 5.1.1 (patch, not minor — bug fixes only; never `X.Y.0`): README download links (2),
   `docs/index.html` button + label + the 3 meta descriptions. WhatsNewCatalog needs nothing —
   lookups key on major.minor, so 5.1.1 reuses the existing 5.1 rows.
2. Then `deploy bump patch` → `git push origin main` → `deploy release 5.1.1` → `verify`. QA
   runs automatically; the manual smoke §3–4 GO/NO-GO is the owner's.
3. Hand the cooldown prompt to a separate session.
4. Open backlog candidates for 5.2, in order: Qwen/Kimi self-reported token usage (needs a
   token dimension in Analytics, which has none today); registry follow-ups 1 and 5.

## 2026-08-28 12:33 · growth-1k-stars · 5.1 shipped; growth work fanned out, docs uncommitted
status: in-progress

**State:** 5.1 released 2026-08-27 22:28Z (tag `v5.1`), 819 stars. Three growth workstreams
ran as subagents; all output is in the working tree, **nothing committed**. Full suite green
at 2262 / 0 failures.

**Decided / don't redo:**
- **Star goal is 1,000 by END OF 2026**, not 2026-09-01. At ~71/mo that lands ~mid-November —
  do not tell the owner he is behind. Memory corrected.
- **Social does not move stars** (measured: 5-day campaign left the rate at ~2.6/day). Google
  is the #1 referrer, one ecosystem listing is #2. Growth spend goes to SEO guides + listings.
- **Guide download buttons point at the site, never a versioned DMG.** All 8 now use
  `?campaign=guide&ref=<slug>`; hardcoding a version is what rotted them to v3.9.3.
- **The OpenCode PR was NOT just a template problem** — #37446 died to compliance in 2h,
  #37567 died 32 days later to a repo-wide sweep that closes any PR with <2 reactions. A
  third fresh PR would meet the same fate. Reopen-request on #37567 is the cheap path.
- **Antigravity sessions-root override moves the markdown brain store only.** The two roots
  are siblings with different names; one path cannot move both, and availability/presence
  already key off `sessionsRoot()` alone. Preferences copy now says so.
- The in-app star ask **already exists** (25 sessions or 30 days) — STATUS.md's "highest-leverage
  open item" is closed.
- STATUS.md's "3% star-per-download, starring is broken" finding is probably meaningless:
  downloads include Sparkle auto-updates from existing users.

**Key files:**
- `Marketing/PROMPT_OPENCODE_PR.md`, `Marketing/PROMPT_LISTINGS.md` — self-contained session
  prompts, ready to paste, both gated on owner approval before anything is posted.
- `docs/guides/{copilot-cli,antigravity-cli}-local-history.html` — new, wired into
  `docs/index.html` + README.
- `AgentSessionsTests/AntigravitySessionsRootOverrideTests.swift` — 5 tests; the enablement key
  is `AgentEnabledAntigravity`, NOT `IncludeAntigravitySessions`, or `refresh()` early-returns.

**Next:**
1. Commit the uncommitted work — docs/guides, the Antigravity override fix, and the parallel
   session's Copilot `|-` title fix are three separable commits.
2. Owner call on OpenCode: reopen #37567 vs new PR. Then run `PROMPT_OPENCODE_PR.md`.
3. Owner go on listings, one target at a time: awesome-mac first, then QwenLM, then 0xNyk.
4. Flag for owner: `rohitg00/awesome-claude-code-toolkit` publicly claims we support Gemini
   CLI (false), plus stale stars and a retired feature.
5. #57 (Grok build, rodion-m) still silent since 2026-08-18.

## 2026-08-27 20:40 · pr63-merged-stewards-fixed · main synced, 5.1 ready to bump
status: superseded-by:2026-08-28

**State:** origin/main == local main at `7caca3e0`. PR #63 MERGED (merge commit `3c8ac9f8`).
Suite **2252 passed / 0 failed / 3 skipped**. Nothing uncommitted. Next action is the release
itself: bump 5.0.2/build 70 → 5.1, `deploy qa`, deploy on GO.

**#63 would have merged RED — caught pre-merge, don't lose this:**
`StewardAskEligibility.stewardlessAgents` is compiled in, and
`testCompiledListMatchesStewardsMarkdown` asserts **exact set equality** with the
`steward wanted` rows of `STEWARDS.md`. #63 flipped Devin's row to `@thedavidweng` and touched
no Swift, so the sets went 12 vs 11 and the test fails. Proven before merging by parsing both.
**Any future steward signup must change the markdown row AND the compiled list together.**
Fixed in `7caca3e0`, which also gave fx its steward row and repaired the README status table —
it still had Devin as `Steward wanted` and **no fx row at all** (fx shipped as the fifteenth
source and was never added).

**Verified, so nobody re-litigates it:**
- CHANGELOG overlap between the runway commit and #63 was a non-issue: `git merge-tree
  --write-tree main FETCH_HEAD` came back CLEAN against *local* main, the merged Unreleased
  section is Highlights → Features → Bug Fixes (Bug Fixes last, which the linter requires), and
  rendering it as 5.1 through `sparkle_release_notes.py --lint` exits **0**. Release notes are
  ready as they stand.
- Merged locally rather than with the GitHub button specifically so origin/main never held the
  red state between the merge and the steward fix. GitHub still attributed the PR correctly.

**Next:** bump to 5.1 / build 71, `deploy qa`, deploy on GO. Non-blocking follow-ups unchanged:
refresh `Resources/Fixtures/stage0/agents/fx/small/*` to 0.0.5 shape, document the fx
`InvalidSessionFormat`-still-browsable quirk, #57 (Grok build) still silent, and
@thedavidweng owes nothing — the screenshot ask on #63 is optional and declinable.

## 2026-08-27 18:10 · release-5.1-gate-closed · QA in, gate closed, 5.1 unblocked
status: in-progress

**State:** @thedavidweng delivered the nine-point QA on 2026-08-27 (comments 5433779336 +
5434043335). **Devin 9/9 — resume verified end-to-end** (`devin --resume stump-zebu -p`,
assistant reply, exit 0, authenticated 3000.5.20, 247-visible/253-row store). **fx 8/9** —
`expect` of `fx --resume <id>` reaches `UnableToReadTerminalSize`, which proves flag parsed and
session id resolved; only a TTY is missing. #62 and #60 both **closed** (#60 ticked 19/19).
The blocking rule of 2026-08-24 is **satisfied**, not waived. Release is unblocked pending #63.

**Decided:**
- **Gate closed on 9/9 Devin + 8/9 fx.** A missing TTY is the harness, not the format or the
  command we build; nothing further would be learned by driving it to a prompt.
- **fx stewardship given to @thedavidweng** (he offered and left it to the owner); he keeps
  Devin too. #63 already flips Devin in STEWARDS.md — the fx row still needs setting, either by
  him in #63 or by us after merge.
- **Screenshot REQUESTED from him** — I first declined it on his behalf ("promo assets are the
  owner's job"), which inverted D2 and the whole premise of the program: the owner installs no
  further agent harnesses, so a real Devin/fx screenshot can ONLY come from a steward. Reversed
  same day; #62 comment edited and the ask reposted on #63 (edits don't notify). Framed per D2 —
  optional, declinable, credited, he picks what's on screen. **Do not re-decline this.**
- **Watcher `trig_01C3hyjVM4AjMziMHuDW5yeD` DISABLED** — it watched for a QA report that has
  arrived. Re-enable only with a new purpose.

**PR #63 review (`fix(agent-watch): include devin and fx …`) — sound, verified not trusted:**
Three real bugs in `scripts/agent_watch.py`, all confirmed by running the code:
1. `MATRIX_KEY_FOR_AGENT` lacked `"fx"`. Matrix key is `fx` (line 252), so `.get("fx")` resolves.
2. `verified_map` lacked devin and fx — `steward_check.py devin` reported `verified=unknown`.
3. The fx baseline arm checked `p.endswith("checkpoint.json")` against the *matrix string*, which
   carries a sidecar note — `"…/small/checkpoint.json (+ session.json, display.json)"`. Both fx
   fixtures have parentheticals, so the check failed for both and the baseline was **always
   empty**: `steward_check.py fx` had never once actually compared anything.
   Proven: `_baseline_type_keys_for_agent("fx", raw)` → `{}`; with his `split(" (")[0]` strip →
   9 buckets (session, tool_call, tool_result, tool_step, turn.{assistant,background_command,
   compacted_summary,interrupted}, user).

**Investigated and REFUTED — do not re-raise:** the strip makes the *deliberately malformed*
`fx/unsupported/checkpoint.json` pass the `endswith` check too (`filtered` only drops
`schema_drift` paths). Harmless: it fingerprints to `{"type_counts":{},"type_keys":{},
"parse_errors":1}` and `_merge_type_keys` skips empty `type_keys`, so it contributes nothing.
Also checked: no `sparkle_release_notes.py --lint` blocked words in any of the 22 added lines,
and the CHANGELOG bullets sit above `## [5.0.2]`, i.e. correctly in the unreleased section.

**Next:**
1. Merge #63 (add the fx STEWARDS row first, or set it after).
2. Bump 5.0.2/build 70 → 5.1, `deploy qa`, deploy on GO.
3. Optional, non-blocking: refresh `Resources/Fixtures/stage0/agents/fx/small/*` to the 0.0.5
   shape so weekly `unknown_keys` noise stops. `steward_check.py fx` currently reports additive
   `format_drift_detected` at 0.0.5 with no missing render path.
4. Document the fx quirk he found: a session fx itself calls `InvalidSessionFormat` (wants
   `fx session recover`) is still browsable in Agent Sessions, because the parser reads
   `checkpoint.json` directly instead of going through `fx session`.
5. #57 (Grok build, rodion-m) still silent since 2026-08-18.

## 2026-08-24 03:10 · bench-s4-gate · S4 gate merged and hardened; 5.1 still waits on #60 only
status: in-progress

**State:** Discussion #54 (thedavidweng, "session slimming") is answered and closed out into
one shipped thing: the **S4 · Superseded share** gate, bench v0.4, 20 gates. PR #61 merged as
`4c7dce6d`, then cold-reviewed *again* post-merge and fixed as `89aafa36` (pushed). Bench
python suite 23/23; `docs/_data/session_bench.yml` regenerates byte-identical from the
checked-in inputs; leaderboard ranks unchanged. Working tree clean apart from this file.
Release 5.1 is still content-complete and held on one thing only: @thedavidweng's #60 reply.

**Decided / don't redo:**
- **Reclamation is refused in every form**, including the narrow "archived + hash-verified →
  upstream to Trash". The app stays read-only on upstream session data; the hash cap therefore
  needs no lift. What #54 got instead: the S4 gate (done) + a read-only Analytics storage
  rollup (backlogged).
- **The gate is "final-state-lossless", not "provably lossless".** The qualifying OpenCode rule
  drops superseded-snapshot timestamps, which C1 rewards storing — as "provably lossless" the
  two gates would be unsatisfiable together. That wording is now in the checklist `desc`, the
  evidence strings, the receipt and the bench page; don't let "provably" creep back.
- **Codex scores S4 `not_run`, not `fail`.** Its measured waste lives in
  `~/.codex/sqlite/logs_2.sqlite` (a tracing/logs store), not the rollout-JSONL session store
  the bench scores, and one `PRAGMA incremental_vacuum` on the *reader's own* machine would
  flip it with no vendor change. Waste outside the session store does not score.
- **No third review round on the bench work.** Round-2 fixes were prose + fail-closed guards,
  each covered by a test or by `test_matches_checked_in_data` (which pins the generated yml to
  evaluator output). Scores and ranks provably unchanged.
- `measurements-*.json` and `checklist-*.yml` are **hand-authored inputs**; only
  `docs/_data/session_bench.yml` is generated. Never hand-edit the yml.

**Traps this cost real time:**
- `PRAGMA freelist_count` divided by the main file's `st_size` is **unbounded** on a live WAL
  store — reproduced 75,200% and 150,300%. Denominator must be `PRAGMA page_count` from the
  same connection snapshot.
- `length(data)` in SQLite counts *characters*; bytes need `LENGTH(CAST(data AS BLOB))`.
- The collapse extractor now **fails closed** when the filter matches no rows, instead of
  reporting a flattering 0%.
- My own fix commit shipped 5 defects that only the post-merge cold pass caught (stale "the two
  S4 fails", "provably lossless" surviving in 7 published cells, "nineteen gates" in the launch
  post, char-vs-byte receipt, a receipt number the changed extractor no longer prints). The
  lesson from `feedback_fix_verification_is_not_review` held: review the *merged result* cold.

**Key files:** `scripts/session_bench/{measure.py,evaluate.py,checklist-2026-08-04.yml,
measurements-2026-08-04.json,receipts-2026-08-22-s4.md,test_measure.py,test_evaluate.py}`,
`docs/bench/index.md`, `docs/_posts/2026-08-07-session-bench-launch.md`.

**Watcher:** `trig_01C3hyjVM4AjMziMHuDW5yeD` — renamed **"Watcher: contributor QA for Devin + fx
(5.1 release blocker)"**, twice daily at `19 9,21 * * *` UTC (09:19 / 21:19 — dropped from
every 2h on 2026-08-25; a blocked release does not need 12 checks a day). Reads **#62 first** (the gate — it counts ticked
boxes per source, not just comments), then #60, #59 and #56 in case he replies where the
conversation already was; classifies per agent QA PASS / QA PARTIAL / QA FAIL / NOT QA, and
reports one of four **angle-bracket sentinels** on line 1 — `<<QA_REPORTED>>`,
`<<CONTRIBUTOR_REPLIED>>`, `<<NO_CHANGE>>`, `<<STILL_BLOCKED>>` — pushing on all but
`<<NO_CHANGE>>`. Bare English verdicts were tried twice and **failed twice**: runs emitted
`GATE ANSWERED — no. NO CHANGE` and `QA REPORTED status check: … this is a NO CHANGE result`,
both times the trigger word heading a sentence that meant the opposite. Don't go back to plain
words. The ship-as-is DEADLINE branch was **deleted**; a 2026-08-31 `STILL BLOCKED`
notice replaces it and is explicitly instructed never to suggest shipping. Routines are
server-side — this paragraph is the only record.

**RELEASE RULE CHANGED 2026-08-24 (owner):** *"we cant ship until devin and fx will get real
qa with real sessions from pr author."* 5.1 is **blocked**, not held. The earlier "hard stop
2026-08-26 → ship as-is" decision is **void — do not act on it.** Both new sources need the
`docs/CONTRIBUTING.md` §"Testing your source against your own sessions" nine-point pass run by
@thedavidweng against his real stores, resume included. Consequences: #60's status block still
says the resume item "does not block 5.1" and is now wrong on the public issue; **fx QA is
tracked nowhere at all** (#59 is merged, no open item); and @thedavidweng authored all three
PRs (#56, #59, #61), so one person owns every remaining gate.

**Nudge posted 2026-08-26** on #62 (`issuecomment-5432386879`) after three days of silence:
points out the gate went up as a NEW issue rather than a reply on a thread he was already in,
says partial answers count, and deliberately offers a graceful exit ("say so and I'll work out
another route") — a request that accepts a no gets answered faster than one that only accepts
a yes.

**Watcher gotcha, 2026-08-25:** a `RemoteTrigger update` returned `"enabled": false` and the
watcher would have silently stopped firing; re-enabled with `{"enabled": true}`. Two earlier
updates the same day returned `true` from near-identical bodies, so the cause is unconfirmed.
**`next_run_at` still shows a future time while disabled — read `enabled`, not the schedule,
after every routine edit.**

**Acted on the rule, 2026-08-24:**
- Opened **#62 "5.1 release gate: real-session QA for Devin and fx"** — the release gate and
  fx's first tracking home. Two nine-point checklists (one per source) transcribed from
  `docs/CONTRIBUTING.md`, @thedavidweng named as the one person who can close it, no deadline
  stated, plus an open call for any other Devin/fx user so it is not hostage to one volunteer.
  The @-mention in #62 is what notifies him — a body edit would not have.
- **Corrected #60's status block**: it said the resume item "does not block 5.1"; it now carries
  a dated correction saying it does, and points at #62. Verified 19 checkboxes before *and*
  after (the failure mode from the last edit), body grew only; the sole diff on read-back is a
  trailing newline GitHub appends. Pre-edit body kept at `scratchpad/60-pre.md`.
- Watcher rewritten to match — see below.

**Next:**
1. GitHub is quiet as of 2026-08-24 03:05Z — no #60 reply (last comment there is still mine,
   `IC_kwDOPzTAC88AAAABQS14hA`), nothing post-merge on #61, no new issues/PRs/discussion
   replies. Open items are exactly #60 and #57.
2. **On a #60 reply:** pass → drop the two "not yet confirmed end-to-end" hedges in
   `docs/CHANGELOG.md` (Devin + fx) and flip the STEWARDS/README rows if `steward_check.py
   devin` was run; fail → reword to actual behaviour. Either way: commit docs, bump
   5.0.2/build 70 → 5.1, `deploy qa`, deploy on GO.
3. ~~Hard stop 2026-08-26 — ship as-is.~~ **Void** — superseded by the blocking rule above.
4. #57 (Grok build, rodion-m) is 6 days silent after the contribute-or-evidence offer; nudge
   or stale-close, not a release blocker.
5. The external `github.com/jazzyalex/session-bench` mirror still needs its own v0.4 sync —
   the bench page calls it canonical, and until it syncs this repo's `scripts/session_bench/`
   is the current-version reference (the page says so).

## 2026-08-23 14:25 · steward-ask-card · Steward ask card shipped in 5.0.2
status: done

**State:** Shipped. The session list can ask a long-time user to steward an unstewarded agent
their own history shows they run. Live in 5.0.2 (`3d324207` + `29427ce9`, both ancestors of
`v5.0.2`); nothing of mine uncommitted. 49 steward tests green, including after the other
session added `.devin` and `.fx` to the list.

**Decided / don't redo:**
- **Not announced.** Owner's call: a card is not a feature. It sits under `### Maintenance`,
  which `sparkle_release_notes.py` drops, and it shipped as a patch (5.0.2), not a minor.
- The stewardless list is **compiled in, never fetched**. `StewardAskEligibilityTests` parses
  the `STEWARDS.md` table and fails the build on drift — that is what silently absorbed the
  Devin and fx rows correctly. Names there are the signup form's spelling, not `displayName`
  ("Cursor Agent", "GitHub Copilot CLI").
- Steward outranks contribute in the slot but is a **separate ask** — spending one does not
  spend the other.
- **Do not "fix" the round-end slot handoff with `didConsumeTopSlotAskThisLaunch`.** It is
  `@Published`, so writing it from `.onAppear` rebuilds the list and the card vanishes on the
  very launch it was shown. The non-publishing `didEndAnAskRoundThisLaunch` flag is the fix.
- `ImageRenderer` cannot rasterize `.buttonStyle(.link)` — those render as yellow slashed
  boxes. `.buttonStyle(.plain)` is fine. Only the width link buttons reserve is meaningful.

**Key files:**
- `AgentSessions/Onboarding/Models/StewardAskEligibility.swift` — the list, the 3-session bar,
  Qwen's queue jump.
- `AgentSessions/Onboarding/Views/OnboardingListTopSlot.swift` — `WrappingSlotCard` (shared by
  the steward and contribute cards, wraps actions under the text below 560pt),
  `TopSlotDebugOverride`, and a `#Preview` matrix at three pane widths.
- To see any card in the running app, no UserDefaults surgery:
  `open <built>.app --args -AgentSessionsDebugTopSlotCard qwen` (or `contribute`). Volatile
  argument domain, DEBUG-only, wired to no ask lifecycle.

**Next:** Nothing required. Two known, deliberate loose ends if ever wanted:
1. The four single-line cards (star, feedback, Quota Meter, What's New) still truncate their
   *titles* in a narrow pane. Cosmetic — their bodies are `lineLimit(1)` and degrade cleanly.
2. `paneWidth` defaults to 0 and 0 means wide, so a call site that forgets it silently gets
   the pre-fix squeezed layout.

## 2026-08-23 14:04 · release-5.1-two-agents · fx merged; 5.1 content-complete, release held
status: in-progress

**State:** Devin CLI and fx are both on `main` as the fourteenth and fifteenth sources. Suite
2245, 0 failures; everything pushed through `a8f2f4a3`. Issue #60 is 18/19. Version is still
5.0.2 / build 70 — the release is deliberately held (see below), not blocked.

**Decided / don't redo:**
- **Stewards own format checks, end-to-end resume runs AND promo screenshots.** The owner
  installs no further agent harnesses — this is a principle, not a cost question. Do not
  re-propose installing fx (it *is* freely obtainable via `fx login codex`; the answer is
  still no) or generating screenshots from fixtures.
- Release held ~3 days for @thedavidweng's reply. If he runs the two resume checks, both
  "not confirmed end to end" lines upgrade and the STEWARDS rows flip from `steward wanted`
  — a one-line edit each and a materially better release. Ship as-is if he goes quiet.
- `DevinCLIEnvironmentTests` was deferred to 5.1.1 by the plan, then written anyway (`1488c116`)
  since it was the last in-house item.
- **Never script the devin/fx conflict resolution again.** A resolver claimed "78 auto, 0
  manual" and silently ate closing braces, made a duplicate `"5.1"` dict key, and broke JSON.
  Only the compiler caught the brace damage.
- After any multi-source merge, diff **every line each side added vs the merge base against
  the result**. That is how `AgentUpdateService` was caught giving fx's reason for Devin —
  invisible to both the compiler and the suite.

**Key files:**
- `docs/superpowers/plans/2026-08-23-release-5.1-two-agents-PLAN.md` — the plan, with D1–D4
  recorded in §5 and a status banner marking §A–D done.
- `docs/CHANGELOG.md` — `[Unreleased]` is already curated into `### Highlights` + `### Features`;
  `tools/release/sparkle_release_notes.py` generates the Sparkle/GitHub notes from *this*, not
  the README. Preview with `--out-text --lint`.
- `AgentSessionsTests/DevinSqliteReaderTests.swift` — note `testMalformedChatMessage…`: SQLite
  raises malformed JSON as a runtime error, so every JSON call over `chat_message` needs a
  `json_valid` guard or one bad row reports the whole store unreadable.

**Next:**
1. Wait for @thedavidweng on [PR #59](https://github.com/jazzyalex/agent-sessions/pull/59)
   (comment `issuecomment-5387979809`): resume runs, stewardship for either agent, optional
   screenshot. All four asks are separately declinable.
2. Release 5.1: bump `MARKETING_VERSION` 5.0.2 → 5.1 and `CURRENT_PROJECT_VERSION` 70 → 71,
   run `deploy qa` for the stamp, then the deploy skill.
3. If he replies with resume results, update README + matrix + STEWARDS + CHANGELOG together —
   the same caveat appears on all four.
4. `docs/backlog.md` is the owner's own uncommitted work. Never stage it.

## 2026-08-21 14:42 · format-check-2026-08-21 · QA re-stamped after follow-up fixes
status: done

**State:** Release-ready. QA stamp written against HEAD `80b51b9b` (version 5.0.1, all five checks green), stamp head == HEAD, tree clean, `main` synced, 0 uncommitted. Five commits pushed `44d09021..80b51b9b`. All 12 agents at `unknown_types=[]` / `unknown_keys={}`.

**Decided / don't redo:**
- The QA stamp binds to an exact HEAD. Committing the handover invalidated the previous stamp and forced a re-run — commit everything FIRST, then `deploy qa` last.
- Both self-review findings are closed: matrix header refreshed to 5.0.1 / 2026-08-21 / `111df518` (it was stale in three ways — version, as_of, and a note claiming Qwen was not yet in a release ledger), and antigravity `truncated_fields` restored to the real `["content"]`.
- Redaction lesson: `truncated_fields` holds FIELD-NAME discriminators. The redactor preserves only `type`/`role`/`subtype`/`model`, so the placeholder made the `GENERIC` record assert the UNMARKED path through `markTruncated`. Not cosmetic.

**Next:**
1. Re-run `tools/release/deploy qa` before deploying if anything else lands — the stamp no longer certifies `main` once HEAD moves.
2. Do NOT install Hermes 0.20.5; Qwen stays blocked on a paid plan.
3. Backlog candidates filed but unimplemented — codex `memory_citation`/`parsed_cmd`, claude `bridge-session`, kimi `agentId`/`token_counting.*`, plus the `rebuild_stage0_baseline.py` `db_roots` blind spot.

## 2026-08-21 14:31 · format-check-2026-08-21 · Format sweep closed — QA stamped, release-ready
status: done

**State:** Release QA PASSED (version 5.0.1; all five checks green: git scope, Debug xcodebuild, stable XCTest wrapper, Python release tests, warning sweep). Swift 2098/0 failures, Python 186/186. All 12 agents report `unknown_types=[]` / `unknown_keys={}`, 12/12 discovery contracts pass, every usage probe ok. Seven versions bumped; matrix, ledger and tracking log all updated. Both self-review findings were then fixed (matrix header refreshed to 5.0.1/2026-08-21; antigravity `truncated_fields` restored to the real `["content"]` discriminator) and QA re-run. **The QA stamp binds to the exact HEAD it ran against — re-run `tools/release/deploy qa` after any further commit or it no longer certifies `main`.**

**Decided / don't redo:**
- QA found two real problems that two passing test runs and three weekly scans did NOT. Do not treat a clean weekly + green tests as release-ready; run `deploy qa`.
- `test_grok_discovery_and_version.py` read the LIVE matrix (agent_watch reads it from a hardcoded path), so bumping grok broke an unrelated test. Now pinned via `_read_verified_versions_from_matrix` — keyed by MATRIX key (`grok_cli`), not the agent name.
- Codex fixtures can go stale MID-SWEEP: the sampled rollout was a live session still appending. It added `item.changes` + `item.action.pattern` after the fixture was rebuilt and the version bumped. Re-verify codex last, after the bumps.
- `item_completed.item.changes` is keyed by absolute file path but is ALREADY in codex's `_NESTED_OPAQUE_KEYS`, so it emits as `{}` — no user paths leak. Do not remove it from that set.
- Gemini fixtures + `testGeminiFixturesAreIgnoredAfterAntigravityMigration` + the `scan_tool_formats.py` skip are RETAINED on purpose (live guard; 8 real Gemini sessions still under `~/.gemini/tmp/*/chats/`). Documented in the test.
- A new fixture file is invisible until its path is added to `evidence_fixtures` in the matrix — the baseline is that list, not the directory.
- `rebuild_stage0_baseline.py` ignores `db_roots` (swept the wrong OpenCode store) and cannot see sandboxed kimi prebump sessions. Filed in `docs/backlog.md`.

- Both self-review findings are CLOSED. The matrix header is the file a reader consults to identify the current snapshot; it was claiming `5.0-unreleased` after v5.0/v5.0.1 shipped. The antigravity `truncated_fields` placeholder was worse than cosmetic: the GENERIC record falls to the `default:` branch which calls `markTruncated`, so a redacted discriminator silently asserted the UNMARKED path. Redaction must preserve field-name discriminators, not just `type`/`role`/`subtype`/`model`.

**Key files:**
- `docs/agent-support/agent-support-ledger.yml` — newest entry has the full per-agent reasoning
- `docs/backlog.md` — 7 new entries (6 value-pass candidates + the rebuild-tool blind spot)

**Next:**
1. Do NOT install Hermes 0.20.5 (no one-shot to regenerate a session → would regress 0.17.0 to `blocked_stale_sample`). Qwen stays blocked on a paid plan.
2. Backlog candidates are filed but unimplemented — codex `memory_citation`/`parsed_cmd`, claude `bridge-session`, kimi `agentId`/`token_counting.*`.

## 2026-08-21 13:47 · format-check-2026-08-21 · Weekly format sweep + Gemini CLI removal
status: superseded-by:2026-08-21 14:31

**State:** Pushed `be348726` on main (two commits). Weekly `agent_watch` scan covered all 12 monitored agents — discovery contracts 12/12, usage probes all ok, all drift additive and parse-safe. Gemini CLI removed from the skills/scripts and uninstalled from the machine. Six value-pass entries filed in `docs/backlog.md`.

**Decided / don't redo:**
- `~/.gemini` is SHARED with Antigravity (`agy` reads `~/.gemini/config/`, `config/mcp_config.json`, `config/hooks.json`, `config/projects/`, `antigravity-cli/settings.json`). Only the npm app `@google/gemini-cli` was removed. Never delete that tree.
- `scan_tool_formats.py`'s `agent == "gemini"` skip stays until the gemini fixtures go — removing it while they exist ADDS scanning.
- Antigravity `truncated_fields` is already handled (`AntigravityTranscriptParser.swift:43`); it's a JSON array in all 39 records. Fixture gap only, not a UI gap — don't re-open it as one.
- Gemini CLI was dropped from the app 2026-06-24 on purpose; its presence on disk was not a monitoring miss.
- Deleted root `GEMINI.md` (stale: claimed 4 agents, listed Gemini CLI, cited the dropped Git Context Inspector). Safe because `agy` treats `GEMINI.md` and `AGENTS.md` as interchangeable rules files and the FS is case-insensitive, so Antigravity now falls through to the real `agents.md` playbook instead of a stale duplicate.
- No new agents missed: 12 monitored = matrix = public-agents = STEWARDS; droid is legacy-only by design; fx (#59) + Devin (#56) still unmerged.

**Key files:**
- `scripts/probe_scan_output/agent_watch/20260821-202239Z/report.json` — the weekly evidence
- `scripts/probe_scan_output/agent_watch/20260821-202457Z-prebump/report.json` — copilot clean, kimi drift
- `docs/backlog.md` — the six new entries, stamped `verified 2026-08-21`

**Next:**
1. Bump versions backed by today's evidence: grok 1.0.4→1.0.5, copilot 1.0.79→1.0.80 (matrix + ledger + `docs/agent-json-tracking.md`, §6).
2. Refresh fixtures for the five drift agents (codex 0.149 `item_completed`, claude 5 new types, opencode `part.patch`, antigravity `truncated_fields`, kimi `agentId`/`token_counting.*`), then re-run weekly.
3. Clear the gemini leftovers together: `Resources/Fixtures/stage0/agents/gemini/`, `Stage0GoldenFixturesTests.swift:285`, the `scan_tool_formats.py` skip — needs a build + test run.
4. Do NOT install Hermes 0.20.5 — no working one-shot to regenerate a session, so it would regress 0.17.0 to `blocked_stale_sample` (§1b). Qwen stays blocked on a paid plan.

## 2026-08-21 13:21 · db-source-liveness · OpenCode/Hermes/Copilot session fixes shipped
status: done

**State:** Committed + pushed `46d6110c` on main: real session IDs in OpenCode/Copilot toolbar, WAL-aware focused-session monitor + DB row probes so live OpenCode/Hermes sessions re-hydrate, subagent reports unwrapped (OpenCode `task`, Hermes `delegate_task`, Qwen `{"output"}`), OpenClaw copy-ID prefix strip, Pi subagent nesting, Cursor store.db tick waste removed. Full suite 2098/0. Owner has a fresh Debug build running for visual QA.

**Decided / don't redo:**
- OpenCode cannot get a CLI/Desktop badge: both clients share `opencode.db` and nothing stamps the client; desktop's `.dat` map only proves "opened in Desktop". Don't build on it.
- Hermes tool rows have an EMPTY `tool_name` on disk — never gate Hermes tool handling on the name; gate on payload shape.
- `task` cards keep the 20-line "Show all" fold on purpose (consistent with other tool cards).
- Search ingest has no parser-version stamp; unwrap fixes improve search text only for sessions reindexed after the change (noted in backlog).

**Key files:**
- `AgentSessions/Services/UnifiedSessionIndexer.swift` `fileSignature` — `-wal/-shm` fold; the gate every DB-backed source depends on
- `AgentSessions/Services/HermesSessionIndexer.swift` / `OpenCodeSessionIndexer.swift` — pre-parse freshness probes
- `docs/backlog.md` → "OpenCode parent sessions are unsearchable for their own subagent reports"

**Next:**
1. Owner visual QA: Copilot ID chip; OpenCode live session grows while selected; Qwen/Hermes tool cards show plain text.
2. If QA passes, consider a 5.0.2 patch release (user-visible OpenCode regressions since v1.2 SQLite backend).

## 2026-08-18 16:22 · grok-review-round-two · External review acted on; 5.0.1 shipped
status: done

**State:** Grok reviewed the day's resume/provenance work; 4 of its 5 findings held and are fixed. **5.0.1 (build 69) is live and verified** — `deploy verify 5.0.1`: 0 errors, 0 warnings. GitHub release, appcast on Pages, Homebrew cask, tags local+remote. Both notarization submissions Accepted, both artifacts stapled. Suite at ship: 2094 tests / 3 skipped / 0 failures. Issue #58 was already closed by the owner; a "shipped in 5.0.1" follow-up is posted.

**Decided / don't redo:**
- **Refuted, don't "fix" it:** `waitForExit()` is this repo's `BoundedProcessWait` (10s → SIGTERM → SIGKILL), not Foundation's. Grok read the call site and assumed the stdlib. There is no unbounded probe wait.
- Qwen's custom-path branch needed *both* a capability guard and a load-time heal — the guard alone changes nothing, since the plan returned nil either way. `warmResolvedBinaryPathIfNeeded` now also warms a custom path; nothing else ever reprobes one.
- `versionManagerPrefixes` reads nvm/fnm default aliases from disk. The pty fix for `[ -t 0 ]`-guarded rc files is **parked** in `docs/backlog.md`, not wanted before someone hits it.
- The login-shell reorder saves a spawn only when the CLI runs on the inherited PATH. Finder-launched Node CLIs still spawn one via `run()`'s widening — do not claim otherwise in release copy.
- Two of my own 5.0-era tests were vacuous, proved by mutation: deleting Pi's reader guard leaves both green. Seed `UserDefaults` directly to reach that guard.

**Key files:**
- `AgentSessions/Qwen/QwenSettings.swift` — load-time heal + custom-path warm
- `AgentSessions/Indexing/DB.swift` — `upsertSessionMeta` now COALESCEs all six provenance columns
- `AgentSessions/Resume/CLIProbeEnvironment.swift` — `versionManagerPrefixes`

**Also settled during the release:**
- The generated Sparkle notes came out as full changelog prose again — the 5.0 mistake. Fixed at the source (`docs/CHANGELOG.md`), not in the notes: 5.0.1's section is now six one-to-three-sentence bullets, ~210 words. The rest of the preview is the auto-generated 5.0 reminder, deliberately left as shipped history.
- `docs/_preview/` is now gitignored — release QA demands a clean tree and those are local page mockups, not release content.
- A patch release needs no new `WhatsNewCatalog` entry: it is keyed by major.minor, so 5.0's entry covers 5.0.1.

**Next:**
1. Owner manual checks: Sparkle auto-update from 5.0, clean-machine Gatekeeper, `brew upgrade agent-sessions`.
2. PR #56 (Devin CLI source) is still open and untouched — owner declined to act on it this session.
3. Backlog candidates: the cooldown-lockout entry, and the pty-based CLI discovery entry filed today.

## 2026-08-18 14:52 · finder-path-resume + codex-provenance · #58 fixed for four agents; Codex surface stopped being erased
status: done

**State:** Ten code commits on `main` (`7d8f4feb`…`469dd5f2`), pushed, tree clean, suite **2089 tests / 3 skipped / 0 failures**. Two separate programs landed:

1. **Issue #58 — resume dies when the app is launched from Finder.** LaunchServices hands the app `PATH=/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin`, so a `#!/usr/bin/env node` CLI in `/opt/homebrew/bin` exits 127. New shared `AgentSessions/Resume/CLIProbeEnvironment.swift` owns login-shell PATH discovery (one `$SHELL -lic` per probe, sentinel-marked, stdout only), lazy widening (inherited env first, widen only on a non-zero exit), flag matching, `which`, and the did-not-execute rule. Pi/Kimi/Qwen/Grok all route through it (−146/+53 across the four). Cache side: a probe that could not execute reported a real binary with every capability false, and the cache only refreshes while the resolved path is empty — so one bad probe disabled resume forever. Both writer and reader now reject a capability-free entry, which heals what 5.0 already wrote.
2. **Codex surface attribution.** `classifyCodexSurface` reordered so `source: cli|exec` wins over the pinned `originator: "Codex Desktop"` (161 sessions reclassified); side chats derive provenance from the parent rollout instead of hardcoding Desktop; the side-chat pill reads `side`, not `desk`.

**Decided / don't redo:**
- **`source: "vscode"` is NOT proof of VS Code** — 76 such rollouts sit in Codex Desktop's own generated `~/Documents/Codex/<date>/<name>` workspaces. Only `cli`/`exec` were promoted. Backlog entry rewritten accordingly (sev med / urg low, verified 2026-08-18).
- **`Process.environment = nil` empties the child, it does not inherit.** Foundation-verified with a standalone probe: untouched → full login PATH; nil → `/usr/gnu/bin:/usr/local/bin:/bin:/usr/bin:.`. `CommandExecutor` guards the write (`if let environment`). A mock executor cannot catch this — test against a real `Process`. Caught by external review, not by me; nearly shipped as a repo-wide PATH regression.
- **Retry breadth stays broad** in `CLIProbeEnvironment.run` — it widens on any non-zero exit, not just 126/127. pi/kimi/qwen/grok all exit 0 for both `--help` and `--version`; the real failure is 127. Narrowing buys nothing any current agent needs and costs the safety margin.
- **Issue #58 stays OPEN on purpose.** Fixed on `main`, not released; closing now tells the reporter to go try a build that does not exist.
- **5.0.1 in the next few days, not a hotfix today.** Codex/Claude were never affected (both probe via `$SHELL -lic`); Pi resume landed 2026-05-12 so this is not a 5.0 regression; poisoned caches self-heal. The one argument for moving soon is that Qwen was 5.0's headline agent and its resume was broken for the default launch method.
- **The projectless-thread store has zero overlap with the reclassified sessions** — `~/.codex/.codex-global-state.json` holds 66 `projectless-thread-ids`; of 231 cli/exec-sourced rollouts, **0** appear there. No session's "Codex Desktop Chats" project label moved.
- **Gemini Flash is a changelog generator, not a reviewer.** Zero findings, "all 8 commits" when there were 15, two wrong code citations, stale test count. Grok found the `Process.environment` defect nobody had described. Keep Grok in the review slot.

**Root cause worth keeping (only in `469dd5f2`'s message otherwise):** `SearchIngestService` omitted provenance from `SessionMetaRow` while `upsertSessionMeta` assigned the `codex_*` columns unconditionally — every ingest pass wiped what the indexer had written (3,568 of 3,578 rows had NULL surface). Fixed by carrying the already-parsed values (zero extra I/O), `COALESCE` on both upserts, and a one-time `codex_provenance_reindex_v1` migration. Post-fix: subagent 993, desktop 466, cli 231, vscode 45 — all 1,735 Codex rows carry surface.

**Second round, from an external Grok review (uncommitted at time of writing):** four of its five findings held. (1) Qwen's *custom-path* branch skipped the capability guard — #58's failure mode surviving in one corner; healed at load now, and `warmResolvedBinaryPathIfNeeded` warms a custom path too, since nothing else ever reprobes one. (2) `upsertSessionMeta` still assigned `originator`/`origin_source`/`surface` unconditionally while `upsertSessionMetaCore` COALESCEd them — the same defect I had just fixed for `codex_*`, left half-applied. (3) An rc file guarded on `[ -t 0 ]` defeats discovery (the probe shell's stdin is a pipe; verified); `versionManagerPrefixes` now reads nvm's `~/.nvm/alias/default` and fnm's default alias from disk, and the pty fix is filed in `docs/backlog.md`. (4) Two of my own tests were vacuous — proved by mutation: deleting Pi's reader guard leaves both old tests green and kills only the new seeded-`UserDefaults` one. **Refuted:** "no timeout" — `waitForExit()` is `BoundedProcessWait`, 10s then SIGTERM/SIGKILL, not Foundation's. Suite 2094/3 skipped/0 failures.

**Next:**
1. Cut **5.0.1** (Finder-PATH fix + the Codex provenance repairs + the round-two fixes above). Not started — awaiting owner go.
2. Decide whether the cooldown-lockout backlog entry ("Transient-failure cooldowns lock out both live sources with no reachable bypass", `docs/backlog.md`) rides along with 5.0.1. Recommended; undecided.
3. Close **#58** when 5.0.1 ships.

## 2026-08-18 09:32 · release-5.0-notes · Sparkle notes republished short; skill rule added
status: done

**State:** 5.0 live and healthy. The shipped Sparkle/GitHub notes were full changelog prose; rewritten to ~250 words with some personality, republished into `docs/appcast.xml` + the v5.0 GitHub release, committed and pushed (`1912cad2`).

**Decided / don't redo:**
- Sparkle notes are SHORT: highlights 2–4 sentences, bullets 1–2, ~250-word cap, dry fun allowed, absolute links only. Hard rule + republish recipe now live in `.claude/skills/deploy/SKILL.md` ("Sparkle Notes Are Short and Fun").
- Changelog entries feed the notes verbatim — overweight changelog entries get tightened in `docs/CHANGELOG.md` first, not worked around.

**Next:**
1. Owner manual checks: Sparkle auto-update from 4.8 (now shows the short notes), clean-machine Gatekeeper, `brew upgrade agent-sessions`.
2. Watch #57 (Grok Build) / PR #56 (Devin) for replies to the contribute-or-steward invitations; post the drafted stewards-wanted issue when ready.
3. 5.0 launch post + steward site pages (Marketing/STATUS.md first); Qwen paid-plan decision for 0.21.x verification.

## 2026-08-17 20:13 · release-5.0 · 5.0 shipped: adapter architecture, Qwen, steward program
status: done

**State:** 5.0 live and verified (`deploy verify 5.0`: 0 errors/warnings) — GitHub release v5.0 (build 68), appcast, Homebrew. Suite at ship: 2093 + 186 script tests, 0 failures. Headline: agents are plug-in adapters (26→12 shared-file edits per new agent, measured on PR #56); Qwen Code is the thirteenth source (verified vs 0.14.3 transcripts — 0.21.x needs a paid Qwen plan); contribute-an-agent card + steward program shipped.

**Decided / don't redo:**
- Steward (not "maintainer") = per-agent format re-verifier; STEWARDS.md is the record, `./scripts/steward_check.py <agent>` is the one command (redacted sample, withheld on any leak-scan hit). Labels `steward`/`steward-wanted` exist; the prepared pinned issue (docs/superpowers/plans/2026-08-17-stewards-wanted-ISSUE.md) is NOT posted — owner said skip for now.
- Invitations posted: issue #57 (Grok Build, rodion-m) and PR #56 (Devin, thedavidweng) — contribute-or-steward, both link the guide.
- Grok parser is dictionary-tolerant now (last Codable gone); contribute card: full body always visible, statement titles everywhere ("Leave a star if this helps", "Help make Agent Sessions better", "Help add your agent").
- Release copy leads with the adapter architecture, never "shared foundation"; pre-release fixes stayed folded per the 4.8 rule.

**Next:**
1. Manual post-release checks only the owner can do: Sparkle auto-update from 4.8, clean-machine Gatekeeper, `brew upgrade agent-sessions`.
2. Watch #57/#56 replies; post the stewards-wanted issue when ready.
3. Steward program Track 3 (site tier badges + become-a-steward page) and the 5.0 launch post — Marketing/STATUS.md first.
4. Backlog: "Registry program follow-ups" entry (6 items) + preserved-behavior rulings; Qwen paid-plan decision for 0.21.x verification.

## 2026-08-16 20:28 · session-source-registry · Registry program complete, approved for owner QA
status: done

**State:** All 10 tasks (0–9) of the session-source registry refactor are implemented, task-reviewed, and committed on `main` (`0e2cb747..48276c72`, 11 commits, 57 files, +4662/−2411). Final whole-branch review (Fable): **approved for QA, 0 must-fix**. Suite: 1949 + 55 logic tests, 0 failures. Proof: PR #56 dry-run — 26 shared files → 12 (shared Swift 22 → 8, wiring-tax 14 → 0).

**Decided / don't redo:**
- Two behavior widenings accepted pending owner sign-off: §8.3 also removes the launch-time `analyticsIsStale` flag (phantom openclaw flip, strictly corrective); Task 8's enablement reads converge upgrade installs on the registry rule (views were the last holdout; pills were already inert for that cohort).
- PreferencesTab title/icon stay hand-written on purpose — deriving changes 4 rendered values; needs a new descriptor field + goldens if ever wanted.
- Two hand lists survive by design, test-enforced: `SessionSourceRegistry.ordered`, `PreferencesTab.sidebarAgentSources`.
- Six follow-up residues filed in `docs/backlog.md` → "Registry program follow-ups"; three preserved behaviors (OpenCode refresh, hidden droid pane, kimi/grok cwd) filed as their own entry awaiting owner rulings.

**Key files:**
- `docs/adding-a-session-source.md` — THE contributor guide (29 edit rows, 10 sentinels), review-verified against code
- `docs/superpowers/plans/2026-08-14-session-source-registry-SPEC.md` — K1–K16 + dated §6.A′ amendment
- `AgentSessions/Services/SessionProviderCatalog.swift` — the one lifecycle owner (K16: publishes nothing)

**Next:**
1. Owner batched visual QA: source toggles + "Sources ready" indicator (§8.1–8.3), onboarding "N sessions found", column toggle, Antigravity stale/unreadable affordances, pills/colors/shortcuts, sidebar (droid hidden), droid/openclaw resume menus, launch-time feel (eager 12-runtime init).
2. Owner sign-off on the two accepted widenings above.
3. At next `deploy bump`: §8.1–8.5 are user-visible fixes — they belong in the CHANGELOG/What's New then (nothing owed on-branch).

## 2026-08-14 13:55 · release-4.8 · 4.8 shipped, then release notes corrected twice
status: done

**State:** 4.8 live and verified (`deploy verify 4.8`: 0 errors/warnings) — GitHub release, appcast on Pages, Homebrew cask, tag `v4.8`, build 67. Post-release corrections pushed through `2099ab89`. Tree clean, 1904 Swift + 172 python tests green.

**Decided / don't redo:**
- **Pre-release fixes to a feature shipping in the same release are NOT Bug Fixes.** 4.8's notes initially listed four Grok defects users never had. Removed from changelog, appcast, GitHub release body and README. Now a hard rule with a worked example in `.claude/skills/deploy/SKILL.md`.
- **Session-Bench is not an AS feature** — the v0.3 poster was wrongly filed under Improvements. Removed; wants an in-app **chip**, backlogged.
- Three review findings fixed pre-ship, all mutation-tested: monitoring false-clean on a lost Grok `summary.json` (worse than reported — sibling-union sampling left *zero* trace), image line-vs-event mis-placement (live but hidden by luck — the one real attachment sits in the only local Grok session with zero drift; 12 of 13 drift), and the unused authoritative Grok version (reconciles by **max**, never replace — a CLI answers only for its pinned channel).
- The two copies of the nearest-user rule are now **one** (`ImageUserTurnResolver`); mutating it fails both surfaces. Antigravity's empty-session fallback is preserved as a flag, not smoothed away.
- `_md_inline_html` never rendered markdown links — the panel showed raw `[@name](url)` on contributor credits. Fixed. Only 4.8 was affected in the appcast (my "every past release" claim was wrong).
- In-app What's New needs a per-version entry; `hasContent` goes true on the auto-generated provider row alone, so a forgotten release ships one generic line. Never author a row for a new source by hand — `providerHighlights(for:)` already generates it.

**Key files:**
- `AgentSessions/Utilities/CodexSessionImagePayload.swift` — `GrokImageUserTurns` + `ImageUserTurnResolver`, both image surfaces call them
- `.claude/skills/deploy/SKILL.md` — the "Never Announce a Bug the User Never Had" rule + What's New checklist item
- `docs/agent-support/agent-watch-config.json` — `required_companion_files` on `discovery_path_contract`
- `AgentSessions/Onboarding/Models/WhatsNewCatalog.swift` — 4.8 teaser + bundled entries

**Next:**
1. Manual post-release checks only I can't do: Sparkle auto-update from 4.7, clean-machine Gatekeeper, `brew upgrade agent-sessions`.
2. Backlog, newest first: Session-Bench in-app chip; inert image extraction for Kimi/Pi/Hermes/Cursor.
3. Optional: `f3ea6f90` swept the owner's Cross-Surface Session Storage backlog section into my commit — offered to split it out, would need a rewrite of a pushed commit.
4. Session-source registry refactor — still the next real task, unchanged since 2026-08-13.

## 2026-08-13 15:56 · test-hermeticity · Presence seam verified, then the same defect fixed in four more tests
status: done

**State:** Merge `7293faf9` (hermetic PresenceEngine discovery) verified — test target compiled for the first time, 7 consecutive clean runs. Then fixed the same class of defect in the four tests that failed for an outside contributor. Committed `d97d4df1` + `e6fc8212`, pushed.

**Decided / don't redo:**
- **The 15:32 grok-source entry above is stale on one point:** `PresenceEngineTests`/`PresenceEngineRegressionTests` no longer fail on clean `main`. 21/21 isolated (3x) and 1894 full-suite (2x), with live `claude` CLI sessions writing transcripts throughout — the condition that used to break them.
- **CI green proved nothing about these tests.** The scheme's BuildAction holds only `AgentSessions.app`, so `xcodebuild build` never compiled the test target. Use `build-for-testing` to get a real compile signal.
- **`AgentEnablement`'s defect was not the filesystem** — `AppRuntime.isHostedByTooling` is true whenever `isRunningTests`, so `binaryInstalled(for:)` is a `UserDefaults` read under XCTest. The test named for `claude-code` name matching never reached that logic; it passed on a stored `ClaudeCLIAvailable`. Its PATH/temp-dir setup was dead code. Use `binaryInstalled(for:pathOverride:)` in tests.
- **Two tests asserted nothing meaningful** before this; the hyphen one said so in its own comment and fell back to re-testing `/tmp`.
- `~/.codex/active` was empty for every run, so the Codex runway root is untested-under-load (unread in tests either way, via the seam).

**Key files:**
- `AgentSessions/Support/FileProbing.swift` — new shared seam, counterpart to `PresenceRootsResolving`; `DefaultFileProbe` = `FileManager.default`, all params defaulted, production behavior unchanged
- `AgentSessionsTests/FakeFileProbe.swift` — file-scope + `Sendable` with no actor isolation, same reason as `PresenceFixtureRoots`
- `AgentSessions/Services/AgentEnablement.swift` — `binaryInstalled(for:pathOverride:)` skips both the tooling gate and the PATH cache; `.grok` still reads real `~/.grok`, so don't assert `.grok` hermetically through it

**Next:**
1. Session-source registry refactor (increments 1–6) — unchanged, still the next real task.
2. Optional: extend `FileProbing` to `.grok`'s home lookup if a hermetic Grok availability test is ever wanted.
3. Watch for the same defect shape when wiring new sources — production code branching on `fileExists`/`isExecutableFile` with no seam.

## 2026-08-13 15:32 · grok-source · Grok CLI merged, then fixed against real sessions

status: in-progress

**State:** PR #55 (Grok CLI, contributor `thedavidweng`) merged and hardened against real 1.0.3 sessions; all work pushed through `b68f1710`, tree clean. PR #56 (Devin) still open and deliberately not taken.

**Decided / don't redo:**
- **Every bug this session was a hand-maintained per-source list the compiler can't check** — a `Set`, an array literal, an `&&` chain, or a `default:` arm. Twelve instances. Every exhaustive `switch` was already correct. When wiring a new source, hunt for `default:` and array literals, not switches.
- **Grok's subagent parentage is in the PARENT's tree**, `<parent>/subagents/<childId>/meta.json` — the child's `summary.json` has no `parent_session_id`. Don't look in the child.
- **Grok flattens delegation** — a subagent asked to delegate produced more subagents under the root, none owning their own `subagents/`. One-level lookup is correct; don't build chain-walking.
- **`grok sessions list` hides subagents**; Agent Sessions surfaces them. Not a discrepancy — a capability.
- **Registry refactor is planned, not started.** Do it before taking #56 (Devin's shared 5.4 GB SQLite store breaks archive-by-path and search-by-path). Plan + descriptor draft committed under `docs/superpowers/plans/2026-08-13-session-source-registry-*`.
- `PresenceEngineTests`/`PresenceEngineRegressionTests` fail on clean `main` (12–14, count drifts per run) — environment-coupled, proven by stash-and-rerun, owned by a separate spun-off session. Not caused by this work.
- Analytics now rolls up **every** source (`allCases`); Cursor and OpenClaw were excluded by omission, not design.

**Key files:**
- `AgentSessions/Services/GrokSessionDiscovery.swift` — `subagentLink(forSessionID:inBucket:)`, the sideways parentage lookup
- `AgentSessions/Model/Session.swift` — `storesAuthoritativeLightweightTitle` (Grok-only; sidecar owns the title)
- `AgentSessions/Utilities/CodexSessionImagePayload.swift` — 3 of the 4 image gates; all now exhaustive
- `docs/agent-support/agent-support-matrix.yml` — records what is still **unexercised**: the truncated-preview count fallback (no session has hit the 200-line cap; largest 167) and the `compaction/` subtree

**Next:**
1. Session-source registry refactor — increments 1–6 in the plan doc; target is "new source = one folder + one registry entry".
2. Rebase and merge PR #56 (Devin) onto the registry shape; do the rebase yourself rather than asking the contributor.
3. Backlog: inline images lost their right-click menu everywhere (`docs/backlog.md`, top entry) — needs its own bisect, not caused by the image work.
4. Unverified: image extraction for Kimi/Pi/Hermes/Cursor is wired on an assumption — no local session for any of them contains a `data:image/` URI.

## 2026-08-04 10:35 · agent-session-formats-check · Full format check: parser + pricing fixes, and a rebuilt monitor

status: in-progress

**State:** Full 10-agent session-format check done and merged to `main` (`b5bd45d2` merge + `fcc446f8`). Weekly reports no drift on any agent; 1837 Swift + 135 python tests green. Verified: Codex 0.146.0, Claude 2.1.220, OpenCode 1.18.11, Pi 0.83.0, Copilot 1.0.77. *(Pushed since this was written, and shipped in 4.7 — the parser and pricing fixes from this check are in that release.)*

**Decided / don't redo:**
- **`attachment:date_change` and the `queued_command` keys were NEVER upstream drift.** They predate the verified versions (2026-07-09 / 2026-07-06); the fixture was just incomplete. Don't re-open as a Claude regression.
- **Never build a fixture from ~5 recent sessions** — rare families are missed by construction (Claude covered 11/24 attachment subtypes). Use `scripts/rebuild_stage0_baseline.py`, and **read its report before `--emit`**: that step caught `collab_waiting_end.statuses` (keyed by thread UUID) and `system.error.headers` (keyed by HTTP header, carries `set-cookie`) before they reached committed fixtures.
- **OpenClaw prebump needs a fresh sign-in, not a retry** — it shares the Codex OAuth token store; sandbox gives `missing-provider-auth`, real HOME gives `refresh_token_reused` 401.
- Copilot's driver was broken by a deprecated `--config-dir` *and* a credential file (`~/.copilot/hosts.json`) that no longer exists; it now uses `COPILOT_HOME` + a `gh auth token` fallback.
- Prebump passing is a floor, not a ceiling — its one-line prompt yields ~4 event types. A `--allow-real-home` prebump session once masked real antigravity drift by becoming the newest sample.

**Key files:**
- `scripts/rebuild_stage0_baseline.py` — full-sweep baseline rebuilder (report → review → `--emit`)
- `scripts/agent_watch.py` — nested fingerprinting, `_NESTED_OPAQUE_KEYS`, 5-session union, `blocked_thin_sample`
- `skills/agent-session-format-check/SKILL.md` §5a — what the fingerprint can and cannot see

**Next:**
1. ~~Push `main`~~ — done, and shipped in 4.7.
2. OpenClaw: fresh sign-in, then prebump → bump 2026.6.11 → 2026.7.1.
3. Antigravity: generate one tool-using session under 1.1.10, then bump 1.1.1 → 1.1.10.
4. Re-price check due ~2026-08-14 (rates last verified 2026-07-14; `codex-auto-review` was a missing-key fix, not a re-pricing).
5. Untracked `docs/superpowers/specs/2026-08-04-agent-format-comparison-post-design.md` is **not mine** — left untouched.

## 2026-08-03 12:41 · star-ask-agent-watch · Two stale branches reviewed, salvaged, and retired
status: done

**State:** 13 commits on `main`, pushed (`1998dbf9..9a36dcd7`). Full suite green. Branches `star-ask` and `auto/launch-kit` deleted — both fully absorbed or dead, nothing left to recover. This also pushed the three unpushed Kimi commits from the 11:03 entry.

**Decided / don't redo:**
- **`auto/launch-kit`'s transcript commits were already in main** — `InlineImageThumbnailGridView.swift` on the branch was byte-identical to main's copy (landed as `b392f48b` the same day). Its "conflicts" in `TranscriptBlockListView`/`TranscriptPlainView`/`MarkdownBodyRenderer` were pure staleness; merging would have *deleted* 600+/241/237 lines. Only `launch-kit/` was worth taking.
- **The star-ask README rewrite was dropped on purpose.** It repositions the product back to session-history-first; main leads with the Quota Meter. Both "unbacked claim" fixes in it were moot — those sentences were introduced *and* fixed inside the branch's own rewrite and never existed in main. Only the star CTA carried over.
- **`starAskOutranksQuotaMeterCard()` is NOT dead code** — it looks unreferenced from the view but is wired via a guard at the top of `shouldShowQuotaMeterCard()`. Checked; don't "fix" it.
- **`run-weekly.sh`'s `[ -n "$token" ] && export ...` does not abort under `set -e`** — the failing test isn't the last command of the AND-list, so `-e` exempts it. Verified empirically; don't re-flag.
- Launch-kit numbers re-pulled from the GitHub API (674→750 stars, 9,240→11,431 downloads, 9→10 sources). Growth-cadence claim *survived* verification (133 Mar / 100 Apr / 78 May / 80 Jun / 76 Jul), so "~80/mo since" stands. `~700 WAU` still unverifiable, flagged in `launch-kit/REPORT.md`.

**Key files:**
- `scripts/agent_watch.py` — token now via 0600 curl config, never argv; `_run_cmd` strips `GITHUB_TOKEN`/`GH_TOKEN` from every spawned agent CLI
- `tools/agent-watch/` — weekly launchd job + `tests/test_token_hygiene.sh` (9/9), `tests/test_install.sh` (10/10)
- `AgentSessions/Onboarding/Models/OnboardingCoordinator.swift` — star-ask state machine; ceiling is 6 impressions total whatever the user does
- `scripts/xcode_add_file.rb` — now self-pins UTF-8; a correct run adds exactly 4 pbxproj lines (good sanity check)

**Next:**
1. Nothing outstanding. The weekly agent-watch LaunchAgent is committed but **not installed** — run `tools/agent-watch/install.sh` if you want it actually scheduled.
2. Optional, carried over from 11:03: the five missing `.onChange` observers + Kimi filter pill (`docs/backlog.md` → "Agent Source Plumbing").

## 2026-08-03 11:03 · kimi-sessions-list-plumbing · Kimi made searchable; enablement notice fixed (committed, unpushed)
status: done

**State:** Three commits on `main`, unpushed: `f23c4cf7` (fix), `3e44b673` (backlog), `1ac08fb0` (two parallel-session handover entries). Suite 1786/0/3 green.

**Decided / don't redo:**
- The reported bug (`kimiAgentEnabled` missing from the notice's `&&` chain) was **not the whole fix** — nothing observed the flag either, so the corrected predicate never ran. Both the chain and a `.onChange` were needed.
- Bigger find in the same region: `SearchCoordinator.start` had **no `includeKimi` parameter at all**, so `.kimi` never entered the allowed source set and Kimi was absent from every search result since it shipped. Fixed + regression-tested.
- Kimi **is** FTS-ingested (`SearchIngestService.parseFileFull` has a `.kimi` arm; the ingest driver is source-generic), so unlike Cursor it needs **no** exclusion from the FTS allow-list. Checked — don't re-litigate.
- Regression test verified non-vacuous: removing `set.insert(.kimi)` makes it fail with `Got []`.
- Deliberately left out of scope: the notice is still unobserved for `hermes`, `droid`, `openClaw`, `cursor`, `pi`, and Kimi still has no filter pill in `enabledOtherAgentSpecs`. Both recorded in the backlog, not bugs to rediscover.

**Key files:**
- `AgentSessions/Views/UnifiedSessionsView.swift` — notice chain + `onChange` block + the two `@AppStorage` enablement blocks
- `AgentSessions/Search/SearchCoordinator.swift` — `start()`'s per-source `Bool` list → `allowed: Set<SessionSource>`
- `docs/backlog.md` → "Agent Source Plumbing" — the refactor that stops this recurring

**Next:**
1. Push the three commits.
2. Optional, pre-approved shape: add the five missing `.onChange` observers and Kimi's filter pill (`shortcut: nil`, 1–9 are taken).
3. The Apple Development cert was renewed at 10:39, so the `CODE_SIGN_IDENTITY="-"` override is no longer needed.

## 2026-08-03 10:39 · signing-identity-expiry · Apple Development cert expiry diagnosed + renewed; derived data purged
status: done

**State:** Signing is fully restored on `main`. Renewed Apple Development cert `EE5E303C…` verified through the standard no-override test command (1786 tests, 3 skipped, 0 failures), binary signed `Authority=Apple Development: Alexander Malakhov (H8VKVRRMC3)`, `TeamIdentifier=24NDRU35WD`, satisfies its Designated Requirement. Two expired identities purged; all twelve `.deriveddata-*` dirs deleted (7.3 GB).

**Decided / don't redo:**
- **"Certs present but no private keys" was a misdiagnosis.** `security find-identity` only ever lists cert+key *pairs* — if an expired cert appears at all, its key is intact. Run without `-v` and read the reason (`CSSMERR_TP_CERT_EXPIRED`). Fix is renew, never hunt for a lost `.p12`.
- **Expired dev cert never blocks a release.** Only Debug uses Apple Development. Release is committed as `CODE_SIGN_IDENTITY = "-"` / Manual (since `e927fef0`), built ad-hoc then deep-re-signed with Developer ID by `tools/release/build_sign_notarize_release.sh:142`. Developer ID valid to 2027-02-01.
- Root cause of "Failed to retrieve development teams" was simply **not being signed in to Xcode** — `com.apple.dt.Xcode` listed `alex@combil.com` with no portal token in any keychain. Not keychain damage; network was clean (200s across Apple endpoints).
- No provisioning profile is needed anywhere — `AgentSessions.entitlements` is an empty dict.
- Verified fallback if the dev cert lapses again: Debug builds clean under `CODE_SIGN_IDENTITY="Developer ID Application: Alex M (24NDRU35WD)" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=24NDRU35WD`, keeping a real TeamIdentifier and `get-task-allow`. Better than ad-hoc, whose unstable DR makes TCC re-key FDA every rebuild.

**Next:**
1. Next build is cold (all caches gone) and needs an **FDA re-grant** — the rebuilt `.deriveddata-manual` app will be Apple Development-signed, not the Developer ID signature the old grant was attached to.
2. Cert expires again ~2027-08-01. Captured in memory as `project_signing_identity_expiry`.
3. Optional tidy: `.gitignore:91-94` lists four paths already covered by the `.deriveddata-*/` glob on line 89, one of which (`.deriveddata-audit/`) no longer exists.
4. Uncommitted parallel work left untouched: `SearchCoordinator.swift`, `UnifiedSessionsView.swift`.

## 2026-08-03 10:34 · kimi-code-tier2 · Kimi Code shipped as 11th agent; loop-event defect fixed (pushed)
status: done

**State:** Kimi Code tier-2 support is on `origin/main` at `cea8cc0e` — discovery, parser, indexer, UI, copy-resume, weekly monitoring. Tree clean, 0 unpushed. Swift 1785/0/3, python 128/0, weekly scan `verified = installed = upstream = 0.31.1`, severity low.

**Decided / don't redo:**
- **Assistant output is NOT in `context.append_message`** — that carries user turns only. Everything the model produces (`content.part` text/think, `tool.call`, `tool.result`) arrives as `context.append_loop_event`. Reading only append_message rendered transcripts with user turns and nothing else. This is the single most important fact about the format.
- Two more source-vs-reality gaps: emitted `protocol_version` is **1.4** (source HEAD says 1.5), and `config.update` carries **`modelAlias`**, never a bare `model`. Verify against emitted journals, never against Kimi's TS types.
- Adding a JSONL agent to `agent_watch.py` is **not config-only** — four hardcoded maps need the name (`verified_map`, two `matrix_key` maps, the tuple in `_baseline_type_keys_for_agent`), or the scan silently degrades to "no baseline compared".
- **Do not replace `small.jsonl`** — it is the only fixture carrying `turn.cancel`, `turn.steer`, `permission.set_mode`; dropping them re-arms a resolved drift alert. The funded capture lives beside it as `assistant_tools.jsonl`.
- `minidb` is a derived read model behind a default-false flag — read `wire.jsonl`, never write a minidb reader. Kimi Desktop shares `~/.kimi-code/`, so it's a surface label, not a source.
- Three parallel worktrees were merged and deleted; their branches are gone. Nothing outstanding there.

**Key files:**
- `AgentSessions/Services/KimiSessionParser.swift` — loop-event mapping lives here
- `scripts/agent_watch.py` → `_kimi_wire_schema_fingerprint` — walks *into* loop events; a top-level fingerprint is blind to the whole renderable surface
- `docs/agent-json-tracking.md` → "Kimi Code" — the format memory bank
- `docs/backlog.md` → "Kimi Code" — the two deferred items

**Next:**
1. **Host blocker, not code:** no valid "Mac Development" signing identity (certs present, private keys missing). All verification used ad-hoc signing; a release/notarized build fails until it's restored in Xcode → Settings → Accounts.
2. Backlog: capture a media round-trip (`ReadMediaFile`) so the `image_url`/`audio_url`/`video_url` branches stop being unexercised.
3. Backlog: build a `kimi_prompt` prebump driver (`kimi -p` works) — but weekly real-session scanning stays the primary drift signal regardless.

## 2026-08-01 14:16 · claude-cloud-sessions-and-codex-meter · Cloud sessions in QM + Codex "reconnecting" fixed (pushed)
status: in-progress

**State:** Claude cloud sessions now render in the Quota Meter as runway rows showing "Cloud", and the Codex meter's permanent "reconnecting…" is fixed (owner-verified: Codex row populates with the app backgrounded). 25 commits pushed to origin/main (e881b78a..2d698b3f). Suite 1776/0/3.

**Decided / don't redo:**
- Cloud sessions leave ZERO local trace — no filesystem indexer can ever reach them. They ARE reachable at `GET claude.ai/v1/code/sessions` with `anthropic-version` / `anthropic-beta: ccr-byoc-2025-07-29` / `anthropic-client-feature: ccr` / `x-organization-uuid`. `/api/organizations/.../chat_conversations_v2` is the CHAT list and contains no code sessions — wrong namespace, don't retry it.
- Filter on `environment_kind == "anthropic_cloud"`, NOT the `cse_` prefix (all rows are `cse_`; 168 are `bridge`, which the local indexer already shows — verified).
- Presence = `status == active` AND (worker running OR `last_event_at` within 1h). `status == active` alone means only "not archived" — two sessions were idle 14h and 116 days.
- The pinned QM strip renders `RunwayPauseImpactRow` from the runway snapshot, NEVER raw `HUDRow`. Appending HUDRows renders nowhere — this cost ~6 rebuild cycles.
- Codex snapshot persistence (planned Task 3) was reviewed and DROPPED, not deferred — see plan for why.
- Tooling traps: os_log never reaches `log show` for this app; `strings` on the main binary is a 58KB stub (code is in `AgentSessions.debug.dylib`); curl is Cloudflare-403'd where URLSession gets 200. Use the DEBUG file write in `ClaudeCloudLiveModel.note()` for runtime evidence.
- Builds must be Developer-ID signed or the app is denied the claude.ai keychain item; tests need `CODE_SIGN_IDENTITY=- ... CODE_SIGN_ENTITLEMENTS=` (no Mac Development cert on this machine).

**Key files:**
- `AgentSessions/ClaudeCloud/` — client, catalog, live model, HUDRow mapper
- `AgentSessions/Views/AgentCockpitHUDView.swift` — `appendingClaudeCloudRows`, `cloudStatusLine`, runway slot budget
- `docs/superpowers/plans/2026-08-01-codex-meter-and-cloud-row-fixes.md` — task outcomes + why Task 3 was dropped
- `docs/backlog.md` — the three deferred items below

**Next:**
1. Decide the cloud-session SURFACE: presence badge on the Claude provider row vs runway rows. Owner questioned whether a rate-less row belongs in a consumption-ranked widget — likely right, since account quota already includes cloud usage. ~80 lines to switch; endpoint/filter/model unaffected.
2. Codex OAuth failure cooldown has no user-initiated bypass (30 min, `refreshNow` hits the same gate) — largest remaining real Codex defect.
3. Only if a Codex-side 429 is ever observed: make the `.idle` promotion reason-aware.

## 2026-07-22 13:09 · agent-format-check-2026-07-22 · Codex 0.145.0 verified; full format check + agent_watch hardening (pushed)
status: done

**State:** Triggered by "big change in Codex CLI session formats." Confirmed AS already supports Codex 0.145.0 — rollout JSONL unchanged; new `session_meta` fields (thread_source/session_id/structured source.subagent) parsed+tested; the state_5.sqlite thread index (now under `~/.codex/sqlite/`) is NOT read by AS. Ran full format check: **8 of 9 agents verified fresh**, 0 drift except Copilot (covered). All 4 commits pushed to origin/main (…→3b1a0cf0).

**Decided / don't redo:**
- Copilot 1.0.65 drift = two additive event types (`session.auto_mode_resolved`, `session.usage_checkpoint`); non-breaking (parser default→.meta). Covered in copilot schema_drift fixture + `testCopilotAutoModeAndUsageCheckpointEventsSurviveParsing`. Verified stays 1.0.65 (no version change).
- Hermes 0.17.0 IS verified at installed version via weekly local-schema evidence (state.db matches baseline, not stale). Do NOT install 0.19.0 — its `-z` oneshot is broken (returns "no final response" for EVERY provider, not auth; doctor shows core healthy), so updating would regress it to blocked_stale_sample.
- Bumped: Codex 0.145.0, Claude 2.1.217, OpenCode 1.18.4, Pi 0.81.1, Antigravity 1.1.1, Cursor 2026.7.20.
- Fixed two env issues (outside repo): broken `opencode` npm install (ran its postinstall.mjs → 1.18.4) and crashing `~/.local/bin/cursor` shim (`"$1"`→`"${1:-}"`).

**Key files:**
- `scripts/agent_watch.py` — `_run_cmd` now catches OSError (rc 126) so one unexecutable agent binary can't abort the weekly scan
- `docs/agent-support/agent-support-{matrix,ledger}.yml`, `docs/agent-json-tracking.md` — 2026-07-22 verification records

**Next:**
1. OpenClaw is the only truly-unresolved agent — needs a fresh OpenClaw/Codex OAuth sign-in, then `agent_watch.py --mode prebump --allow-real-home --agent openclaw`.
2. To push Hermes to supports_latest: repair its `-z` runtime → `hermes update` (0.19.0) → fresh prebump.

## 2026-07-21 10:08 · perf-program-close · Perf program closed & merged; release recommended over chasing AV parity
status: done

**State:** The 2026-07 perf program is fully closed: W7 list-feel accepted by owner, search click-through auto-jump landed (9456faa3, Opus-approved clean), close-out review MERGE-READY, and `main` fast-forwarded 7bf60ebd→9456faa3 (95 commits, suite 1,183/0, Release green) — unpushed at merge time. The Swift-6 `didApplyStage1Window` fix was spun off as a chip and landed separately (68cb0c34).

**Decided / don't redo:**
- NSTableView list spike DEFERRED on evidence (SwiftUI Table = 18/5,228 main-thread samples; the AgentsView gap is platform-layer, not a bug). Re-open condition documented in the W7 plan — don't re-chase without it.
- Strategy call answered: **release now**; resume perf only on real-world triggers (W8 = FSEvents + HUD leaf clocks, trigger = energy label sticking on a Release build).
- Energy-label flap explained, not a defect: 8–10 min energy-impact averaging + timer wakeups + Debug build; it cleared on its own.

**Key files:**
- `docs/perf-master-plan.md` — W2/W6/W7 outcome notes (the program index)
- `docs/superpowers/plans/2026-07-02-w7-list-feel.md` — Task 0 evidence, gate table, spike re-open condition

**Next:**
1. Push `main` when owner says push.
2. Release pass (`/deploy` flow: QA sweep → CHANGELOG/appcast → notarize) — offered, pending owner GO.
3. W8 only if the energy label sticks during normal use on a Release build.

## 2026-07-20 15:19 · growth-discovery-program · Blog + analytics live; discovery constraint identified as top-of-funnel
status: in-progress

**State:** Marketing/growth session (no app code touched). The Rollout blog is live with 6 posts + 2 future-scheduled, GoatCounter analytics is wired into all 8 site pages and collecting, and measurement finally shows *why* stars aren't moving.

**Decided / don't redo:**
- **Star rate did NOT move** across the whole campaign (~2.6/day = pre-campaign baseline). Constraint is **top-of-funnel: only ~30 repo visitors/day**; visitor→star is a healthy ~9%. Need 2.3× traffic, not better conversion.
- Downloads (+440/5d) are mostly **Sparkle auto-updates**, not new users — do NOT read them as acquisition, and don't build an in-app star nudge on that basis.
- Referrers: **Google 103 (SEO, #1), hermesatlas 16, chatgpt 11; Reddit/LinkedIn/X = 0.** Social is for credibility/ratio, NOT stars.
- **Directories are a spent lever** — Hermes Atlas works and is done; Claudetory/ToolHunter never published (7wk); rest are plugin-gated (no MCP feature). Don't submit more.
- **HN parked** (2 karma, 2 of 3 Show HNs flagged). awesome-opencode #381 is **maintainer-gated** (fork-PR CI needs maintainer approval) — stop poking it.
- OpenCode ecosystem PR auto-closed by a template bot → **re-submitted clean as #37567** (open, passing).
- X reply post-mortem: parent 34.8K views, our reply **4 views** — posted 5.5h late, buried in ~200 replies, no hook/image. Nested self-replies under someone else's thread are near-invisible. Fix = fast (<30min), top-level, with screenshot.
- Tooling (global, already written): `agent-browser` over CDP is now the default browser path (MCP chrome bridge is fallback + `~/.claude/bin/ensure-chrome-bridge.sh`); plus a hard rule never to ask the user to paste fetchable content.

**Key files:**
- `Marketing/STATUS.md` — read-first/update-last coordination dashboard + **content-pipeline registry** (two parallel Rollout threads collided on the 07-11/07-14 formats posts; registry prevents recurrence)
- `Marketing/GROWTH_TRACKER_1k-summer.md` — goal math + `stars-log.csv` (launchd daily logger)
- `Marketing/GROWTH_ANGLES.md` — strategy reset + answer-first reply drafts
- `Marketing/PRODUCT_HUNT_KIT.md` — **finalized**: tagline locked, maker comment, paint-by-numbers video storyboard

**Next:**
1. **Goal reality check:** 721 stars, 47 days, ~2.6/day → lands ~843. 1k by Sept 1 needs a *spike*, not compounding content.
2. **PH launch** is the only controllable spike — owner records 4 short clips per the storyboard + picks a Tue/Wed/Thu.
3. Owner sends queued drafts: 3 answer-first Reddit replies, 2 expansion posts (r/ChatGPTCoding = discussion format, no link), comparison-article outreach.
4. Optional build: X watcher to catch high-reach limit/cost posts within ~10 min (the fix for the 4-view problem).

## 2026-07-19 21:15 · subagent-grandchildren-drop · Grandchild sessions no longer dropped from the list
status: done

**State:** Fixed the pre-existing `SubagentHierarchyBuilder` bug where a session that is BOTH a child and a parent had its own children silently dropped from the session list (not nested, not flattened — absent). Flatten loop replaced with an iterative DFS over the whole subtree. TDD: 3 tests written and watched fail first (failure was exactly `["root","review-child"]` missing the grandchild), then full suite green 1725/0/3-skipped. Committed `d1d8de2e` on main, unpushed.

**Decided / don't redo:**
- `depth` now carries the true level (2+) instead of clamping to 1 — every UI consumer tests `depth > 0` / `== 0`, so it renders correctly today and keeps real structure available.
- Nested parents get honest `hasChildren`/`childCount` (also makes them collapsible); `collapsedParents` honored at every level.
- `emitted` set is a cycle guard only — a cycle is NOT constructible through the public API (role-only index excludes subagents as candidate parents; explicit chains follow real spawns). Don't write a test for it.
- Census caveat: `parent_thread_id` lives at `source.subagent.thread_spawn.parent_thread_id`, NOT at payload root. A root-level probe returns a false 0. Corrected census confirms 150 grandchildren, all `('thread_spawn','review')`.
- Left `docs/summaries/2026-07.md` uncreated — that `agents.md` convention has been dormant since 2026-06; didn't restart it unilaterally.

**Key files:**
- `AgentSessions/Services/SubagentHierarchyBuilder.swift:124` — the DFS flatten
- `AgentSessions/Views/UnifiedSessionsView.swift:3919` — indent moved out of the chevron's `else` branch (nested rows can now have children and would have rendered flush-left)
- `AgentSessionsTests/SessionParserTests.swift:1735` — 3 new tests (grandchild survives, collapse root, collapse mid-level)

**Next:**
1. Owner visual QA: a `review` subagent row with thread children should now show a chevron + count and indent one level in.

## 2026-07-19 21:15 · codex-live-status-parent-thread · QM/Runway now read top-level parent_thread_id
status: done

**State:** Committed `cb1c44f2` on main, unpushed. Closes follow-up 2 of the `codex-guardian-subagent` entry below: `CodexActiveSessionsModel.parseActiveSubagentSessionMeta` and `CodexRunwayModel.parentSessionID(from:)` now fall back to `payload.parent_thread_id`, so a RUNNING guardian is attributed to its parent instead of showing as an independent active session. Full suite 1725/3 skipped/0 failures.

**Decided / don't redo:**
- Neither live path classifies subagent *type* — they only ever read the parent link — so `{"subagent":{"other":"guardian"}}` needed no dedicated branch here, just the top-level fallback.
- Gate widened from dict-only to any `subagent` value, so the string form `{"subagent":"review"}` now resolves a parent too. Intentional: matches `SessionIndexer` (f7de3891). Real behavior change beyond guardians.
- Fallback stays gated on a subagent source. Corpus check: 961 rollouts carry `parent_thread_id`, **all** subagent-sourced, 0 non-subagent — so the guardrail is defensive only, kept to keep the 3 parse sites textually aligned.
- Attribution is verified by test against a fixture confirmed field-identical to the real guardian `session_meta`, NOT by observing a live guardian. That gap is open.

**Key files:**
- `AgentSessions/Services/CodexActiveSessionsModel.swift:1295` / `AgentSessions/CodexStatus/CodexRunwayModel.swift:1755` — the two fixed reads
- `AgentSessionsTests/CodexActiveSessionsRegistryTests.swift` + `CodexUsageParserTests.swift` — 6 new tests (guardian, string-form, non-subagent guardrail × both paths)

**Next:**
1. Owed: `docs/CHANGELOG.md` bullet — skipped because a parallel session has an unstaged bullet in that file and `git commit -- <path>` would sweep it in. Add after their work lands.
2. Strike "Live-status guardian attribution" from the out-of-scope list in `docs/superpowers/plans/2026-07-19-codex-guardian-subagent-fix.md:472`.
3. Owner QA on the next real guardian to confirm live behavior.

## 2026-07-19 21:14 · codex-guardian-subagent · Cowork/work badges + guardian duplicate-row fix; all committed, unpushed
status: in-progress

**State:** Two features + one bug fix landed on main, 9 commits `57655242..e1312475`, NOT pushed. (1) Claude Cowork sessions now carry a `cowork` badge with live sidecar titles/archive parity (second overlay root); (2) Codex Desktop sandboxed tasks (cwd `~/Documents/Codex/<date>/<slug>`) carry a `work` badge — label chosen from Codex's own `codex_work_desktop` marker, deliberately NOT reusing Anthropic's "Cowork" branding for an OpenAI surface; (3) Codex guardian (approval-reviewer) subagents stopped duplicating their parent's row. Full suite 1716/3 skipped/0 failures. Opus whole-branch review READY TO MERGE. Verified end-to-end on the real corpus after reindex: 3321 codex rows, exactly 70 `guardian`, reported pair resolves parent→child, 0 guardians holding the parent's internal id.

**Decided / don't redo:**
- Codex needs no Cowork-equivalent ingestion: all 83 `~/Documents/Codex` threads already point `rollout_path` back into `~/.codex/sessions`. Nothing separate to discover.
- ChatGPT desktop chats + claude.ai web chats are NOT locally readable (encrypted `.data` blobs / fragmentary LevelDB). Don't re-investigate.
- Nesting via transcript-body `Reviewed Codex session id:` text = rejected; `payload.parent_thread_id` + existing cwd inference already suffice.
- All classifiers are path-/cwd-/subagent_type-keyed because hydrated rows have NULL surface metadata.
- Two commits here (`1ca28990`, `e1312475`) are a *parallel* session's stale work, committed on owner request; that session was still running.

**Key files:**
- `AgentSessions/Services/SessionIndexer.swift` — guardian `{"subagent":{"other":…}}` branch, BOTH parse sites (required: SearchIngest writes meta via `parseFileFull`)
- `AgentSessions/Indexing/DB.swift` — `codex_guardian_subagent_reindex_v1` corpus-preserving marker
- `docs/superpowers/plans/2026-07-19-codex-guardian-subagent-fix.md` + `…-claude-cowork-labeling.md` — executed plans

**Next:**
1. Owner QA, then push on GO.
2. Two follow-ups running as separate sessions: grandchild rows silently dropped in `SubagentHierarchyBuilder` flatten (~150 rows, pre-existing); QM/Runway not reading top-level `parent_thread_id`.
3. Still queued, untouched: Runway should read the Cowork sidecar root (`ClaudeRunwaySnapshotLoader:23` → `defaultRoots()`); fix stale "account is not Premium" line in `docs/superpowers/the-rollout-voice.md`.

## 2026-07-19 18:32 · usage-connection-resilience · QM "reconnecting forever" root-caused + fixed; QA/push pending
status: in-progress

**State:** Diagnosed today's recurrence: NOT the 4.3.1 expired-token bug — (1) Cloudflare edge 429 on `api.anthropic.com/api/oauth/usage` (Retry-After up to ~47 min; dev relaunch churn burns the tiny quota) and (2) stale-cached-token 401 race (CLI refreshes Keychain, manager 401s with 10-min-cached copy, delegated refresh sees "no change", credential-gates). Fixes on local main, commits ad3ebc04..57655242 via SDD: immediate 401 retry with re-read Keychain token; web fallback activates during 429-with-cache; all reconnecting cells (QM/menu bar/footer) now render the real cause via `QuotaData.reconnectingCaption`; socketless orphan sweep testable + ps-timeout no longer silently skips (3-day orphan probe PID 46300 killed manually). Suite 1706/0 GREEN; Opus whole-branch review READY TO MERGE. NOT pushed; owner visual QA pending (build in `.deriveddata-manual`).

**Decided / don't redo:**
- Non-goals locked: no dimmed stale meters, no `.idle` copy change, no retry-cadence change vs Retry-After.
- Accepted minors: UsageMenuBar caption magic-string compare; single-hash 401-retry guard (oscillation not field-reachable).
- Diagnostics that work: `/usr/bin/log show --info --predicate 'subsystem == "com.triada.AgentSessions" AND category == "ClaudeOAuth"'` (`log` is shell-shadowed — full path); Keychain mdat via `security find-generic-password -s "Claude Code-credentials"`; `/tmp/claude/statusline-usage-cache.json` mtime = last endpoint 200.

**Key files:**
- `AgentSessions/ClaudeStatus/ClaudeOAuth/ClaudeUsageSourceManager.swift` — 401 fast path + 429 web-fallback kick
- `docs/superpowers/plans/2026-07-19-claude-usage-connection-resilience.md` — executed plan

**Next:**
1. Owner QA: relaunch from `.deriveddata-manual`, confirm captions + fast recovery.
2. Push on owner GO; fold into next release notes.

## 2026-07-19 13:49 · qm-hard-probe · Probe feature + usage-accuracy fixes shipped; 4.6.1 release pending
status: in-progress

**State:** All pushed to `main` (ef7bd125..644f3446): QM toolbar probe button + provider menu backed by new `ProbeCoordinator` (single acceptance gate for ALL probe surfaces; QM double-click removed), in-row probing/failed feedback at 3 render sites, entry points rewritten busy-first/always-completing; plus burn-rate provisional-path cap (subagent sessions overstated ~1.6-3.6x) and the idle-latch fix (web-fallback data was hidden behind "no active session" forever). Suite 1690/0; owner QA passed; 3 Codex reviews + Opus whole-branch review clean (last P2 fixed in 644f3446). Owner decided 4.6.1 (patch), 2026-07-19 — despite the removed QM double-click gesture arguing for a minor bump.

**Decided / don't redo:**
- AS-owned OAuth (P2) re-confirmed CANCELLED (ban risk). Desktop-app sessions do NOT refresh the CLI keychain token — only a terminal `claude` run does (proven live 2026-07-18).
- Probe = manual only; auth-suppressed probes render as no-op, never "probe failed"; `.alreadyRunning` = silent no-op everywhere.
- Kept "dead" `CodexUsageModel.hardProbeNow(Bool)` — its tests pin the entry-point contract. Strip double-click no longer refreshes reset credits (accepted).

**Key files:**
- `AgentSessions/Shared/ProbeCoordinator.swift` — acceptance gate; buffering/generation/one-shot semantics documented in header.
- `docs/superpowers/specs/2026-07-18-qm-hard-probe-design.md` + plan — the contract source of truth.
- `.superpowers/sdd/progress-qm-probe.md` — SDD ledger for the 6-task run.

**Next:**
1. Release 4.6.1: `deploy bump patch` → changelog → `deploy qa` (stamp) → notarize → appcast; notes drafted via release-notes skill (headline: idle-latch fix + probe button + burn-rate accuracy; note QM double-click removed).

## 2026-07-18 12:31 · site-chrome-unification · Landing header + style unified across guides & blog
status: done

**State:** Guides and The Rollout blog now use the landing page's sticky nav header, design tokens, and full light+dark mode. Committed `6f0c96ec`, pushed to `main`, GitHub Pages built (no errors), verified live on blog + guides.

**Decided / don't redo:**
- Chose Approach A (rework the shared stylesheet + swap header markup); rejected Approach B (Jekyll-ify the 6 static guides + extract landing CSS) as out of scope.
- Accepted trade-off: design tokens are duplicated between `docs/index.html` (inline `<style>`) and `guides/guide.css` — a future landing redesign needs a matching `guide.css` edit. Kept to hold zero risk on the landing page. Landing page + `guide.js` intentionally untouched.
- Sub-page nav is the **simplified** variant (brand + The Rollout + GitHub★), reusing `guide.js`'s `#github-stars` IDs — not the landing's full nav.
- Local `jekyll build` needs `LANG=en_US.UTF-8` (theme-injected `style.scss` trips US-ASCII); pre-existing, non-issue on Pages.

**Key files:**
- `docs/guides/guide.css` — now the shared design system (tokens + `.nav` + tokenized body + footer band).
- `docs/blog/blog.css` — trimmed to blog-only rules; bespoke dark-mode block removed (global via tokens).
- `docs/_layouts/blog.html` + `docs/guides/*.html` ×6 — header swapped to unified `.nav`.
- `docs/superpowers/specs/2026-07-18-site-chrome-unification-design.md` — design record.

**Next:**
1. Nothing required — shipped. Optional future: fully DRY the landing/guide tokens (Approach B) if the site gets a bigger redesign.

## 2026-07-18 10:59 · agent-support-format-check · Weekly format check (Claude mode event) + OpenClaw auth wall
status: done

**State:** Weekly `agent_watch.py` check done and committed+pushed (`b65aa748` format-check, `21a8738b` handover) — Claude went high/format_drift_detected → medium. OpenClaw is the one open item: session **format verified drift-free**, but version pin stays at 2026.6.11 (can't mint a fresh sample — auth wall). Full suite green (1650/0). Blog drafts from the earlier session are already committed+pushed (`38225903`); the flagship still needs the rewrite (see Next).

**Decided / don't redo:**
- Claude 2.1.211 `mode` event ({type,mode,sessionId}, mode=normal, 3638×) is **non-breaking** — resolves to `.meta` via the `SessionEventKind.from` fallback. Pinned by `testClaudeSchemaDriftModeEventSurvivesParsing`. Not a hotfix; already-shipped 4.6 handles it.
- Prebump is **blind to interactive-only event families** (`mode`) — one-shot `-p` never emits them; trust the weekly scan for those. Recorded in ledger/tracking.
- OpenClaw `refresh_token_reused` is NOT a sandbox artifact — a real `openclaw agent --local` fails too. Its OpenAI token store (`openclaw-agent.sqlite`) is separate from Codex's and its token is dead. Fix is **user-side re-auth** of OpenClaw's openai provider (or static `OPENAI_API_KEY`) — don't retry-thrash, don't chase the gateway.
- **`openclaw update` bricked the gateway** (Memory Core legacy→canonical index migration conflict); `doctor --fix` did NOT clear it. User doesn't use the gateway — left **stopped/quiesced** on purpose. Don't run `openclaw update` casually.
- Corrected stale metadata: matrix+ledger said 4.3.2 though app shipped 4.6 → set to 4.6.
- Also used the existing `skills/agent-session-format-check` + `agent_watch.py` — don't hand-roll a session parser (I did once this session; wasteful).

**Key files:**
- `docs/agent-support/{agent-support-matrix.yml,agent-support-ledger.yml}`, `docs/agent-json-tracking.md` — verified-version records (append-only ledger).
- `Resources/Fixtures/stage0/agents/claude/{small,schema_drift}.jsonl` + `AgentSessionsTests/Stage0GoldenFixturesTests.swift` — `mode` fixture + test.
- `docs/_posts/2026-07-14-how-coding-agents-remember.md` + 3 sibling Rollout drafts — committed but flagship needs rewrite.

**Next:**
1. (Optional) OpenClaw version-pin bump to 2026.7.1: user re-auths OpenClaw openai provider → `openclaw agent --local --agent main -m hi` → weekly scan → bump matrix/ledger/tracking. Format itself already verified.
2. Rewrite the flagship blog post (9 agents incl. Antigravity protobuf + Qwen/Factory; three storage philosophies; refresh stale Codex 126→136 KB number; "withdrawal of legibility" thesis).
3. Correct the model-field claim in the published `2026-07-11-where-agents-store-history.md` (Claude DOES write per-event `message.model`) — task chip still open.

## 2026-07-16 22:54 · claude-auth-idle-webapi · Calm idle-token QM state + Web API FDA fix
status: done

**State:** All committed on `main`: idle-token state `3e170854`, Web API cause-aware path `8076b058`, Debug signing `6160a591`, Opus review fixes `0c9457a8`. App relaunched from `.deriveddata-manual` (now Apple Development-signed). Full test suite green. Only user step left: one-time FDA re-grant to the debug app, then "Test Web API" in Preferences → Usage Tracking.

**Decided / don't redo:**
- QM "Claude auth expired" after ~24h inactivity is a routine token lapse → new non-alarming `UsageAuthState.idle` ("no active session" moon cells); alarm only if CLI reports signed-out or a *fresh* token still 401s (per-episode token fingerprint).
- `claude auth status` (CLI 2.1.207) does NOT refresh tokens — the delegated-refresh assumption is false; only a real Claude session refreshes the keychain token. AS-owned token refresh stays cancelled (2026-07-08 spec §1).
- Web API path was dead from TCC: app can't read Safari Cookies.binarycookies without Full Disk Access, and ad-hoc Debug signing invalidated FDA grants on every rebuild (cdhash-pinned). Debug now signs with Apple Development (team 24NDRU35WD) → grants survive rebuilds.

**Key files:**
- `AgentSessions/ClaudeStatus/ClaudeOAuth/ClaudeUsageSourceManager.swift` — idle publication + web fetch loop
- `AgentSessions/ClaudeStatus/ClaudeOAuth/ClaudeWebCookieResolver.swift` — typed ReadOutcome (.permissionDenied/.noSession)
- `AgentSessions/Views/Preferences/PreferencesView+Usage.swift` — "Test Web API" self-test callout

**Next:**
1. User: remove stale FDA rows, add `.deriveddata-manual/.../AgentSessions.app`, restart, run "Test Web API".
2. Visual QA of the idle state happens at the next natural token lapse (~1 day without Claude sessions).
3. Consider Safari Profiles limitation (non-default profile login reads as .noSession) if users report false "no session".

## 2026-07-16 22:37 · release-4.6 · Ship 4.6 (Claude paste-a-cookie usage) + app-staple notarization fix
status: done

**State:** 4.6 fully deployed, verified, and announced. `main` level with `origin/main`; GitHub Release, appcast (4.6), and Homebrew cask all live. Issue #50 closed.

**What shipped:** Headline = paste-a-cookie Claude web usage (already coded pre-session). This session's real work = committing the uncommitted **app-staple notarization fix** (Info.plist `CFBundleExecutable`/`CFBundlePackageType`; build script now notarizes+staples the .app *then* the DMG — 2x notary submissions, normal not a hang) and running the deploy. First release carrying that fix.

**Decided / don't redo:**
- Manual smoke was **skipped** per owner ("deploy anyway"); automated gates (build, 1649 tests, 116 py release tests, no warnings) were GO. Notary auth comes from ignored `tools/release/.env` (App Store Connect API key) — not env vars in the shell.
- Verified the fix end-to-end on the shipped DMG: `stapler validate` passes on the app *inside* the DMG + on the DMG; `spctl --assess --type execute` → "accepted / Notarized Developer ID". This is the #50 diagnostic.

**Next:**
1. Nothing required — release done. Watch for any @efenex reply on #50 (closed; they can reopen). Optional post-release: Sparkle auto-update + `brew upgrade` smoke on a clean machine.

## 2026-07-16 17:58 · qm-lens-highlight-recurring-hint · QM recurring right-click hint + active-lens underline
status: done

**State:** Both QM UX fixes implemented, build green, 2 enum tests pass, app relaunched for QA. Uncommitted on `main`.
1. On-Demand chrome: `Right-click for controls` hint no longer retires — recurs on every hover (right-click is the only route back to the toolbar). 2. Agent row underlines the `5h`/`Wk` symbol matching the active runway lens (subtle grey, 1pt, symbol-only — not the `: `); token/$ underline neither; picked-but-absent window underlines nothing.

**Decided / don't redo:**
- Rejected a hover reveal *button* (drag-target fight) — kept right-click + recurring text hint. Underline chosen over a separate lens badge (owner: reuse existing `5h:/Wk:` labels, no new chrome). Final underline style: grey `.secondary.opacity(0.6)`, symbol-only, NOT bright accent (walked back from accent 1.5pt).
- Removed dead `quotaMeterChromeRevealedOnce` plumbing entirely (AppStorage + PreferencesKey + reset + `retired`/`hintRetired` params).

**Key files:**
- `AgentSessions/CodexStatus/UsageDisplayMode.swift` — `QuotaMeterChrome.showsRightClickHint`/`armsDwellTimer` (params dropped)
- `AgentSessions/Views/AgentCockpitHUDView.swift` — file-scope `RunwayLensWindow`/`activeRunwayLensWindow`/`runwayLensLabel`; applied at 6 label sites (`HUDLimitsProviderText` aligned+nonaligned+bottleneck, `HUDLimitsDetailPanel.detailRow`)
- `docs/superpowers/specs/2026-07-16-qm-lens-highlight-recurring-hint-design.md` — spec

**Next:**
1. Owner visual QA (both compact + Full cockpit); then commit when asked.

## 2026-07-16 17:49 · repo-triage-automation · Daily GitHub triage tool (built, right-sized, live)
status: done

**State:** `tools/triage/` shipped + installed as a daily 08:00 LaunchAgent: gathers open issues/PRs/comments + recent releases via `gh` → drafts a digest + suggested replies with a TOOL-LESS `claude -p` (data inlined in the prompt, replies parsed from stdout) → macOS notification. You skim `out/<date>/digest.md` and post with `reply.sh <id>` (shows text, y/N). Full suite green (7 files); real-claude confinement gate 9/9; verified end-to-end THROUGH launchd. Pushed to origin/main through `626dfbe6`. Posted R2 live on homebrew-agent-sessions#3.

**Decided / don't redo:**
- Flag-based agent confinement (`--allowed/--disallowedTools`) is a pre-approval list, NOT a sandbox — proven inadequate (reads/writes outside not blocked; Task/Agent/Skill still available → injection could spawn an unrestricted subagent). Fix = the TOOL-LESS architecture; do NOT reintroduce file-tool scoping.
- Right-sized from an over-engineered build: cut auto-ack tier + guardrails, apply.sh tiers, lock, status.json/catch-up, retention, idempotency ledger, state.json. Keep it minimal for a tool the user approves everything on. (memory: feedback_right_size_personal_tools)
- launchd runs a bare PATH and `claude` is in `~/.local/bin` — install.sh bakes resolved tool dirs into the plist PATH. Always verify installed jobs by triggering THROUGH launchd, not just manually.

**Key files:**
- `tools/triage/README.md` — how it works + install/use; `run-agent.sh` — tool-less agent + stdout delimiter parse; `reply.sh` — hardened manual post path
- `docs/superpowers/specs/2026-07-16-repo-triage-automation-design.md` — design + security findings (right-sized banner)

**Next:**
1. Nothing required — runs tomorrow 08:00; skim the digest, `reply.sh <id>` as needed. Uninstall: `bash tools/triage/uninstall.sh`.
2. Product (not tool): issue #50 (notarization) still open — confirm whether v4.5 contains the stapling fix, then close the loop with the reporter.

## 2026-07-16 14:34 · claude-web-manual-cookie · Claude web usage via pasted session cookie
status: done

**State:** Paste-a-cookie Claude web usage shipped and owner-QA-confirmed working (Settings → Usage Tracking → Data source "Web API only" → paste sessionKey → Test now = "Working"). Committed to local `main` (`33fcda27` feature + `95e73b43` review fixes), NOT pushed. Full suite 1649 pass.

**Decided / don't redo:**
- Root cause proven on-machine: claude.ai `sessionKey` is NOT in any readable binarycookies file on modern Safari; path-fix / SweetCookieKit can't rescue Safari. Chose SAFE MANUAL COOKIE PASTE (CodexBar's actual Claude approach), NOT embedded WKWebView login (spec Plan A — rejected as heavier/riskier).
- sessionKey stored in Keychain (never plaintext UserDefaults). `extractSessionKey` is name-anchored (split on ';', match pair named exactly `sessionKey`); self-test uses `ClaudeWebUsageClient.fetch(bypassCache:)` so it validates live, not from the 3-min /tmp cache.

**Key files:**
- `AgentSessions/ClaudeStatus/ClaudeOAuth/ClaudeManualWebCookie.swift` — extractor + Keychain store (PRIMARY web source).
- `AgentSessions/ClaudeStatus/ClaudeOAuth/ClaudeWebCookieResolver.swift` — 7 typed outcomes + value-free diagnostics (Safari reader now legacy fallback).
- `AgentSessions/Views/Preferences/PreferencesView+Usage.swift` — paste UI + Test-now self-check.

**Next:**
1. Push when the parallel work lands (both commits are local-only on `main`).
2. Optional, deferred code-review findings: source-manager tests read real Keychain via `.shared` (non-hermetic); `save()` conflates keychain-write-fail with invalid-paste message; bare token containing `=` rejected; synchronous Keychain read on the actor.

## 2026-07-16 14:34 · claude-usage-wedge-fix · Claude usage stuck-until-relaunch + FDA flap diagnosis
status: done

**State:** 4.5 shipped/pushed earlier this session. Claude-usage fixes pushed to `origin/main` (`4d81b789`). Bug 1 (usage wedges on "no active session" for hours until relaunch) fixed + self-heals; Bug 2 (web cookie path) handled by a parallel session; FDA flap diagnosed as a dev artifact (no code).

**Decided / don't redo:**
- **Bug 1 root cause = one-shot `didAttemptDelegatedRefresh` latch** (reset only by OAuth success). Fixed by replacing with a 10-min throttle (`shouldAttemptDelegatedRefresh`/`lastDelegatedRefreshAt`), cleared on `refreshNow` (double-click QM / wake force it). Commit `6a9242a3`, mutation-verified test.
- **Bug 2** (Safari cookie path broken on macOS 14/15 — sessionKey not in the legacy binarycookies file): parallel session shipped **manual cookie paste** (`33fcda27`, `95e73b43`), NOT the embedded-WKWebView login in the spec. Spec is marked superseded.
- **FDA flap** = dev builds share bundle id `com.triada.AgentSessions` with the official app; TCC keys FDA to signature so the grant flaps. NOT a shipping bug. Do NOT do the Debug-bundle-id split — coupled to `AppRuntime.isHostedByTooling` (would disable filesystem probing in all debug builds) + hardcoded self-probe ids. Fix = build-only, don't `open` dev builds.

**Next:**
1. User: one-time FDA cleanup — remove "AgentSessions" from Full Disk Access, re-add only `/Applications/AgentSessions.app`.
2. Optional follow-ups from Codex on Bug 1: hidden-surface OAuth recovery (credential-watch never wakes OAuth) and `.expired` tmux suppression — left intact, not needed for the fix.

## 2026-07-16 11:27 · notarization-staple-50 · Fix Gatekeeper "could not verify free of malware" (issue #50)
status: in-progress

**State:** Root-caused issue #50 by inspecting the shipped 4.4/4.5 DMGs: the app is signed **and notarized** (cdhash registered), but the release only stapled the **DMG**, never the **.app** inside it → Gatekeeper does an online check at first launch that fails offline/behind proxies. Fix applied to the release pipeline + Info.plist; **uncommitted on `main`, not yet released**. Replied to reporter on GitHub with a safe workaround, promised a fixed build today.

**Decided / don't redo:**
- The app WAS notarized — proven: `stapler staple AgentSessions.app` fetches a live ticket. Do NOT resubmit from scratch; it was purely a missing staple step.
- Pipeline now notarizes+staples **both** the app zip AND the DMG → **two `notarytool` submissions per release (~2x notary wait). That's expected, not a hang.**
- Sync path (`NOTARIZE_SYNC=1`) left un-hardened on purpose: the `stapler staple` step after each notarize is the real Accepted-gate (no ticket → hard fail under `set -e`).
- Missing `CFBundleExecutable`/`CFBundlePackageType` also made code identity fall back to the bundle filename (renaming breaks cdhash) → added both to Info.plist.

**Key files (all uncommitted):**
- `tools/release/build_sign_notarize_release.sh` — new order: sign → zip → notarize → staple+validate app → DMG → notarize → staple+validate DMG.
- `tools/release/deploy-agent-sessions.sh` — smoke test now asserts `stapler validate` on BOTH the app and the DMG (covers resume paths); pipeline comment updated.
- `AgentSessions/Info.plist` — added `CFBundleExecutable`=AgentSessions, `CFBundlePackageType`=APPL.
- Reference doc for the user's *other* macOS app: scratchpad `macos-notarization-staple-check.md` (portable check).

**Next:**
1. User is doing other bug fixes, then cutting a new release today — these staple changes ride along automatically (deploy → build script). Expect the doubled notary wait.
2. After release, update issue #50 and confirm the shipped app passes `stapler validate`.

## 2026-07-14 21:21 · runway-dollar-burn · Session Runway $ burn: correct, stable, all pushed
status: in-progress

**State:** `$` burn (Phase 1+2) is complete and all pushed to `main` (`f09241b5`), suite green at 1601 — but **committed, not released**: 4.4 shipped without it, so no user has it yet. Four review passes fed it (Fable, Codex@low, /code-review, Codex@high — only the high-effort Codex pass earned its keep).

**Decided / don't redo:**
- **Route B**: price what we can, DROP what we can't; nil only when nothing is priceable. Do not revert to "any unpriced model → whole provider falls back" — that caused the $/tk flap on every 5s refresh.
- **Reasoning is already inside `output_tokens`** (verified: `total == input + output`) and is billed at the output rate. Codex@high raised subtracting it as a P1 — it's wrong; subtracting understates. Don't "fix" it.
- **`<synthetic>`** (Claude) is not a model; it carries usage but all zeros → zero-rate slice, exempt by design. Do NOT add a price key. (If Claude ever gives it real tokens, every Claude session would drop from `$`.)
- **One `>=` acceptance rule** for prices. Strict-cache (`>`) was tried and reverted: it discarded same-date corrections on relaunch. Editing `docs/prices.json` MUST advance `updated`, or clients ignore it.
- **Opus is $5/$25**, not $15/$75 (was 3x over). Fable/Mythos $10/$50 — pricier than Opus.
- Model resolution: **last** `turn_context`, not the first, via a scan frontier. Cache-first was the bug; a warm cache masked a `/model` switch.
- Sonnet 5 intro $2/$10 ends 2026-08-31 — we deliberately bundle the stable **$3/$15**. No action at expiry.

**Key files:**
- `AgentSessions/CodexStatus/CodexRunwayModel.swift` — `RunwayModelComponent` (per-model pricing), `dollarSnapshot`, model resolution + frontier cache.
- `AgentSessions/CodexStatus/RunwayPriceTable.swift` + `docs/prices.json` — must stay **identical**; Pages serves the latter to shipped apps.
- `skills/agent-session-format-check/SKILL.md` §2a — price-freshness maintenance (monthly + any model launch); the scan cannot catch price drift.

**Next:**
1. **Release it** — `$` burn is unreleased; the "your session is burning $X/h at API rates" meter is a strong release-notes story.
2. Open by choice: one unknown-model subagent drops the whole session from `$` (Codex finding #3 — fails safe, benign today since subagents run priced models).
3. Owner QA of `$` across a fan-out session (opus parent + sonnet subagents) — measured 1.13x overstatement before the per-model fix; should now read ~$28.52 not ~$32.11.

## 2026-07-14 14:19 · opencode-qm-usage · Research: OpenCode usage/limits in Quota Meter
status: in-progress

**State:** Research/eval only, no code changes. OpenCode is already first-class for history (parser + `opencode.db` SQLite reader + JSON) AND already in the QM live-session list (`supportsLiveSessionSource(.opencode)==true`; PresenceEngine discovers opencode via ps/lsof; Cockpit `supportedSources` includes `.opencode`). The ONLY missing piece vs Codex/Claude is **usage** (5h/week limits + Session Runway).

**Decided / don't redo:**
- The blocker for an opencode usage bar is the **consumption number**, NOT the runway. Codex reads logged `rate_limit` events from its own jsonl; Claude reads `api.anthropic.com/api/oauth/usage`. OpenCode exposes neither — no local window-consumption, and the Zen balance API is still an open/unscheduled request ([sst/opencode #10448](https://github.com/anomalyco/opencode/issues/10448)). CodexBar got the same ask ([#1006](https://github.com/steipete/CodexBar/issues/1006)) and closed it without shipping.
- OpenCode Go/Zen has the same window shape ($12/5h, $30/wk, $60/mo) but usage is dashboard-only. BYO-key users (the majority, incl. this repo owner — `~/.local/share/opencode/auth.json` = anthropic only) have **no window to meter at all**.
- Local message files DO carry per-msg `tokens{input,output,reasoning,cache}` + `cost` + `time`+`sessionID` (verified on disk) → a token-burn meter is computable offline. BUT observed `cost:0` on a Zen (`providerID:opencode`, `big-pickle`) msg → local cost may not populate for Go; token→$ conversion would drift. Any locally-computed bar is an ESTIMATE, not provider-authoritative like Codex/Claude — reputational risk with this accuracy-minded audience.
- Growth verdict: don't build the meter for stars. The high-leverage free move is a community post about EXISTING opencode support (history+search+resume+live sessions). Reserve the usage-meter build for when #10448 ships (then "first authoritative opencode usage tracker" is a real headline; CodexBar punted).

**Next:**
1. If pursuing: $5 Go spike to verify whether opencode writes non-zero local `cost` for Go usage — that single fact decides estimate-bar viability vs wait-for-#10448.
2. Marketing: reusable OC-outreach prompt was drafted in-chat (accurate do-not-claim block: NO opencode usage/quota/runway claims). Offer to save as `Marketing/PROMPT_opencode-outreach.md` and/or run it to produce Reddit + X drafts.
3. Parser note if building token-burn: `OpenCodeSessionParser`/`OpenCodeSqliteReader` read message PARTS, not message-level `tokens`/`cost` — that's the extension point.

## 2026-07-13 18:58 · codex-usage-window · Codex 5h-drop: length-based window routing
status: done

**State:** Shipped to main (pushed): `44339507` (main fix) + `982350ae` (follow-up); full suite green (1571). OpenAI temporarily dropped Codex's 5h window (weekly now arrives in `primary`, `secondary` null) → parsers mislabeled weekly as "5h". Now routed by `window_minutes` length (not slot) via new `CodexRateLimitWindowClassifier` across all 4 parse sites; drift guardrail; runway re-pointed to weekly when 5h absent; 3-state display (real% / "no limit" / "can't verify"). Auto-recovers when the 5h window returns.

**Decided / don't redo:**
- Route by length, NOT slot. No-length response → historical positional fallback; reset-distance deliberately unused (it broke length-less CLI-RPC fixtures).
- "can't verify" is ONLY partial drift (one good + one drifted). Fully-unplaceable response → nil → **reconnecting**, never the alarm (`982350ae` reverted the over-eager zero-window surfacing that misfired during the normal Codex connect window; length-less lone CLI-RPC window was the trigger).
- Claude "no active session" after (re)launch = transient token-refresh reconnect, NOT a regression (chased hard; keychain/signature theories were wrong; `ClaudeStatus/` unchanged since v4.3.2). Wait it out before diagnosing.
- Keep the 5h m/h "yardstick" via `RunwayProviderBaseline.windowMinutes` (default 300 → Claude untouched).

**Key files:**
- `AgentSessions/CodexStatus/CodexRateLimitWindowClassifier.swift` — shared length classifier + guardrail.
- 4 parse sites: `CodexStatusService`, `CodexCLIRPCProbe`, `CodexOAuth/CodexOAuthUsageFetcher`, `CodexRunwayModel`.
- `AgentSessions/Views/{CockpitFooterView,AgentCockpitHUDView}.swift` — display states + presentationState reconnecting guard.
- `docs/superpowers/specs/2026-07-13-codex-usage-window-classification-design.md` — design + known limitations.

**Next:**
1. Confirm the CLI-RPC `window_minutes` field name against a live `/status` RPC (currently guessed camelCase; length-less path falls through safely).
2. Optional: weekly-projection precision — thread exact-Double remaining-% through the snapshot so the ▸ run-out token fires on the weekly window (deferred; rows still render).
3. `CHANGELOG.md` [Unreleased] entry for this fix (left to owner; still uncommitted along with `RepoHandover.md`).

## 2026-07-13 18:01 · migration-corpus-guardrail · Corpus-preserving reindex primitive + guardrail
status: done

**State:** Shipped to main (pushed). Schema-migration wipe markers no longer need to nuke the FTS corpus: added `reindexSessionMeta(sources:)` that re-derives `session_meta` only, plus a guardrail comment at the marker site and `MigrationCorpusPreservationTests`. 1554 tests green. Commits: `3e549ca3` (code), `38225903` (parallel blog/spec docs), `2246d81a` (parallel perf handover).

**Decided / don't redo:**
- Scope kept deliberately minimal (owner's call): helper + guardrail test ONLY. NO rewrite of the 5 existing wipe markers (one-time, already applied — near-zero value) and NO progress UI.
- Root insight: only `session_meta` must be wiped to force a re-derive — the core indexer's "missing hydrated" supplement repopulates it. Wiping `session_search`/`session_tool_io` was pure collateral and the actual cause of "search returns nothing" after an upgrade.
- Only Claude/Codex/OpenClaw have core `session_meta` writers; the other 7 sources get meta from the search-ingest pass (reparse in place, corpus never emptied). So no source's sessions vanish after a meta-only wipe.
- Guardrail is by-example + at-site comment, NOT mechanical. A dev bypassing the primitive with a raw corpus DELETE won't trip the test — mechanical enforcement would need a typed migration registry (the refactor the owner declined).

**Key files:**
- `AgentSessions/Indexing/DB.swift` — `reindexSessionMeta` (instance + `private static` bootstrap-callable form), guardrail comment at the marker block (~L375), `rowCountForTesting` (DEBUG).
- `AgentSessionsTests/Indexing/MigrationCorpusPreservationTests.swift` — corpus-preservation contract test.

**Next:**
1. Future parse-derived `session_meta` column → add a marker that calls `try reindexSessionMeta(db, sources:)` in bootstrap; do NOT copy the old wipe markers.
2. If the corpus-wipe footgun recurs, escalate to a typed migration registry (each marker declares scope; a test asserts none wipes the corpus).

## 2026-07-13 11:33 · agent-support · 2026-07-13 weekly session-format check + subagent fixture
status: done

**State:** Committed & pushed to main as `62a4ef12` (dad7c4e7..62a4ef12). Two additive, non-breaking drifts handled; 5 verified versions bumped; 136 tests green; monitor re-run clean (codex+claude schema_matches_baseline=True, unknown_keys=[]).

**Decided / don't redo:**
- Codex 0.144.x `world_state` event → parser reads `type` from payload, resolves to `.meta` (non-breaking). In codex small.jsonl (baseline) + schema_drift.jsonl.
- Claude subagent keys (agentId/attributionAgent): did NOT sprinkle onto main small.jsonl — built an authentic subagent fixture pair under `claude/subagent/<uuid>/subagents/` + `.meta.json` sidecar, which also covers the previously-untested `ClaudeSessionParser.detectSubagentInfo`. small.jsonl reverted to pristine.
- Bumps (all fresh real-session evidence): Codex 0.142.5→0.144.3, Claude 2.1.202→2.1.207, OpenCode 1.17.13→1.17.18, Pi 0.80.3→0.80.6, Antigravity 1.0.14→1.0.16. Usage probes all healthy.
- Baseline = evidence_fixtures minus `schema_drift.jsonl`; to clear a monitor flag the new type/keys MUST be in a non-drift fixture listed in evidence_fixtures.

**Key files:**
- `skills/agent-session-format-check/SKILL.md` — the workflow source of truth
- `docs/agent-support/agent-support-matrix.yml` / `-ledger.yml`, `docs/agent-json-tracking.md` — version records
- `Resources/Fixtures/stage0/agents/claude/subagent/` — new subagent fixture trio

**Next:**
1. Nothing outstanding for this task. Follow-up triggers per SKILL.md decision matrix on next weekly run.
2. NOTE: main checkout has a parallel session's uncommitted work (Codex usage-window classification: CodexStatus/*, pbxproj, CHANGELOG.md, new CodexRateLimitWindowClassifier.swift + design spec) — NOT this session's; left untouched.

## 2026-07-12 19:08 · perf-instant · Runway idle-CPU fix landed on main; strategy doc; xhigh review
status: done

**State:** perf/instant-2026-07-12 merged to main `bf403fe8` (c14be03b + auth fixes; 1,552 tests green; NOT pushed). QM-visible idle CPU 25–41% → ~11% median, runway parse weight ~75× down.

**Decided / don't redo:**
- Runway cache design: only bytes-derived artifacts cached (key = path+mtime+size); ALL now-dependent state recomputed per cycle — verified byte-identical by 4 independent reviewers. Don't "optimize" the per-call filter/finalize into the cache.
- Refuted: 0.08s filter debounce is a sound trade (not a regression); RunwayFileSignature≠SessionFileStat duplication is justified (sub-second mtime needed).
- Strategy (Marketing/STRATEGY_2026-07-12_wow-and-1k.md, untracked): NO standalone meter spinout (CodexBar/steipete 17.8k owns it), NO Tauri/Rust port; wedge = per-session burn attribution; wow = Wrapped card + shareable transcripts + Memory Inspector; growth = upstream-issue comments, awesome-claude-code #1726, homebrew-cask.

**Key files:**
- `docs/perf-2026-07-12-runway-idle-fix.md` — measurements + cache invariant
- Worktree `/Users/alexm/Repository/Codex-History-perf` still exists (merged; removable)

**Next:**
1. Before next release: CHANGELOG/summaries bullets (shimmer/Reduce-Motion is user-visible) + inline the 3 new FeatureFlags gates per agents.md policy (~10 min).
2. Optional review one-liners: Codex cache self-prune, `Value: Sendable`, shimmer `.tolerance` (15 findings filed, none blocking).
3. Push main when ready. DB migration-wipe fix runs in its own task session (task_8773aec9).
4. Careful committing in main checkout: a parallel session has uncommitted edits there (usage-auth files + pbxproj) — not this session's work.

## 2026-07-10 18:28 · usage-auth-surfacing · Unified auth surfacing + guided Fix flow across all usage meters
status: done

**State:** Shipped to `main` this session: burn-meter zombie fix `9e521e51`, then the auth-surfacing redesign `f9e476eb` (amended). Full suite green (1534). Not pushed. Live-verified in the running `.deriveddata-run` build; user re-authed Claude so meters are OAuth-live again.

**Decided / don't redo:**
- Burn-projection zombie: fix is retention-expiry ONLY (3-min), in the shared `UsageLimitProjectionTracker`. The "re-baseline on long idle" idea is UNSOUND — integer-percent Codex can't tell a slow burn from idle-then-resume (breaks pinned slow-burn tests).
- All 4 usage surfaces (footer strip, menu-bar face, menu-bar dropdown, Cockpit HUD "QM") now share `QuotaData.presentationState` (live / reconnecting / needsAction). Never render a raw `0%` for untrustworthy data.
- "QM" = the Agent Cockpit HUD in Meter mode (`HUDLimitsRowsPanel`/`Bar`/`DetailPanel`) — a separate 4th surface, easy to miss.
- Expired escalation is timer-driven (~90s), independent of poll cadence.

**Key files:**
- `Shared/Views/AuthRemediationBanner.swift` — shared banner (chip/compact/full) + guided `AuthFixView` dialog + `AuthFixWindowController`.
- `Views/CockpitFooterView.swift` — `QuotaData.presentationState`, `FooterRetryChip`, footer bg removed.
- `ClaudeStatus/ClaudeOAuth/ClaudeUsageSourceManager.swift` — 90s escalation one-shot timer; `refreshNow()`/credential-watch now `invalidateCache()` so `claude auth login` recovers WITHOUT relaunch.
- `Views/AgentCockpitHUDView.swift` — QM presentationState + `HUDLimitsRetryCell`.

**Next:**
1. Token-cache-invalidation recovery is logic-verified only (token currently valid) — confirm live next lapse.
2. Test-hygiene bug flagged as task_230de850: `ClaudeUsageSnapshotStoreTests` writes fixture (`deadbeef`) to the REAL `~/Library/Application Support/.../claude_usage_latest.json`, polluting the running app's cache. Fix pending in a separate session.
3. Parallel work left UNCOMMITTED in the tree (not mine): `CodexRunwayModel`, `FirstRunSetupView`, `CodexUsageParserTests` (+175), `docs/*`, `CLAUDE.md`.
4. Consider push + version bump/release notes if shipping.

## 2026-07-09 16:49 · runway-auth · Cause-aware degradation, no-CLI ladder, probe hardening + CLI-logout runway fix
status: in-progress
branch: main @ 99ab8a03 (dirty: 2 files — pre-existing untracked REDDIT_*.md, not this work)

**State in one line:** Runway-auth P1–P5 shipped to origin/main (through bf0a6a2e), 1506 tests green; owner elected to skip live 15-min confirmation + in-app QA, so deploy is gated only on version bump + release notes.

### Already decided / don't redo
- AS is a READ-ONLY usage reader — NEVER mint/refresh its own subscription token (no PKCE / in-app OAuth). Owner-cancelled (ToS/ban risk).
- No-CLI rung-1 = existing claude.ai Web API mode (ClaudeWebCookieResolver + claudeWebApiEnabled), NOT a "reopen Claude Desktop" hint (Desktop uses its own encrypted store).
- Auto-mode interactive tmux fallback is default-OFF / opt-in (behavior change — must be release-noted). Delegated refresh (CLI refreshing its OWN token) is retained.
- Don't spawn `claude`/`claude auth` in loops or relaunch spuriously (ban risk). os_log is a black box from stdout — profile via direct-binary-launch.
- ClaudeUsageStripView was dead code (deleted); live surfaces = Cockpit HUD/footer + menu bar.

### Key files
- `AgentSessions/ClaudeStatus/ClaudeOAuth/ClaudeUsageSourceManager.swift` — successAdvisory (healthy fetch always `.ok` + gentle caption), first401At debounce, captionOnly emits, cold-start fallback deferral, tmuxFallbackPermitted opt-in.
- `AgentSessions/ClaudeStatus/ClaudeUsageModel.swift` — transientReason/captionOnly, currentSource, cliPresent wiring, lastSuccessAt spinner fix, refresh-request observer.
- `AgentSessions/Shared/UsageAuthStatus.swift` + `Views/AuthRemediationBanner.swift` — Remediation.noCLILadder + Web-API/install alert.
- `AgentSessions/Resources/claude_usage_capture.sh` — auth-check-before-send-keys + BROWSER suppression (symlinked to tools/).
- Root-cause anchor: `AgentSessions/Views/AgentCockpitHUDView.swift:4945` — HUD blanks meters on ANY alarming verdict (no freshness check).

### Verified
- 1506 tests, 0 failures (full suite, 2026-07-09). All runway commits on origin/main; HEAD 99ab8a03, 0 unpushed.
- OAuth usage API returns HTTP 200 with the valid keychain token (~8h left, refresh token present).
- QM works with CLI logged out on the fixed build (user-confirmed — right after relaunch).

### Believed / unverified
- The runway fix HOLDS past the ~15-min reprobe mark — argued from code/tests, NOT a long live run. Owner accepted this as risk (skipped).
- No-Safari probe path, no-CLI ladder alert, opt-in toggle not owner-QA'd in-app (ladder proven via a DEBUG test seam). Owner accepted as risk (skipped).

### Next steps (prioritized)
1. DECIDE: version bump (still 4.2 / build 55) + user-facing release notes (default-OFF fallback is a behavior change) via the release-notes skill.
2. DECIDE: confirm the release intentionally bundles other sessions' work (transcript-selection fix, handover skill) or cut a scoped release.
3. Deploy via the `deploy` skill (re-runs QA via the stamp).
4. Optional (deferred, owner may skip): 15-min live confirmation / stub `{"loggedIn":false}` repro; diagnostics-pane observability (currentAuthState + cliStatusCache age); the 2 low review findings.

### Risks / landmines
- Deploy would ship other sessions' work too (transcript-selection fix, handover skill) — confirm intended for this release.
- os_log uncapturable from stdout — diagnose OAuth via direct-binary-launch or add a diagnostics ring buffer.
- Runway fix's post-15-min behavior is unproven live (accepted risk) — if runway ever blanks again, the anchor is the HUD render at AgentCockpitHUDView.swift:4945 + any new alarming-verdict source.

### How to verify
- `xcodebuild -project AgentSessions.xcodeproj -scheme AgentSessions -configuration Debug -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO test`
