# Backlog

Deferred, non-urgent work items. Each entry: what, where, why deferred, and the
decision if one was made. Newest on top.

## How to read this file

Every entry carries a stamp line directly under its heading:

```
  > **open** · sev: med · urg: low · verified 2026-08-14
```
(indented here only so this example does not show up in the index grep below.)

- **Status** — `open` (nothing shipped) · `partial` (some instances closed, the class is
  still live) · `done` (shipped — collapsed to a two-line tombstone) · `won't-do`.
- **sev** (severity) — what breaks while this stays unfixed:
  - `high` — wrong data shown, data loss, or a user-visible break with no workaround.
  - `med` — a feature is silently absent or degraded, or recovery needs a workaround the
    user would not guess.
  - `low` — cosmetic, latent/unwired, dead code, or a fixture/test gap.
- **urg** (urgency) — time pressure, which is *not* severity. A med-severity bug that a
  relaunch clears is low urgency; anything with a date attached (a contributor waiting, a
  vendor deprecation, a release) is high urgency even at low severity.
- **verified** — when the entry was last checked against the code. `—` means it has not
  been re-checked since it was filed. Entries rot: on 2026-08-14 two were found stale —
  one already fixed in full, one describing a bypass that had since landed. Re-verify
  before acting on an old date.

**Finding the hot ones.** There is deliberately no hand-maintained index here — that is the
same drift class the *Agent Source Plumbing* entry below is about. Derive it instead:

```bash
grep -n -B2 '^> \*\*\(open\|partial\|done\|won.t-do\)\*\*' docs/backlog.md
```

**Writing an entry.** Body fields, used as they apply: **What** · **Where** (file:line
links) · **Fix shape** · **Why deferred** · **Risk if wrong** · **To close**. Keep **Why
deferred** and **Risk if wrong** — they are what makes an old entry trustworthy months
later.

**Closing an entry.** Do not move it to another file. Collapse it to a two-line tombstone
(date, commit, test name) and delete the rest, or delete it outright when GitHub or the
CHANGELOG already records it. The `##` sections are areas of the codebase, not priorities.

---

## Quota Meter

### Establish Antigravity desktop conversation ownership and quota attribution
> **partial** · sev: med · urg: low · verified 2026-12-03

- **What:** Quota Meter shows per-session CLI pace measured from newly observed usage. Desktop conversation presence and per-session quota attribution still require evidence.
- **Where:** [Live probe notes and fixtures](../AgentSessionsTests/Fixtures/AntigravityLiveSessions/README.md), [bounded transcript reader](../AgentSessions/Telemetry/AntigravityRecentUsageReader.swift).
- **Why deferred:** In a CLI probe, the planner row carried the user input timestamp and arrived roughly four seconds later, with the final response. The idle desktop backend held 71 conversation databases open and retained the new conversation's handle through the first post-response sample.
- **Quota check:** A 15-minute idle control reproduced the exact Gemini balance changes seen around the earlier 14,100-token test turn. Weekly moved by 0.06566644 percentage points and 5h by 0.26265979, with fixed reset timestamps and no local transcript changes. The control skipped the matched turn. Neither window supplied a calibration factor.
- **CLI account scope:** The CLI status hook carried the signed-in account, exact resumed conversation ID, selected model, and all four quota buckets together. The reported transcript path did not resolve to the existing log. The hook did not supply when the provider observed the balances or a per-conversation debit.
- **Alternate sources:** Refreshed desktop Settings matched the same account's CLI quota at whole-percent precision. Explicit interactive `/usage` still returned both Gemini balance pairs during a six-sample idle control with no transcript changes. The examined public contracts and local transcript fields exposed no per-conversation baseline debit.
- **Reference estimates:** Quota Meter applies the Sonnet holdout calibration and the Gemini Neon spot-check as separate pool references through the pricing manifest. Observed CLI tokens are the only session input. Actual debit by plan and model family still needs broader evidence.
- **Risk if wrong:** Start timestamps used as completion times misstate hourly rates. A backend handle alone can put an idle or unrelated conversation in the live list.
- **To close:** Verify an exact desktop turn signal before showing desktop activity. For account-pool attribution, validate account-to-transcript joins, model-to-pool mapping, and reproducible usage-to-balance changes for each pool and window.

## Search and Transcript Integrity

### Align bounded OpenCode legacy search with shared-store ownership
> **open** · sev: med · urg: low · verified 2026-11-22

- **What:** a legacy OpenCode session may scan the shared message tree up to the global 256 MiB raw-read bound, and one unrelated candidate above the per-file limit can make every affected old session report incomplete before its own parts are parsed. The bounded adapter also recognizes only the exact string `"2"` marker while the display parser accepts a trimmed integer value.
- **Where:** `AgentSessions/Search/SearchBoundedFileAdapter.swift` OpenCode legacy discovery/marker projection and `AgentSessions/Services/OpenCodeSessionParser.swift` schema-marker parsing.
- **Fix shape:** build one bounded shared-tree ownership inventory per store revision, isolate an oversized foreign candidate to its own owner/incomplete reason, and parse the marker with the same bounded integer policy as the transcript parser.
- **Why deferred:** the current behavior is explicit incomplete coverage rather than a false result, and generated v2 stores use canonical markers. Changing the shared legacy budget needs multi-session allocation and cancellation fixtures.
- **Risk if wrong:** migrated or noncanonical OpenCode stores can do repeated shared-directory work or lose otherwise readable legacy search coverage.
- **To close:** cover two legacy sessions sharing an oversized foreign part, canonical and whitespace/integer marker variants, cancellation, raw-read totals, and one-inventory-per-revision reuse.

### Coalesce deep-search publications and batch temporary eligibility writes
> **open** · sev: low · urg: low · verified 2026-11-22

- **What:** Return verification republishes full result, verified-key, and snippet collections on each 100 ms progress tick even when the hit set is unchanged. Large FTS eligibility sets are inserted into the temporary table one autocommit row at a time.
- **Where:** `AgentSessions/Search/SearchCoordinator.swift` deep-verification publication loop and `AgentSessions/Indexing/DB.swift` `installSearchEligibleIDs`.
- **Fix shape:** gate collection publication on a dirty hit/verification state while continuing progress counters, and wrap temporary membership replacement in a savepoint or actor-local transaction compatible with existing callers.
- **Why deferred:** the current work fixed correctness and source bounds; this optimization needs SwiftUI invalidation metrics and nested-transaction tests before changing the search hot path.
- **Risk if wrong:** long Return searches can spend avoidable main-thread and SQLite CPU without changing visible results.
- **To close:** measure publication count and eligibility installation time on a large library, then prove cancellation and query replacement leave no stale temporary membership.

### Match OpenCode legacy search ownership for UTF-16 parts
> **open** · sev: med · urg: low · verified 2026-11-22

- **What:** the OpenCode transcript parser accepts UTF-16LE/BE JSON through Foundation, while the bounded legacy owner projection recognizes only byte-compatible UTF-8 JSON. An imported UTF-16 flat part can be omitted from search without an explicit incomplete-coverage reason.
- **Where:** `AgentSessions/Search/SearchBoundedFileAdapter.swift` legacy `messageID` projection and `AgentSessions/Services/OpenCodeSessionParser.swift` legacy part loading.
- **Fix shape:** detect supported UTF-16 BOM/encoding under the existing per-record bound and use a bounded Foundation owner projection, or record incomplete coverage whenever ownership cannot be classified.
- **Why deferred:** current OpenCode-generated stores use UTF-8 and all release-blocking UTF-8 layouts now match the display parser; adding encoding fallback needs UTF-16LE/BE fixtures and allocation measurements.
- **Risk if wrong:** manually imported or externally rewritten UTF-16 legacy parts can appear in the transcript but not in search results.
- **To close:** add LE/BE owner, duplicate-key, positive, negative, and resource-limit tests and prove the fallback stays within the scanner allocation budget.

### Restart active search when visibility preferences change
> **open** · sev: med · urg: low · verified 2026-11-22

- **What:** changing the zero-message, 1–2-message, or housekeeping visibility preferences recomputes the session list, but an in-flight or completed Return search keeps the eligibility scope captured when its request began.
- **Where:** `AgentSessions/Views/Preferences/PreferencesView+General.swift`, `AgentSessions/Views/UnifiedSessionsView.swift`, and `AgentSessions/Services/UnifiedSessionIndexer.swift` search-candidate construction.
- **Fix shape:** publish these three preference changes through an observable revision and restart the active query, while preserving the sort-only display path for authoritative eventless search rows.
- **Why deferred:** the stale scope clears on the next query and the search display correction must not reintroduce the Has Commands or side-chat double-filter bug; a proper change needs preference-notification and in-flight cancellation tests.
- **Risk if wrong:** after changing one of these filters, search results can temporarily reflect the old visibility scope even though the ordinary list has already refreshed.
- **To close:** toggle each preference during Return verification and after completion, then prove the old request is cancelled and the replacement uses the new candidate set.

### Remove or implement the large tool-output search preference
> **open** · sev: low · urg: low · verified 2026-11-22

- **What:** Settings offers “Include large tool outputs in global search,” but Return search always scans supported output fields and the preference reader has no caller.
- **Where:** `AgentSessions/Views/Preferences/PreferencesView+General.swift`, `AgentSessions/Search/SearchCoordinator.swift`, and `AgentSessions/Search/SearchTextSegment.swift`.
- **Fix shape:** either remove the obsolete control and help copy, or make it an explicit coverage policy whose omissions are visible in search coverage. Do not silently skip source fields.
- **Why deferred:** Return search is intentionally exhaustive for supported fields; changing that contract or removing localized UI copy is not required to close the v7 search correctness blockers.
- **Risk if wrong:** users may believe disabling the setting reduces search work when it currently changes nothing.
- **To close:** choose the product contract, add preference/coverage tests, and verify the Settings copy against actual search behavior.

### Back off stable unsupported search-ingest revisions
> **open** · sev: low · urg: low · verified 2026-11-22

- **What:** the recurring retry dispatcher now wakes every due provider, but an unchanged source whose scanner returns `unsupported` can remain immediately retryable and be revisited on every monitor interval.
- **Where:** `AgentSessions/Search/SearchDatabaseAdapters.swift` scanner outcomes and `AgentSessions/Search/SearchIngestService.swift` retry-obligation handling for unsupported files.
- **Fix shape:** remember the stable unsupported artifact revision, or assign bounded backoff, and clear it only when that revision or provider capability changes.
- **Why deferred:** the behavior is bounded by the monitor interval and does not strand supported indexing; changing retry classification needs provider fixtures for cold archives and newly supported revisions.
- **Risk if wrong:** permanently unsupported artifacts consume avoidable background CPU during otherwise idle monitoring.
- **To close:** prove an unchanged unsupported artifact is not retried every tick and that a changed revision or newly supported format becomes eligible immediately.

### Qualify search rows by source as well as raw session ID
> **open** · sev: high · urg: low · verified 2026-11-22

- **What:** `session_meta`, `session_search`, and `session_tool_io` still key durable rows by raw `session_id` alone. Two providers that emit the same ID can replace each other's metadata and searchable text.
- **Where:** `AgentSessions/Indexing/DB.swift` table creation and the search upsert, lookup, and delete paths that join by `session_id`.
- **Fix shape:** migrate all three tables to source-qualified identity, rebuild their FTS rows, and add a fixture in which two sources share one raw ID but remain independently searchable.
- **Why deferred:** this needs a schema migration and full search-index compatibility review; it is not part of the narrow post-merge P1 correction.
- **Risk if wrong:** search can show the wrong provider's metadata or silently lose one of the colliding sessions.
- **To close:** prove migration from the current schema and pass search, deletion, rebuild, and same-ID cross-source tests.

### Validate transcript append-only reuse against earlier edits
> **open** · sev: med · urg: low · verified 2026-11-22

- **What:** the transcript append fast path proves that the event count grew, but it does not prove that already-rendered earlier events are unchanged. A provider rewrite plus append in one refresh can retain stale rendered content.
- **Where:** `AgentSessions/Views/TranscriptPlainView.swift`, `tryAppendPlainTranscript` and its append-state guards.
- **Fix shape:** retain an inexpensive prefix revision or another provider-backed append-only proof and fall back to the full render whenever the earlier prefix changes.
- **Why deferred:** the current release work targeted scrolling and cold-open responsiveness; changing the append contract needs provider fixtures and performance qualification.
- **Risk if wrong:** a live transcript can temporarily display an older version of an edited event until a later full reload.
- **To close:** add rewrite-plus-append tests for supported appendable providers and repeat the large-session scroll/open profile.

## Analytics Performance

### Coalesce cold Economics aggregation off the main actor
> **open** · sev: med · urg: low · verified 2026-11-22

- **What:** cold Economics progress rebuilds totals, rows, and trends over the growing observation set after every four completed sessions. The cumulative aggregation work is quadratic in session count and currently runs on the main actor.
- **Where:** `AgentSessions/Analytics/Services/AnalyticsService.swift` progress publication and `AgentSessions/Analytics/Models/EconomicsAnalytics.swift` snapshot aggregation.
- **Fix shape:** keep progress publication cheap, coalesce snapshot construction on a bounded background task, and revalidate calculation generation, price revision, quota owner, and cancellation before publication.
- **Why deferred:** source inspection confirms the repeated full aggregation, but representative cold-library frame latency has not been measured and the change needs cancellation/ownership tests.
- **Risk if wrong:** opening Economics on a large uncached history can cause avoidable main-thread pauses and CPU drain.
- **To close:** profile a representative cold backfill, add generation and owner-replacement tests, and prove snapshot rebuild count is bounded rather than proportional to every four sessions.

### Clear already-displayed Economics quota on owner revocation
> **open** · sev: med · urg: low · verified 2026-11-22

- **What:** new and suspended Economics calculations reject a revoked quota owner, but a quota estimate already assigned to the current view can remain visible until another calculation completes or the user refreshes.
- **Where:** `AgentSessions/Analytics/Services/AnalyticsService.swift` snapshot publication and `AgentSessions/Analytics/Views/AnalyticsView.swift` Economics presentation lifetime.
- **Fix shape:** invalidate the displayed quota component when the owner changes, and perform one final context-validity check after constructing a snapshot immediately before assigning it.
- **Why deferred:** the release blocker was stale data entering a new publication; clearing an existing rendered value is a separate UI-state contract that needs an end-to-end suspended-calculation test.
- **Risk if wrong:** after credential removal or account replacement, an already-open Economics view can temporarily show the previous owner's estimated quota rate.
- **To close:** drive an owner change while Economics is open and while a calculation is suspended, then prove the rendered quota clears immediately and cannot be reassigned by the old calculation.

### Move warm OpenCode Economics revision validation off the main actor
> **open** · sev: med · urg: low · verified 2026-11-22

- **What:** a warm Economics calculation validates each OpenCode session by synchronously reading and hashing SQLite payloads while `AnalyticsService` is isolated to the main actor.
- **Where:** `AgentSessions/Analytics/Services/AnalyticsService.swift` warm lookup loop and `AgentSessions/Telemetry/SessionTelemetryEngine.swift` OpenCode revision generation.
- **Fix shape:** compute the revision checks in a bounded background task, then publish only results that still match the calculation generation.
- **Why deferred:** the merged P1 fix makes one calculation internally consistent; moving validation changes scheduling and needs a representative large OpenCode database profile.
- **Risk if wrong:** opening or filtering Economics can cause a visible main-thread pause on large OpenCode histories.
- **To close:** add cancellation/revision tests and profile a warm Economics refresh with a large current-schema database.

## Cross-Surface Session Storage

### OpenCode Desktop selected-but-idle presence
> **partial** · sev: med · urg: low · verified 2026-10-23

- **What:** exact working session IDs are read from the shared OpenCode service. The app bundles and automatically manages a TUI drop-in for exact selected IDs and native idle/working state in any terminal. Desktop selected-but-idle identity remains unavailable in stock OpenCode 2.1.2 and is stated in OpenCode preferences.
- **Where:** `AgentSessions/OpenCode/OpenCodeServicePresence.swift`; `integrations/opencode-presence/README.md`. Upstream [active-session API](https://github.com/anomalyco/opencode/blob/v2.1.2/packages/protocol/src/groups/session.ts#L210-L219) reports foreground execution drains. The [desktop renderer host](https://github.com/anomalyco/opencode/blob/v2.1.2/packages/app/src/runtime/extension/root.tsx#L39-L44) loads only built-in renderer extensions; installed main extensions cannot observe `ctx.sessions.current()`.
- **Why deferred:** desktop needs a supported selected-session observer or third-party renderer bundle support. Private recovery storage does not prove which still-live window owns a selection.
- **Risk if wrong:** a closed or unrelated conversation could receive a live indicator. No desktop idle conversation is inferred from dates, persisted tabs or window titles.
- **To close:** implement the supported desktop lifecycle/session observer and verify idle selection, switching, Home, closing and multiple windows against the real desktop client.


### CLI follow-ons after the macOS history interface
> **open** · sev: low · urg: low · verified 2026-11-23

- **What:** the experimental Linux port is closed. Its draft and bounded-read companion remain references for future parser reuse. The current candidate is [standalone Codex transcript export](#standalone-codex-transcript-export). [PR #77](https://github.com/jazzyalex/agent-sessions/pull/77) · [Bounded-read companion](https://github.com/shurrman/agent-sessions/pull/1)
- **Where:** planning and product evaluation notes are kept in the owner's private notes, not in this repository.
- **Why deferred:** the only outside request (#80) is transcript export, and existing tools may already cover it. Validate that job before building any command.
- **Risk if wrong:** scope or support claims could outrun actual lifecycle/platform qualification. **To close:** implement and qualify each follow-on under the plan, then collapse this entry when release history records the completed work. This entry authorizes no implementation or publication.

### Cursor Desktop conversations are never discovered
> **partial** · sev: med · urg: low · verified 2026-10-01
- **Review 2026-10-01:** The v5.5.1 release added supported Cursor ACP history, but a current source search still finds no state.vscdb reader in AgentSessions/. The original ItemTable/cursorDiskKV family and its join to ACP or ~/.cursor records remain unresolved. Recommendation: keep partial; map the storage families and prove ID joins before adding another reader.
- **Evidence:** docs/CHANGELOG.md:22; `rg -nF state.vscdb AgentSessions/` returns no matches.

- **What:** the Cursor reader covers `~/.cursor/projects/**/agent-transcripts/**/*.jsonl`
  and `~/.cursor/chats/**/store.db`. Cursor Desktop also stores conversations in
  VS Code-style `state.vscdb` databases under
  `~/Library/Application Support/Cursor/User/` — `globalStorage/state.vscdb` plus one per
  workspace under `workspaceStorage/*/`. Nothing in the codebase mentions `vscdb`, so
  none of it is discovered. This is missing data, not a wrong label: sessions the user
  has that the app cannot show at all.
- **Measured 2026-08-18:** `globalStorage/state.vscdb` on the owner's machine holds
  **183 `composerData%` rows** in `cursorDiskKV`, alongside an `ItemTable`, with further
  per-workspace databases untouched. `grep -rn vscdb AgentSessions/` returns nothing.
- **Why this is not just "add a reader":** some modern Cursor Desktop agent windows may
  also write the `~/.cursor` stores, so path alone cannot say which surface produced a
  conversation. Assigning every `state.vscdb` record to "Desktop" would repeat the
  mistake already sitting in the Codex side-chat reader (see its own entry).
- **Investigation first:** run controlled Cursor sessions — one Desktop chat, one Desktop
  agent window, one IDE-pane session — recording every file created or changed *before*
  interpreting any schema. Establish which modes write `state.vscdb`, which write the
  `~/.cursor` pair, and whether an ID joins the two families.
- **Then:** document the `ItemTable` / `cursorDiskKV` records needed to reconstruct a
  conversation, add discovery and parsing for the proven families, and deduplicate
  deterministically against any matching `~/.cursor` session. Database access stays
  read-only and bounded; never depend on vendor UI state or a network call.
- **Risk if wrong:** double-counted sessions if the join is guessed, or a silent Desktop
  label on IDE-produced records.
- **To close:** sanitized fixtures per artifact family (including duplicate-ID and
  missing-companion cases), discovery tests proving each root is found independently,
  parser tests for joins and deduplication, and a coverage report listing discovered vs
  unparsed families so a new vendor path cannot disappear silently.

### Claude cross-root joins and deduplication were never certified
> **partial** · sev: low · urg: low · verified 2026-10-01
- **Review 2026-10-01:** Claude discovery scans standard config roots and Cowork/local-agent transcript roots, and tests cover discovery and surface repair. The weekly monitor still fingerprints only ~/.claude/projects, and no end-to-end test proves transcript-to-sidecar joins, cross-root deduplication, or missing-sidecar behavior. Recommendation: keep partial certification work; handle monitor coverage separately.
- **Evidence:** AgentSessions/Services/SessionDiscovery.swift:473-483,550-604; docs/agent-support/agent-watch-config.json:73.

- **What:** Claude writes to three roots — standard transcripts under
  `~/.claude/projects`, Desktop Code metadata under
  `~/Library/Application Support/Claude/claude-code-sessions`, and Cowork/local-agent
  transcripts in nested `.claude/projects` trees under
  `~/Library/Application Support/Claude/local-agent-mode-sessions`. All three are
  scanned. What has never been certified is the contract *between* them: whether a
  transcript plus its Desktop sidecar reliably becomes one session, what happens when
  the sidecar is missing, and whether a Cowork session stays independently discoverable
  when the standard root is absent. The weekly monitor currently fingerprints only
  `~/.claude/projects`, so Desktop/Cowork transcripts are outside its format-drift
  evidence even though app discovery scans them.
- **Where:** `ClaudeSessionIndexer` already repairs surface and originator for sessions
  that arrive without them
  ([:671](../AgentSessions/Services/ClaudeSessionIndexer.swift:671)), which is the
  join working case-by-case rather than by a stated rule. `Session.claudeArchiveJoinKey`
  is the filename-UUID join used for the archive sidecar.
- **Why it matters less than the Cursor gap:** nothing is known to be missing or
  mislabelled today. The risk is a duplicate row or a dropped sidecar under
  combinations nobody has exercised — a correctness question without a reported symptom.
- **Investigation:** test standard CLI, Desktop Code and Cowork independently with the
  same task. Verify the transcript-to-sidecar join, missing-sidecar behavior, duplicate
  discovery across roots, surface-specific record types, and project/task attribution.
- **To close:** fixtures for each root including a missing-companion and a duplicate-ID
  case; tests proving one session results from a transcript plus sidecar, and that a
  Cowork session survives with no standard-root counterpart.

### CLI discovery cannot see a shell whose rc file requires a terminal
> **open** · sev: low · urg: low · verified 2026-08-18

- **What:** `CLIProbeEnvironment.discover()` asks the user's login shell for their PATH via
  `$SHELL -lic` with pipes for stdio. The child's stdin is therefore not a terminal, so an
  rc file guarded on `[ -t 0 ]` returns before loading its version manager. nvm-installed
  Node and any CLI installed under it stay invisible. (`[[ $- == *i* ]]` guards are fine —
  `-i` satisfies them; this is specific to the tty test.)
- **Verified:** `zsh -lic '[ -t 0 ] && echo yes || echo no' </dev/null` → `no`.
- **Mitigated, not fixed (2026-08-18):** `versionManagerPrefixes` now reads nvm's
  `~/.nvm/alias/default` and fnm's `aliases/default/bin` straight from disk, so the common
  installs are covered without a shell. Anything else those rc files would have added is
  still lost.
- **The real fix:** run the discovery shell on a pseudo-terminal (`openpty`) so `[ -t 0 ]`
  holds. Costs a pty pair per probe and needs the output drained off-thread; not worth it
  until someone reports a case the alias files miss.

### Codex `source: "vscode"` is not proof of VS Code
> **open** · sev: med · urg: low · verified 2026-08-18

- **What:** from cli_version ~0.126 Codex pins `originator` to "Codex Desktop" in every
  rollout regardless of surface, so the real surface has to come from `source`. That is
  now trusted for `cli` and `exec` — but **not** for `vscode`, because Codex Desktop
  writes that value too.
- **Evidence (owner's corpus, 1,735 rollouts, 2026-08-18):** 511 rollouts carry
  `source: "vscode"`, and **76 of them sit in Codex Desktop's own generated
  `~/Documents/Codex/<ISO-date>/<name>` chat workspaces** — the shape
  `CodexDesktopProjectClassifier.isGeneratedDesktopChatWorkspace` already treats as
  Desktop's signature. So `vscode` covers at least two surfaces. The remaining 435 have
  ordinary cwds and cannot be attributed either way from the file alone.
- **Why it is parked rather than "fixed":** promoting `source` for `vscode` the way it
  was promoted for `cli`/`exec` would relabel those 76 real Desktop sessions as VS Code
  *and* strip them from the "Codex Desktop Chats" grouping — one wrong answer swapped
  for another. `classifyCodexSurface` says this inline; do not "finish the reorder"
  without reading it.
- **Settled already (2026-08-18):** `cli` and `exec` sources now win over the pinned
  originator, correcting 161 sessions that showed as Desktop. Pinned by
  `CodexSurfaceClassificationTests`, including a test asserting that `vscode` does *not*
  get the same treatment.
- **The experiment that would close it:** run one Codex Desktop session and one VS Code
  extension session against the same ordinary repository folder, then diff the two
  rollout headers. Any field that differs is the discriminator. Record every file
  created or changed before interpreting schemas.
- **To close:** a field that separates Desktop from VS Code, or a documented finding that
  none exists and `.other`/`.unknown` is the honest classification for ambiguous rows.

---

## Marketing Surfaces

### Session-Bench v1 counts a shell snapshot for OpenClaw and not for Codex
> **open** · sev: med · urg: med · verified 2026-10-11

- **What:** the OpenClaw row (697 KB) counts the 250 KB shell snapshot that its Codex
  backend writes (`codex-home/shell_snapshots/<thread id>.*.sh`, 249,501 to 249,718 bytes
  in the three runs). The Codex CLI row (185 KB) does not: its evidence boundary is
  `CODEX_HOME/sessions` only. The snapshot is a dump of the shell environment, not session
  content. Like for like, OpenClaw is 447 KB and 5.1% session.
- **Where:** in the session-bench repository — `docs/survival-v1/adapters/openclaw.md`
  (*Family*), `session_bench/openclaw_score_inputs.py`,
  `docs/survival-v1/shared-format-assessment.md` ("the CLI captures did not inventory
  shell snapshots"). Size feeds `broad.classified_content_density` (3 points).
- **Done 2026-10-11:** a dated correction note in the v1 post and its source copy. The
  title and the spread now use Claude Desktop, 469 KB, about 25 times. The v1 scores and
  the chart bar are unchanged.
- **Fix shape:** one rule for both rows in the next bench revision: leave the shell
  snapshot out of the OpenClaw family, rebuild the OpenClaw packets, rescore, and
  regenerate the post data. Expected effect: OpenClaw density 0.099 to 0.154 points, total
  88.1 or 88.2, no rank change. Also check the other rows for machine-dependent files.
- **Also open:** `docs/assets/session-bench-v1-social-card.png` still reads "697 KB in
  OpenClaw". Re-render it from `social-card.html` in the session-bench repository.
- **Why deferred:** the rule change needs a new packet set through the sanitizer, the
  independent public review and the release manifest. That is a re-release for less than
  0.1 point.
- **Risk if wrong:** a reader repeats the 697 KB figure as a like-for-like size. The post
  now says it is not.

### Social banners need a feed-size typography pass
> **open** · sev: low · urg: low · verified 2026-09-03

- **What:** the current X-ready banner preserves all fifteen supported-agent names, but
  the descriptor and agent list are small in X's desktop composer and will be harder to
  scan on mobile. The title and product screenshot remain clear.
- **Where:** `docs/assets/social-banners/agent-sessions-x-native.png` and the public
  preview at `docs/social-banners/index.html`.
- **Fix shape:** test the banner at X desktop and mobile feed widths, enlarge the
  descriptor, and either reduce the in-image agent list or move the complete list into
  post copy. Preserve the 2:1 crop and the deterministic, non-generated composition.
- **Why deferred:** the current banner is usable for the immediate post; typography can
  improve in a focused visual pass without delaying publication.
- **Risk if wrong:** the compatibility breadth becomes decorative texture instead of a
  readable product claim.
- **To close:** verify the descriptor and every retained agent name at real desktop and
  mobile feed sizes, then replace the public X-ready asset without changing its URL.

### Session-Bench needs an in-app surface, and it is not a changelog entry
> **open** · sev: low · urg: low · verified —

- **Where:** currently only the public pages — `docs/bench/` and the launch post. Nothing
  in the app references it.
- **What:** Session-Bench is a separate research/accountability project, **not an Agent
  Sessions feature.** It was briefly listed under "Improvements" in the 4.8 changelog
  (the v0.3 poster); that framing was wrong and the entry was removed. Release notes
  describe what changed in the app, and the poster changed a website.
- **Decision:** surface it in-app as a **chip**, not as a release-note line and not as a
  feature panel row. Design it deliberately rather than bolting it onto the next release.
- **Why deferred:** wants its own design pass on placement and wording; there is no
  deadline pressure and shipping it inside a release note would repeat the category error.

---

## Agent Source Coverage

### Claude usage probe: intermittent exit 16 with working CLI authentication
> **open** · sev: med · urg: low · verified 2026-11-02

- **What:** initial and intermediate weeklies returned `claude_usage_probe` exit 16 / `parsing_failed` while fresh `claude -p` tool turns worked. A standalone capture and the final weekly after XCTest completed returned exit 0. This is a monitoring reliability finding, not proof of expired authentication or a session-format defect.
- **Where:** `AgentSessions/Resources/claude_usage_capture.sh`, initial report `scripts/probe_scan_output/agent_watch/20261102-200951-888181Z-p26295/report.json`, intermediate `20261102-204530-636965Z-p69824/report.json`, final `20261102-205312-785700Z-p76755/report.json`.
- **Why deferred:** Hypothesis: load or TUI render readiness affects capture timing. A repeatable failing capture has not established the cause, so no parsing rule was broadened.
- **Risk if wrong:** usage monitoring can report a false outage and the app may retain its last good snapshot.
- **To close:** reproduce with a redacted capture, then add positive and negative readiness/parser cases before changing the script.

### November value-pass candidates: quota context and input-image provenance
> **open** · sev: low · urg: low · verified 2026-11-02

- **What:** Claude `assistant.apiErrorParams.rate_limit_info` exposes `isUsingOverage`, `overageDisabledReason`, `overageStatus`, `rateLimitType`, `resetsAt` and `status`; the six records in 3 of the newest 100 sessions contain structured quota context the transcript parser does not read. Codex `event_msg.payload:item_completed.item.inputImages` and its `path` occur in 2 records (3 image references) in 1 of the newest 100 sessions; `SessionIndexer` does not read that field. These are candidates, not handled fields or proven rendering defects.
- **Where:** `scripts/probe_scan_output/format-claude-rebuild-before.log`, `format-codex-rebuild-current.log` and the normal stage0 fixtures. The per-field tracker rows retain the final weekly evidence and bucket.
- **Why deferred:** this sweep changes app behavior only for proven defects. Measure whether the information duplicates visible error text or ordinary response-item images before designing UI.
- **Risk if wrong:** treating internal metadata as display authority could duplicate messages or misstate account limits.
- **To close:** prove a user-visible read path with positive and negative fixtures, or document why a field is noise.

### Codex item token counts and Kimi content timings
> **open** · sev: low · urg: low · verified 2026-11-17

- Codex 0.169.0 emits `item_completed.content_token_count`; seven records in the initial weekly sample carried a count and a stable tool session reproduced it. Check whether it measures rendered item content before exposing it on an item row or adding it to telemetry.
- Kimi 2.6.3 emits `startedAt` and `durationMs` on `content.part` records. The focused tool session recorded three parts with start times. Determine whether these measure cumulative stream time or individual content blocks before using them for transcript timing.
- **To close:** verify units and coverage, then test attribution across repeated item IDs and streaming chunks.

### Recent model prices still missing a reliable historical rate
> **open** · sev: med · urg: low · verified 2027-01-01

- **What:** `big-pickle` is a free OpenCode stealth model with no disclosed API-equivalent rate. OpenRouter's `~anthropic/claude-fable-latest` can point to different generations, so alias-only logs cannot recover the billed model. DeepSeek Harness usage records identify `deepseek-official` as the provider for sampled `deepseek-flash` requests. The API charges different rates in weekday peak windows, with an exception for Chinese public holidays. The manifest's date-based periods cannot express those rules. Antigravity's `MODEL_PLACEHOLDER_M533` has no confirmed model identity.
- **Covered:** The manifest preserves the OpenCode V4.1 Flash list rate for historical usage and applies its documented discount starting November 22 UTC, the first full UTC day following publication. The matching free routes retain their labels and use the API-equivalent estimates. Nemotron 3.5 Super VL retains its published OpenRouter list rate. [OpenCode discount announcement](https://github.com/anomalyco/opencode/commit/cd5752f7fabce70f7db7d2a1ec1461cdcb4e728a)
- One Antigravity `MODEL_PLACEHOLDER_M533` planner response followed a Gemini 4 Neon Medium selection and a planner response with an explicit matching slug. The placeholder currently takes precedence over the active model. Confirm the route independently before assuming the same mapping for other sessions. [Usage attribution](../AgentSessions/Telemetry/AntigravityTelemetryAccumulator.swift)
- The January 1 scan found two unresolved aliases, Codex `sol` and Antigravity `gemini-4-hydrogen-tiered-high`. The Antigravity CLI catalog lists the public `gemini-4-hydrogen-high` identifier. Confirm the exact relationship before assigning the observed alias a price.
- Solar Mini 4 now uses the dated Solar Mini 4.5 tariff that Upstage publishes for the aliased route. [Alias documentation](https://console.upstage.ai/docs/models/solar-mini-4) · [Dated tariff](https://www.upstage.ai/pricing/api?model=solar-mini-4-5)
- **To close:** recover concrete response model IDs for moving aliases, or add tariff support with provider timezone and calendar boundary tests. Keep stealth models without a published estimate unavailable. [OpenRouter alias](https://openrouter.ai/~anthropic/claude-fable-latest/) · [OpenCode rates](https://opencode.ai/docs/console/models) · [DeepSeek rates](https://api-docs.deepseek.com/quick_start/pricing/)

### Session provenance and Kimi response attribution
> **open** · sev: low · urg: low · verified 2027-01-01

- **Claude Code:** the six-session sweep sample recorded 2,174 `data-flow-records` across five sessions and six `derived-from` records across three. The [Claude parser](../AgentSessions/Services/ClaudeSessionParser.swift) retains them as metadata. Check which MCP tool sources or related sessions can be mapped reliably before showing a label or a link.
- **Codex:** `session_meta.payload.history_base` and `attached_thread` occurred during the full-store fixture rebuild. Verify the referenced thread and range against production discovery before proposing an attachment or inherited-history link.
- A retained Codex MCP tool completion carried `mcpAppResourceUri`. A compacted record also carried `mcp_resource_origins` with call, connector, turn, and link identifiers. Verify that these records can be joined to a visible tool event and that opening a resource is appropriate for the connector before exposing a link. [Redacted fixture](../Resources/Fixtures/stage0/agents/codex/small.jsonl)
- **Kimi:** a native 2.8.1 probe reported `turn.ended.replyModel` and `modelSteps` once. [Usage attribution](../AgentSessions/Telemetry/KimiTelemetryAccumulator.swift) reads the model from `usage.record` and falls back to the configuration timeline. Compare request, reply and usage models across more sessions before using turn-level data for cost attribution.
- Two native Kimi 2.10.1 `step.end` events carried both `model` and `provider`. Check their agreement with the recorded usage before using them to name the billed model. Local native report `scripts/probe_scan_output/agent_watch/20261215-183353-825147Z-p8734-prebump/report.json`
- **To close:** collect redacted evidence with a resolvable origin or a request/reply disagreement and test the mapping before changing transcript links or price attribution.

### Claude shell edit summaries and prompt text authorship
> **open** · sev: low · urg: low · verified 2027-01-01

- A Claude 2.1.345/2.1.346 sample contained typed `bashEditDiff` counts and `textAuthors` ranges. The range metadata could identify attributed text, and the edit summaries could explain file changes in a shell turn. Local december 14 report `scripts/probe_scan_output/agent_watch/20261214-170003-723807Z-p13181/report.json` · [Redacted fixture](../Resources/Fixtures/stage0/agents/claude/small.jsonl)
- Claude 2.1.358 emitted `toolRefusal.advice` and `toolRefusal.lead` on two tool-result envelopes and additional edit-diff fields. Compare refusal metadata with the visible tool output before displaying it. Local weekly report `scripts/probe_scan_output/agent_watch/20270101-213614-528536Z-p30529/report.json`
- Confirm edit scope, author semantics and range units with native examples before showing a user-facing summary or attribution.

### OpenClaw 2026.12.12 requires a local state migration
> **closed** · 2026-12-16 · `45c472e8`

Schema 47 passed the offline parser and baseline checks recorded in [the support ledger](agent-support/agent-support-ledger.yml).

### OpenClaw 2026.12.27 requires SQLite schema 48
> **open** · sev: med · urg: med · verified 2027-01-01

- The installed 2026.12.27 CLI stopped its local tool probe because the database is still on schema 47. The CLI requires schema 48 and asks for active agents to stop before migration. Local probe `scripts/probe_scan_output/agent_watch/20270101-214215-063828Z-p32831-prebump/report.json`
- Complete the vendor migration in an owner maintenance window, then rerun the local tool probe and weekly discovery check.

### Verify Grok Build usage and additional stores
> **open** · sev: low · urg: low · verified 2026-12-10

- Grok Build CLI 2.0.15 transcript discovery, rendering, and search use the unified SQLite store. The CLI also writes usage.json beside the database. Verify usage scope, attribution, and completeness before exposing token or cost figures.
- Capture the Desktop daemon's separate store and a unified CLI subagent session before certifying those surfaces. [Grok Build documentation](https://docs.grok.com/build/whats-new)

### December format sweep candidates for model attribution and citations
> **open** · sev: low · urg: low · verified 2026-12-10

- Codex records response-scoped token usage in `raw_response_completed` and adds a model to `token_usage_record` and the compaction snapshot. The [telemetry accumulator](../AgentSessions/Telemetry/CodexTelemetryAccumulator.swift) still attributes cumulative usage from the turn model. Compare response IDs and usage counts across both record families before changing attribution or summing counters.
- Claude assistant content can carry `citations`. The [transcript parser](../AgentSessions/Services/ClaudeSessionParser.swift) reads content blocks without surfacing citation links. Check whether citations have stable source references and text offsets before exposing them, using redacted tests for missing and malformed references.

### Explain nil telemetry in the real-session replay
> **partial** · sev: low · urg: low · verified 2026-11-02

- **What:** the final 60-session replay read 20 Codex sessions with zero parse failures or empty event lists, but one returned `telemetry_not_available`. Earlier runs returned telemetry for all 20. The counts do not identify which nil-return guard was taken. Hypothesis: a live transcript changed during both allowed scans; that cause has not been proved.
- **Where:** `scripts/probe_scan_output/replay/counts.json`; `scripts/probe_scan_output/format-complete-xcode.log`; `AgentSessions/Telemetry/SessionTelemetryEngine.swift:265-370`.
- **Update:** the engine now returns a controlled diagnostic alongside its unchanged optional API; replay retains that reason in counts. Stable and twice-changing Codex fixtures distinguish available telemetry from exhausted revision retries; missing revision and cancelled-wait cases are covered. Two instrumented replays each read 20 Codex sessions with complete telemetry and no nil result. The old counts cannot retrospectively identify its cause. Evidence: `scripts/probe_scan_output/nil-telemetry-investigation-2026-11-02.md`.
- **Why deferred:** diagnostics are implemented, but the original result is not reproduced or attributed. The engine deliberately fails closed for missing/currentness evidence, cancellation and scan failures. No app parsing defect has been established; changing usage rules would guess at the cause.
- **Risk if wrong:** calling this an expected race could hide a real backend failure. Keep the unexplained count visible; never turn it into zero usage or claim a clean semantic replay.
- **To close:** the diagnostic gap is fixed; if nil recurs, use its controlled reason to establish whether a real defect exists. The original historical event cannot be attributed from its counts-only artifact; do not call the live-file hypothesis proved.

### Extend semantic replay to additional stores
> **partial** · sev: low · urg: low · verified 2026-11-17

- Real-session replay now covers Codex, Claude, OpenCode, Copilot and Kimi. A focused manifest can replay retained probe sessions through their production parsers, including Antigravity.
- **To close:** add the remaining production discovery and usage paths, keep SQLite read-only, and continue emitting counts only.

### Check the DeepSeek Harness reader against the v3→v4 notes from the DSH discussion
> **open** · sev: med · urg: low · verified —

- **What:** a DSH user posted measured v4 behavior in
  [discussion #4425](https://github.com/deepseek-ai/deepseek-harness/discussions/4425)
  (2026-09-24, on `@deepseek-ai/dsh` 0.1.7-rc.1 and rc.2). Three points matter to a reader:
  v3 message sources of kind `plugin` become producer-owned kinds in v4; a v4 `tool/result`
  row carries `toolCallId`; the official loader refuses the whole file when a closed step
  has an unresolved tool call. We replied on 2026-10-11 that Agent Sessions stays more
  lenient than the official loader on purpose and that the docs will say so.
- **Where:** [DeepSeekHarnessHistoricalNormalizer.swift](../AgentSessions/DeepSeekHarness/DeepSeekHarnessHistoricalNormalizer.swift),
  [DeepSeekHarnessRelationshipValidator.swift](../AgentSessions/DeepSeekHarness/DeepSeekHarnessRelationshipValidator.swift),
  [DeepSeekHarnessSessionParser.swift](../AgentSessions/DeepSeekHarness/DeepSeekHarnessSessionParser.swift).
  Not checked against the three points yet.
- **To close:** confirm each point in the reader, run it against the probe fixture linked
  in the discussion (`fixtures/probes/run.mjs` in `xiaoshenming/dsh-session-surgeon`), and
  state the leniency in the DSH documentation.
- **Why deferred:** needs a focused session with the fixture.
- **Risk if wrong:** pre-v4 rows show a bare `plugin` source, or a session that the
  harness refuses opens in the app with no warning.

### DeepSeek Harness shell-job timing and exit status are not shown
> **open** · sev: low · urg: low · verified 2026-10-21

- **What:** DSH 0.2.1-rc.2 writes `job/registered` and `job/settled` around every shell
  tool call (2 of 2 fresh 0.2.1-rc.2 tool sessions). `job/settled` carries `startedAt`,
  `finishedAt`, `status` (`completed`/`killed`/`failed`), `cause` and `detail`
  (`exit code: 0`), keyed to the tool call by `toolCall.callId`. That is a source-reported
  per-tool duration and a killed/failed state that the tool result alone does not show.
- **Where:** [DeepSeekHarnessFormatTypes.swift](../AgentSessions/DeepSeekHarness/DeepSeekHarnessFormatTypes.swift)
  `v4Dispositions` marks both types `intentionallyIgnored`; the parser renders no row.
- **Fix shape:** join `job/settled` to its `tool/result` by call id and show duration and a
  non-`completed` status on the tool row. Same UI question as the Kimi tool-duration entry.
- **Why deferred:** found during the 2026-10-21 drift fix; admitting the events (so 0.2.1
  sessions show at all) came first.
- **Risk if wrong:** only DSH and Kimi report tool durations, so the UI must degrade
  cleanly for every other source.
- **To close:** DSH tool rows show source-reported duration and kill/failure state, or the
  fields are declared redundant.

### Codex MCP attribution sources are preserved but never shown
> **open** · sev: low · urg: low · verified 2026-09-26

- **What:** Codex 0.157.1 adds `response_item.metadata.mcp_attribution.sources`, with
  `plugin_id`, `server_name`, `tool_name`, and `first_turn_id`. The nested monitor now
  detects the shape and the normal fixture covers it with synthetic placeholders, but
  Agent Sessions does not use these fields to explain which connector or plugin supplied
  an answer.
- **Where:** the weekly report
  `scripts/probe_scan_output/agent_watch/20260926-172847-815216Z-p76575/report.json`,
  [small.jsonl](../Resources/Fixtures/stage0/agents/codex/small.jsonl), and the generic
  Codex response-item parsing path.
- **Fix shape:** measure how often attribution appears and whether one response can name
  several sources, then expose a compact source label in transcript details while keeping
  internal turn IDs out of the visible UI.
- **Why deferred:** this sweep proves the schema and preserves it, but one local record
  does not establish the right grouping or wording for a user-facing attribution.
- **Risk if wrong:** connector-backed answers remain anonymous even though Codex records
  their plugin, server, and tool provenance.
- **To close:** a redacted fixture with one and multiple sources, parser behavior tests,
  and a UI decision for source labels and disclosure details.

### OpenClaw 2026.10.5 deleted, reset and cold transcripts are not read
> **open** · sev: low · urg: low · verified 2026-10-21

- **What:** in the SQLite store, a deleted or reset session moves to
  `session_transcript_archives` (`encoding` identity or zstd, one blob per generation),
  and an idle one can move to `session_transcript_cold_archives` (`storage` file or
  sqlite). The app reads only `transcript_events`. Legacy `.jsonl.deleted.*` files still
  show with "include deleted", but sessions deleted after the 2026.10.5 import do not,
  and a cold session lists with its count but will not open (telemetry says so).
- **Where:** [OpenClawSqliteReader.swift](../AgentSessions/OpenClaw/OpenClawSqliteReader.swift)
  (`coldArchiveLookup`, `queryEvents`); both tables were empty on this machine on
  2026-10-21, and the fixture `Resources/Fixtures/stage0/agents/openclaw/sqlite/openclaw-agent.sql`
  carries their columns only.
- **Fix shape:** read upstream's archive and cold-archive readers in npm `openclaw`
  (`dist/session-transcript-retained-data-*.mjs`, `session-accessor.sqlite-*`) for the blob
  framing, then decode them read-only and list deleted sessions behind the existing
  include-deleted preference.
- **Why deferred:** no local rows to verify the blob framing against; guessing it risks
  showing a wrong transcript.
- **Risk if wrong:** deleted OpenClaw sessions quietly drop out of the include-deleted view.
- **To close:** a real archived row (redacted into the fixture), reader tests, and a
  weekly bucket for the archive blob shape.

### OpenClaw message provenance is richer than the current origin inference
> **open** · sev: low · urg: low · verified 2026-10-21

- **What:** current OpenClaw messages add `sourceChannel` and an `__openclaw` object with
  `mirrorOrigin`, `mirrorIdentity`, `senderIsOwner` and, since 2026.10.x,
  `upstreamUserText` (22 of 41 user rows on 2026-10-21). The app still infers origins
  from user prompt prefixes and separate conversation metadata, so this direct message
  provenance is retained only in raw JSON.
- **Where:** the weekly report
  `scripts/probe_scan_output/agent_watch/20260926-172847-815216Z-p76575/report.json`,
  [OpenClawSessionParser.swift](../AgentSessions/Services/OpenClawSessionParser.swift),
  and the synthetic current-shape row in
  [small.jsonl](../Resources/Fixtures/stage0/agents/openclaw/small.jsonl).
- **Fix shape:** measure the fields across Telegram, cron, TUI, and mirrored sessions;
  establish precedence against existing conversation metadata and prompt-prefix rules;
  then use the proven source for `repoName` and origin labels.
- **Why deferred:** field presence alone does not establish whether mirror identifiers
  are stable labels, private account IDs, or transport internals. The sweep records only
  key shapes and cannot safely choose a visible value.
- **Risk if wrong:** the app can continue relying on brittle text-prefix inference even
  when OpenClaw supplies direct channel provenance.
- **To close:** privacy-reviewed value classes, precedence tests for all four origins,
  and a parser change that never displays private mirror identifiers.

### Telemetry: Kimi, Qwen and OpenClaw all carry token telemetry — build the accumulators
> **partial** · sev: low · urg: low · verified 2026-10-15
- **Update 2026-10-15:** tokens shipped for all three — `KimiTelemetryAccumulator`, `QwenTelemetryReader`, `OpenClawTelemetryProvider`, each descriptor `tokens: .supported` (5.6, `d819824c`..`eec26ad2`). Cost is still `.partial` for all three; that is the only residue. The Review below describes the pre-fix state.
- **Review 2026-10-01:** The engine still dispatches only Codex, Claude, Pi, and Copilot; Kimi, Qwen, and OpenClaw descriptors still declare telemetry unavailable. Recommendation: keep open and implement after choosing each provider's authoritative usage layer and overlap/deduplication rules.
- **Evidence:** AgentSessions/Telemetry/SessionTelemetryEngine.swift:91,182-203; AgentSessions/Kimi/KimiSourceDescriptor.swift:13; AgentSessions/Qwen/QwenSourceDescriptor.swift:31; AgentSessions/Model/OpenClawSourceDescriptor.swift:15.

- **What:** `SessionTelemetry` covers Codex, Claude, Pi and Copilot. These three were
  deferred on a fixture key scan that found "a model name and no token counts at all".
  **That scan was wrong.** Measured against the real stores on 2026-08-31, all three carry
  full per-turn token telemetry, and one carries cost.
- **Kimi** — `~/.kimi-code/sessions` (26 files, 390 records). `usage.inputOther`
  (28 records, 119–10,982), `usage.inputCacheRead` (28, 1,792–40,960),
  `usage.inputCacheCreation` (28, all 0), `usage.output` (28, 42–937). The same four repeat
  under `event.usage.*`. `usageScope` is `"turn"` or `"session"` — Kimi emits per-turn
  records **and** a session rollup. `maxTokens` gives the context window (131,072 /
  262,144). No cost field. Convention is Claude-style by construction: the field is named
  `inputOther`, i.e. the non-cache remainder. There is no `totalTokens` to cross-check, so
  the naming is the only evidence — say so in the test rather than implying a measurement.
  **This fixture really is trimmed:** `Resources/Fixtures/stage0/agents/kimi/` has only
  `maxTokens` / `tokensBefore` / `tokensAfter`, no `usage.*`. Refresh it first.
- **Qwen** — `~/.qwen/projects` (9 files, 296 records). Three overlapping layers:
  `systemPayload.uiEvent.{input,output,thoughts,tool,cached_content,total}_token_count`
  (57 records, input 12,131–118,830); `usageMetadata.{promptTokenCount,
  candidatesTokenCount, thoughtsTokenCount, cachedContentTokenCount, totalTokenCount}`
  (13 records, Gemini-shaped); and session rollups under
  `toolCallResult.resultDisplay.executionSummary.*` (up to 1,239,327 total). Model is
  `systemInfo.modelVersion`. No cost field. Pick **one** layer and pin the choice in a test.
  The fixture is **not** trimmed — `qwen/system_telemetry.jsonl` already carries all six
  `*_token_count` fields; their values are zero, which is the likely reason a nonzero filter
  reported them missing. Caveat: the only real `.jsonl` files here are from April, so
  re-check field names against a fresh session before pinning.
- **OpenClaw** — `~/.openclaw/agents/main/sessions` (44 files, 3,196 records). The richest
  of the ten and **the only source that ships vendor-computed dollars**:
  `message.usage.{input, output, cacheRead, cacheWrite, totalTokens}` (363 records, 179
  nonzero, input to 172,970) plus `message.usage.cost.{input, output, cacheRead, cacheWrite,
  total}` (total to $0.5225). A second, Codex-shaped layer sits on 316 records —
  `payload.info.{last,total}_token_usage.*` — because OpenClaw proxies an OpenAI provider
  (`systemPromptReport.model` = `gpt-5.4`). Decide which layer is authoritative first.
  The normal fixture now carries this shape with synthetic zero-cost values; the
  accumulator and overlap decision remain open.
- **OpenClaw convention: Claude-style, measured.** Over all 133 records with a nonzero
  `cacheRead`, `totalTokens == input + output + cacheRead + cacheWrite` holds **133/133**;
  the Codex reading (input already includes cache) matches **0/133**. Same shape as the
  resolved Pi entry below — pin it with the same kind of test.
- **To close:** refresh the Kimi fixture, add an accumulator per
  `AgentSessions/Telemetry/PiTelemetryAccumulator.swift`, and flip each descriptor's
  `TelemetryCapabilities`. OpenClaw can declare `cost: .available` without a price table;
  Kimi and Qwen cannot.
- **Risk if wrong:** none to runtime — all three declare every telemetry dimension
  `unavailable`, so the engine returns nil for them and no number is ever shown.

### Telemetry: the seven "near-empty" sources, measured — five have data, two do not
> **partial** · sev: low · urg: low · verified 2026-10-01
- **Review 2026-10-01:** Rechecked descriptors leave OpenCode, Hermes, and fx telemetry unavailable; measured Devin, Cursor, and Antigravity remain valid negative capabilities, while Grok still depends on its unread sidecar. Source measurements are complete, but positive sources are not surfaced. Recommendation: keep partial, prioritize Hermes/OpenCode reads, and retain negative findings unless their stores change.
- **Evidence:** AgentSessions/OpenCode/OpenCodeSourceDescriptor.swift:13; AgentSessions/Hermes/HermesSourceDescriptor.swift:13; AgentSessions/Fx/FxSourceDescriptor.swift:27; AgentSessions/Grok/GrokSourceDescriptor.swift:18.

- **What it said:** a key scan across every stage0 fixture found no model or token data for
  **Antigravity, OpenCode and fx**, only a bare `model` for **Cursor, Devin, Hermes**, and
  only `reasoning_effort` for **Grok**. The entry flagged this as suspicious. It was right
  to.
- **Root cause of the entry itself:** the scan under-reported against **its own fixtures**.
  `qwen` fixtures carry all six `*_token_count` fields, `opencode` carries
  `"tokens":{"input":120,"output":16}`, `fx` carries `total_input_tokens` /
  `total_output_tokens`, and the synthetic `devin` fixture claimed `num_tokens: 42` even
  though the real store never populates it. Only the **kimi, openclaw, grok, hermes, cursor
  and antigravity** fixtures genuinely carry none. So "the fixtures are trimmed" explains
  two sources; a broken scan explains three; and Devin's hand-written value was not real
  evidence. Do not re-run that scan — measure the real store.
- **OpenCode — SQLite, rich.** `~/.local/share/opencode/opencode.db`, `session` table:
  `model`, `cost` REAL, `tokens_input`, `tokens_output`, `tokens_reasoning`,
  `tokens_cache_read`, `tokens_cache_write`. 76 sessions: 75 nonzero input and output,
  62 cache-read, 27 reasoning, 25 cache-write, 3 nonzero cost. Per-message detail also
  exists in `message.data` JSON — `tokens.{input, output, reasoning, cache.read,
  cache.write, total}`, `cost`, `modelID`. **Trap:** the `session.model` column is a JSON
  blob (`{"id":"grok-4.6","providerID":"xai","variant":"default"}`) populated on only
  20/76 rows; `message.data.modelID` is the reliable model source.
- **Hermes — SQLite, rich, and already open.** `~/.hermes/state.db`, `sessions` table
  carries a complete pre-aggregated row: `model`, `input_tokens`, `output_tokens`,
  `cache_read_tokens`, `cache_write_tokens`, `reasoning_tokens`, `estimated_cost_usd`,
  `actual_cost_usd`, `cost_status`, `cost_source`, `pricing_version`, `billing_provider`,
  `billing_mode`, `api_call_count`. 121 sessions: 120 with a model, 64 with nonzero
  input/output, 40 cache-read, 16 reasoning, 5 cache-write, 64 with `estimated_cost_usd`.
  AS already opens this database read-only at
  [HermesSessionParser.swift:441](../AgentSessions/Services/HermesSessionParser.swift).
  This is a column read, not an accumulator. **Two traps:** `messages.token_count` exists
  but is NULL in all 1,283 rows — do not read it; and `estimated_cost_usd = 0.0` with
  `cost_status = 'included'` and `billing_provider = 'openai-codex'` means *subscription-
  billed, not priceable*, never "$0".
- **Grok — rich, in a file we do not read.** `~/.grok/sessions/<project>/<uuid>/updates.jsonl`
  carries `params.update.usage.{inputTokens, outputTokens, reasoningTokens, cachedReadTokens,
  cacheCreationTokens, totalTokens, costUsdTicks, modelCalls, numTurns, apiDurationMs}` plus
  a per-model breakdown under `usage.modelUsage.<model>.*`, and `params._meta.totalTokens`
  on 724 records. AS reads only `chat_history.jsonl` and `summary.json`. Same root cause as
  the related entry below, which **blocks** this one. `costUsdTicks`
  (833,561,000–24,434,540,000) needs its scale calibrated before it is shown as dollars.
- **fx — mis-scanned; session totals only.** `session.json` carries `total_input_tokens`,
  `total_output_tokens`, `preferences.model`, `preferences.effort` at the top level — in the
  repo's own fixture. Enough for `tokens: .available`, **not** for `cost`: no cache or
  reasoning split, so the cost calculator has nothing to price. Not verifiable further here
  — `fx` is not installed and `~/.fx/sessions` does not exist.
- **Devin — genuine negative, steward-measured.** On 2026-09-01 @thedavidweng ran the
  read-only query from [#67](https://github.com/jazzyalex/agent-sessions/issues/67#issuecomment-5501897068)
  against 253 sessions / 394,495 message nodes on CLI 3000.6.7. `cogs_json` is Cognition
  configuration, not cost: all 898 `num_tokens` leaves are null. The message-node
  `metadata.num_tokens` field is populated in **0/394,495** nodes. `num_tokens_preceding`
  is populated but is a compaction/context cursor, not usage. `sessions.metadata` carries
  `total_credit_cost` and `total_acu_cost`, but both are zero in every one of 251 populated
  rows. Verdict: the local store has no trustworthy per-session token or cost telemetry.
  This is steward evidence and cannot be independently reproduced on the maintainer's empty
  Devin store; the reported counts are sufficient for the negative capability decision.
- **Cursor — genuine negative, measured.** `~/.cursor/chats/<md5>/<uuid>/store.db` is a
  content-addressed blob store (`blobs(id, data)` + `meta(key, value)`, hex-encoded JSON in
  `meta`). Across 6 databases: 177 blobs, 52 JSON, 125 protobuf. The JSON blobs carry
  `content[].providerOptions.cursor.modelName` (`composer-2.5`, `cursor-grok-4.5-high`) and
  nothing else relevant. A top-level protobuf varint scan over all 125 binary blobs found
  zero values in a token-plausible range. A binary-inclusive grep for every token key name
  across the whole of `~/.cursor` returns nothing. `ai-tracking/ai-code-tracking.db` counts
  lines of AI-authored code, not tokens. Note `meta` carries a `blobEncryptionKey` — future
  blobs may be encrypted. Verdict: `configuration` available, everything else genuinely
  absent.
- **Antigravity — genuine negative, measured.** 32 `transcript.jsonl` files across
  `~/.gemini/antigravity/brain` and `~/.gemini/antigravity-cli/brain`, 357 records,
  12 record types. The complete key set is `type`, `content`, `created_at`, `source`,
  `status`, `step_index`, `truncated_fields[]`, `tool_calls[].name`, `tool_calls[].args.*`.
  No model, no tokens, no usage anywhere; a recursive grep across both brain roots returns
  one hit, inside a task log's prose. The rest of the store is `task.md` / `walkthrough.md`
  documents, screenshots and a git-object store. Verdict: nothing to read.
- **To close:** Hermes and OpenCode first (column reads, both yield `cost` directly), then
  fx (`tokens` only). Grok waits on the sidecar entry. For **Devin, Cursor and Antigravity
  the answer is now final** — keep their telemetry unavailable, record the measured reasons,
  and stop re-investigating unless their storage formats change.
- **Related:** [Grok session sidecars are neither watched nor read](#grok-session-sidecars-are-neither-watched-nor-read)
  explains Grok and blocks it.

### Telemetry: Copilot now writes a usage record for every model call
> **open** · sev: low · urg: low · verified 2026-10-21

- **What:** Copilot 1.0.95 adds a `session.usage_record` event after each model call.
  It carries `inputTokens`, `outputTokens`, `cacheReadTokens`, `cacheWriteTokens`,
  `reasoningTokens`, `cost`, `duration`, `timeToFirstTokenMs`, `maxPromptTokens`,
  `model` and `copilotUsage.totalNanoAiu`. Both model calls in each 1.0.95 and 1.0.97
  prebump session have one. `session.shutdown` and `session.usage_checkpoint` also gain
  `accountingSnapshot` and `providerModelMetrics`. The existing `modelMetrics` map is
  unchanged, so today's telemetry still reads.
- **Where:** [CopilotTelemetryAccumulator.swift](../AgentSessions/Telemetry/CopilotTelemetryAccumulator.swift)
  reads `modelMetrics` from the shutdown summary only.
  [CopilotSessionParser.swift](../AgentSessions/Services/CopilotSessionParser.swift)
  sends `session.usage_record` to the `default:` branch, so each call adds a
  `[session.usage_record]` meta row.
- **Fix shape:** accumulate per-call records for live token and cost figures before
  shutdown, and for sessions that never write a shutdown summary. This may also answer
  the subagent-token entry below.
- **Why deferred:** found by the 2026-10-13 format check; only three sessions carry it.
  1.0.101 (2026-10-21) adds `customToolCallCount`, `unmatchedToolResultCount` and
  `orphanToolCallCount` to the usage object; they are tool-pairing counters, not tokens,
  and do not change the fix shape.
- **Risk if wrong:** summing per-call records and the shutdown summary would double
  count. `usageAccountingWatermarks` looks like the upstream guard against that; read
  it before adding anything.
- **To close:** Copilot telemetry uses the per-call records, or the event is declared
  noise and hidden from the meta rows.

### Telemetry: Copilot subagent tokens may be invisible to the shutdown summary
> **open** · sev: med · urg: low · verified 2026-10-01
- **Review 2026-10-01:** CopilotTelemetryAccumulator still consumes session.shutdown and session.model_change only; it does not read agentMetrics or subagent.completed. No real Copilot subagent sample in this checkout proves whether shutdown totals already include those tokens. Recommendation: keep open as verify-first; compare a real subagent session before changing accounting.
- **Evidence:** AgentSessions/Telemetry/CopilotTelemetryAccumulator.swift:46-57,99-143; `rg -n 'agentMetrics|subagent\.completed' AgentSessions/` returns no matches.

- **What:** `CopilotTelemetryAccumulator` reads tokens only from `session.shutdown`, taking
  `data.modelMetrics[*].usage` when present and falling back to `data.tokenDetails`. Two
  other places in the same record carry token-ish data and are NOT read:
  `data.agentMetrics.<agent>.modelMetrics` (per-agent, empty in the fixture) and the separate
  `subagent.completed` event, which carries `model` and `totalTokens`.
- **Why it matters:** if Copilot accounts subagent spend under `agentMetrics` rather than
  rolling it into the top-level `modelMetrics`, every session that used a subagent
  **undercounts** — silently, since fail-closed pricing only triggers on unknown models, not
  on missing ones.
- **Why it was not just fixed:** the fixture cannot answer it. `agentMetrics.main.modelMetrics`
  is `{}` and `subagent.completed.totalTokens` is `0`, so summing them would be guessing, and
  guessing wrong here double-counts instead of undercounting.
- **To close:** find a real Copilot session that ran a subagent. Compare
  `sum(modelMetrics[*].usage)` against `sum(agentMetrics[*].modelMetrics[*].usage)` and the
  `subagent.completed` totals. If the top-level map already includes subagent spend, record
  that and close. If not, add the missing source and a test.
- **Where:** [CopilotTelemetryAccumulator.swift](../AgentSessions/Telemetry/CopilotTelemetryAccumulator.swift)
  `consumeShutdown`.

### Telemetry: Pi's `usage.input` convention — RESOLVED, Claude-style
> **closed** · sev: med · urg: — · verified 2026-08-31

- **Question:** does Pi's `message.usage.input` mean FRESH input with `cacheRead` counted
  separately (the Claude convention), or does it already INCLUDE cache reads (the Codex
  convention, where fresh input is the difference)? The fixture could not tell: its cache
  counters are all zero and `totalTokens` (19) equals `input + output` under either reading.
- **Answer: Claude-style — `input` is fresh, `cacheRead` is additional.** Measured against
  real sessions in `~/.pi/agent/sessions`: every record with a non-zero `cacheRead` satisfies
  `totalTokens == input + output + cacheRead` exactly (1201 + 758 + 1024 = 2983;
  1955 + 98 + 1024 = 3077). Under the Codex reading those totals would have been 1959 and
  2053. Zero records matched the Codex shape.
- **Caveat on sample size:** only 2 local Pi sessions exist, giving 4 usage records, 2 of them
  with a non-zero `cacheRead`. The arithmetic is unambiguous on both, but the sample is small
  — if Pi ever reports a total that disagrees with `input + output + cacheRead + cacheWrite`,
  re-open this.
- **Pinned by:** `testInputIsFreshAndCacheReadIsAdditional` in
  [PiTelemetryAccumulatorTests.swift](../AgentSessionsTests/PiTelemetryAccumulatorTests.swift),
  which uses the observed numbers and fails loudly if anyone switches the convention.

### Codex 0.151 moved subagent identity off `agent_role` and 28% of badges went blank
> **open** · sev: med · urg: low · verified 2026-10-01
- **Review 2026-10-01:** The two Codex session-indexing parse paths still derive subagentType from agent_role; agent_nickname is read by the runway path but does not supply the session-list badge. Recommendation: keep open; add one shared decoder with agent_path then nickname fallbacks, preserving parent_thread_id as the hierarchy edge.
- **Evidence:** AgentSessions/Services/SessionIndexer.swift:2381-2383,2846-2848; AgentSessions/CodexStatus/CodexRunwayModel.swift:2153; AgentSessions/Views/UnifiedSessionsView.swift:4423.

- **What:** in `session_meta.payload.source.subagent.thread_spawn`, Codex 0.151 leaves
  `agent_role` null and carries the identity in new siblings `agent_path`
  (`/root/git_migration_audit`) and `agent_nickname` (`Bernoulli`), alongside `depth`.
  **Measured 2026-08-30** over the 400 most-recently-modified rollouts: 287 `thread_spawn`
  subagents, **`agent_role` null on 80 of them (27.9%)**; `agent_nickname` present on
  **287/287**, `agent_path` on 79 of the 80. Surviving `agent_role` values are `explorer`
  (161), `worker` (26), `default` (20). Those 80 sessions nest correctly and render
  **unlabeled**.
- **Where:** `subagentType` is set only from `agent_role` at
  [SessionIndexer.swift:2383](../AgentSessions/Services/SessionIndexer.swift:2383),
  duplicated at [:2848](../AgentSessions/Services/SessionIndexer.swift:2848); the badge is
  gated on it at
  [UnifiedSessionsView.swift:4423](../AgentSessions/Views/UnifiedSessionsView.swift:4423).
  `agent_path`, `subagent_history_start_ordinal`, `thread_source`, `multi_agent_version`
  and `forked_from_id` appear nowhere in `AgentSessions/`. **`agent_nickname` has exactly
  one reader —
  [CodexRunwayModel.swift:2153](../AgentSessions/CodexStatus/CodexRunwayModel.swift:2153) —
  so the Runway HUD names these subagents while the session list beside it shows them
  blank.**
- **Not the problem — do not build this:** the hierarchy already works. Children carry
  `source.subagent.thread_spawn.parent_thread_id`, already read at
  [SessionIndexer.swift:2382](../AgentSessions/Services/SessionIndexer.swift:2382) into
  `Session.parentSessionID` and nested by
  [SubagentHierarchyBuilder](../AgentSessions/Services/SubagentHierarchyBuilder.swift:57).
  The new `agent_thread_id` on `SubAgentActivity` items does resolve — 27 of 27 (100%)
  against real rollouts across 1782 files — but it is a redundant second path to a link
  the app already has.
- **Fix shape:** fall `subagentType` back to the last component of `agent_path`, then
  `agent_nickname`, when `agent_role` is null. Codex's `source.subagent` is decoded in
  **three** hand-maintained copies —
  [SessionIndexer.swift:2381](../AgentSessions/Services/SessionIndexer.swift:2381),
  [:2846](../AgentSessions/Services/SessionIndexer.swift:2846), and
  [CodexRunwayModel.swift:2240](../AgentSessions/CodexStatus/CodexRunwayModel.swift:2240),
  whose comment says it is *"Kept identical to SessionIndexer's two parse blocks"* — so
  extract one decoder and fix it once rather than patching three.
- **Risk if wrong:** `agent_thread_id` is **not** a child pointer. A child's transcript
  contains `SubAgentActivity` items naming its **parent** (`agent_path: "/root"`) — 11 of
  53 observed. Deriving edges from it without checking `agent_path` depth against the
  file's own thread id inverts those. Separately, `payload.session_id` on a child is the
  **parent's** uuid while `payload.id` is its own; that trap is already guarded at
  [Session.swift:758-763](../AgentSessions/Model/Session.swift:758) and must not be
  reintroduced. `agent_path` is absent pre-0.151, so it must be a fallback, never a
  requirement.
- **Why deferred:** the labeling fix is small but sits behind the three-way duplication,
  which is the actual work. The `SubAgentActivity` transcript-rendering half belongs with
  *Codex `item_completed` describes shell calls the transcript still renders raw* below —
  same event family, same `.meta` fall-through — and is low volume besides: 78 lines in 20
  of 1782 sessions. (The 2026-08-30 sweep first reported ~1561 lines in 70 of 119; that
  was a substring count of `agent_thread_id`, not a count of items. Corrected here.)
- **To close:** a 0.151 subagent row shows a name derived from `agent_path` /
  `agent_nickname` when `agent_role` is null; a pre-0.151 subagent still shows its
  `agent_role`; one decoder serves all three callsites. Fixture covers both the
  `agent_role: null` + `agent_path` form and the legacy form.

### Watch list from the 2026-08-21 format sweep
> **open** · sev: low · urg: low · verified 2026-09-29

- **Added by the 2026-09-29 Claude 2.1.285 sweep** — retained as watch items because
  they carry potentially useful state but do not yet justify a presentation surface:
  - **`fallback_credit`** — records whether a turn used fallback credit; promote if it
    varies in enough real sessions to explain user-visible usage behavior.
  - **`renderedRole`** — records the role Claude rendered for an attachment; promote if
    it changes transcript attribution or visibility.
  - **`credential_org.organizationUuid`** — organization identity metadata. The fixture
    keeps only a redacted placeholder; promote only for an explicit account-scope need.
  - **`turnPosition`** — source ordering metadata; use it if timestamp ordering proves
    insufficient.
- **Settled 2026-09-29, do not re-open:** Claude `builtInTypes`,
  `nameOnlyAnnouncements`, and prompt-snapshot flags are harness/configuration plumbing.
  They remain sanitized fixture coverage and do not need a product surface.
- **Copilot `tool.execution_start.data.toolTitle`** — observed once in 1.0.89 as
  `Running command` beside `toolName: bash`. It may become a useful friendly label if it
  grows beyond the current redundant single observation.
- **Settled 2026-09-29, do not re-open:** Copilot system `contentBlocks` are internal
  prompt assembly, and Responses reasoning `encrypted_content` / block IDs are opaque
  provider metadata. Fixtures retain only their redacted structure.

- **Added by the 2026-08-30 sweep** (codex 0.151.0, claude 2.1.251) — all ruled *watch*,
  none earning a surface yet:
  - **Codex `world_state.payload.state.context_window_guidance`** — empty string in every
    observation, 11 of 119 sessions. The name suggests context-budget advice; promote if
    it ever carries text.
  - **Codex `persistent_mode` / `managed_developer_instructions`** — both empty `{}`, 11
    and 24 of 119 sessions. They surfaced as `unknown_types` only because an empty dict
    creates a fingerprint bucket with no keys; they are not new event types.
  - **Codex `subagent_history_start_ordinal`** — the parent-history position a child
    forked from, 10 of 119 sessions. Same family as the `ordinal` already parked here;
    only becomes interesting if a subagent transcript is ever rendered with its inherited
    prefix trimmed.
  - **Claude `attachment:deferred_tools_delta.failedMcpServers`** — would name which MCP
    servers failed to load, which a user would want. Empty `[]` in all 29 observations, so
    there is nothing to show yet. Promote on the first non-empty sighting.
  - **Claude `queue-operation.reason`** — single observed value `absorbed_mid_turn`, 56
    lines across 11 of 212 sessions. `queue-operation` already renders as `.meta`.
- **Settled 2026-08-30, do not re-open:** Codex
  `inter_agent_communication_metadata.ordinal` is the same `ordinal` already logged below,
  now appearing on one more record type — noise, not a second sighting worth promoting.
  Codex `agent_thread_id` was investigated as a hierarchy source and rejected: the app
  already reads `parent_thread_id`, so it is a redundant path (see the 0.151 badge entry
  above). Claude `user.queueSkipAttachments` is a plumbing bool, always `true`, 19
  observations — noise.
- **What:** fields upstream started emitting that are real but do not yet earn a surface.
  Recorded so they are not re-litigated at every sweep, and so a second sighting can
  promote one:
  - **Codex `results`** — web-search items with `title`, `url`, `snippet`, `domain`,
    `thumbnail_url`. Search results render anonymously today; promote if search turns
    become common.
  - **Codex `active_permission_profile`** — seen as `{id: ":danger-full-access"}` on
    `turn_context`. A permission state the UI hides; promote if it varies within a
    session.
  - **Codex `ordinal`** — now on every record (915 of 915 in the sample). A monotonic
    sequence number is a stronger ordering key than a timestamp; reach for it if
    transcript ordering ever proves unstable.
  - **OpenCode `part.patch`** — a `hash` plus the `files` a turn changed, but only 16 of
    ~8,900 parts. Too rare to build on; count again before promoting.
  - **Claude `user.turnCompanion`** — 6 records across 60 sessions, on skill-invocation
    turns. Too rare to read anything into.
- **Settled this sweep, do not re-open:** Antigravity's `truncated_fields` is **already
  handled** —
  [AntigravityTranscriptParser.swift:43](../AgentSessions/Services/AntigravityTranscriptParser.swift:43)
  reads it and marks the clipped text. It is a JSON array in all 39 records across 28
  local transcripts, so the existing `as? [Any]` cast is right. It surfaced as drift only
  because the baseline fixture lacks the key — a fixture refresh, not work. Noted because
  it read like a UI gap on first pass.
- **Noise, deliberately not filed:** Claude `atis-latch` (275 records, `atis` always
  empty), `batching_reminder_sent`, `silent_turn_reminder`, `total_tokens_reminder` — all
  harness nudges; Codex `internal_chat_message_metadata_passthrough.create_time`; Kimi
  `runtime.set_binding`.
- **To close:** each line is either promoted to its own entry on a second sighting, or
  deleted as settled noise.

### Claude reports thinking time and permission decisions and nothing shows them
> **open** · sev: low · urg: low · verified 2026-10-11

- **What:** Claude 2.1.289 writes `thinkingDurationMs` on assistant records (46 of 179
  sessions from the last 7 days; sampled values 104 ms to 17.8 s) and `permissionDecision`
  (`decision`, `source`, `reasonType`) on user records (25 of 179 sessions). The second
  one says why a tool call ran: `config`/`mode`, `config`/`classifier`,
  `user_permanent`/`rule`, or `user_temporary`.
- **Where:** [ClaudeSessionParser.swift](../AgentSessions/Services/ClaudeSessionParser.swift)
  — no Swift code reads either key; both survive only in `rawJSON`.
- **Fix shape:** thinking time belongs with
  [TranscriptTurnTiming.swift](../AgentSessions/Services/TranscriptTurnTiming.swift),
  which derives timing from timestamps today. The permission decision is a label on the
  tool row.
- **Why deferred:** found by the 2026-10-11 format sweep; the sweep only refreshed the
  fixture.
- **Risk if wrong:** `thinkingDurationMs` is absent from about three quarters of recent
  sessions, so any UI must show nothing rather than zero. Only `accept` decisions were
  observed; the shape of a denial is unknown.
- **To close:** both values are shown, or each is declared noise with a reason.

### Claude `isMeta` user records still render as user prompts
> **open** · sev: low · urg: low · verified 2026-10-21

- **What:** Claude marks harness-injected `type:"user"` records with `isMeta: true`. No
  Swift code reads `isMeta`, so they parse as `.user`. Measured on 2026-10-21: 696 of
  102,789 user records, in 298 of 2,033 files, and none is a session's first user record.
  Families: skill bodies ("Base directory for this skill", 272), workflow/skill prompt
  expansions (141), peer or coordinator messages (77), local-command caveats (71), image
  placeholders (`[Image: original …]`, 62), slash-command expansions (40),
  `<system-reminder>` (32), the classifier-stop notice (1, handled). Titles are already
  protected by text filters (`Session.looksLikeAgentsPreamble`,
  `claudeLocalCommandPromptTail`), but these records still add user rows, user counts,
  prompt-navigation stops and turn starts.
- **Where:** [ClaudeSessionParser.swift](../AgentSessions/Services/ClaudeSessionParser.swift)
  `parseLineEvents` role inference;
  [TranscriptTurnTiming.swift](../AgentSessions/Services/TranscriptTurnTiming.swift).
- **Fix shape:** classify by family, not wholesale: skill bodies, command expansions,
  caveats and reminders become `.meta`; image placeholders stay tied to their image
  mapping; peer/coordinator messages probably stay visible but labelled as not typed.
- **Why deferred:** a wholesale `isMeta → .meta` would hide peer messages the user wants
  and could move image placeholders that inline image mapping and the image browser read.
  Not low-risk enough for a format-check fix.
- **Risk if wrong:** turn counts and analytics message counts shift for ~15% of files;
  needs before/after numbers.
- **To close:** each family has a decided kind with a parser test, or the current
  rendering is declared acceptable.

### OpenClaw 2026.10.7 cannot run a turn through the Codex harness
> **open** · sev: med · urg: med · verified 2026-10-27

- **What:** every `openclaw agent --local` turn fails about 2 s after `turn/start` with
  `codex app-server execution budget timed out` (`pendingStage=notification_queue`,
  `elapsedMs=null`), for `openai/gpt-5.6-terra` and `openai/gpt-5.6-sol` alike, in the
  real home and in the prebump sandbox. OpenClaw 2026.10.7 drives Codex CLI 0.164.0
  (updated the same week). No new OpenClaw session can be written, so OpenClaw stays
  verified at 2026.10.5.
- **Where:** prebump reports
  `scripts/probe_scan_output/agent_watch/20261027-042935-208834Z-p63972-prebump/report.json`
  and `scripts/probe_scan_output/agent_watch/20261027-052516-584009Z-p74561-prebump/report.json`.
- **Why deferred:** the failure is between two vendor CLIs; nothing in this repo calls
  the Codex app-server. The owner's `~/.openclaw/openclaw.json` routes every model
  through `agentRuntime: codex`, and changing that is the owner's call.
- **Risk if wrong:** OpenClaw format drift after 2026.10.5 goes unseen until turns work
  again.
- **To close:** an OpenClaw or Codex update (or a non-Codex runtime chosen by the owner)
  lets `./scripts/agent_watch.py --mode prebump --allow-real-home --agent openclaw`
  produce a session; then bump OpenClaw from that evidence.

### Re-check GPT-5.6 Sol promotional pricing after 2026-11-21
> **done** · 2026-12-01 · manifest 2026120101 and `testBundledSolRatesPreserveThePromotionAndRestoreListPricing`

### Watch list from the 2026-10-27 format sweep
> **open** · sev: low · urg: low · verified 2026-10-27

- **OpenCode refused requests** — assistant rows with `error` (`provider.free-limit`,
  `status` 429, `retryAfterMs`), `finish: "error"`, empty `content` and no `tokens`.
  Only this proven refusal counts as no usage
  (`OpenCodeV2MessageAdapter.isFailedRequestWithoutUsage`); any other error without
  tokens keeps usage unavailable, since it may have been billed. If a new refusal type
  shows up (another `error.type`), add it only with evidence that it is not billed.
  The error itself is not shown in the transcript; same candidate as the failed `idle`
  rows below.
- **Codex `configuration_update`** (0.164.0) — a `response_item` with
  `{reasoning: {effort}}` and `metadata.harness_authored_configuration: true`: the
  harness changed reasoning effort mid-session (`xhigh` -> `high`). Meta today; could
  feed reasoning-effort changes in Session Info.
- **Claude `tools-used`** (2.1.311) — `{type, tools: [tool names], sessionId}`, a
  session-level list of the tools used. Meta today; could feed a per-session tool
  summary without scanning the transcript.
- **Codex `function_call.encrypted_content`** (gpt-6.1-sol, 0.164.0) — an opaque blob
  on a collaboration `send_message` call, next to readable `name` and `arguments`.
  Noise unless a future call drops `arguments`, in which case the tool row loses its input.

- **OpenCode 2.1.4 failed turns** — `idle` rows with `outcome: "failed"` and an `error`
  object (`type` such as `provider.free-limit`, `message`, `status`, `response.body`).
  They adapt to a text-less meta row, so a turn that ended in a provider error shows
  nothing in the transcript. Candidate: render the error message like a failed tool
  result. 3 rows on disk, all from one session that hit the free-tier limit.
- **OpenCode `model-switched`** (`model`, `previous`, each `{id, providerID, variant}`)
  — a mid-session model change. Rates already follow each assistant row's own model;
  the session's listed model may be stale. Promote if the list or Quota Meter shows the
  wrong model after a switch.
- **OpenCode `synthetic` job notices** — `description` plus `metadata` (`source`,
  `shellID`, `jobID`, `state`, `truncated`, `exit`): a background shell job's
  completion notice. Meta today; check whether the text belongs in the transcript.
- **Codex `content_item_metadata[].provenance`** (0.164.0) — on `message`,
  `agent_message` and compaction `replacement_history` items: `{type: "harness", hook}`
  or `{type: "tool", namespace}`. It marks harness-injected and tool-sent content. Could
  replace guessing which developer/user records are injected; same class as
  *Claude `isMeta` user records still render as user prompts*.
- **Claude `user.sandboxed`** (2.1.308) — whether a tool call ran in the sandbox.
  Candidate badge on tool rows if the UI ever shows permission context; joins
  *Claude reports thinking time and permission decisions and nothing shows them*, which
  now also covers `permissionDecision.grantScope` (`once`) and `reasonCode`.
- **Copilot `cachePolicyTtlSeconds`** (1.0.103) — next to `cacheTtlSeconds` (1800 on a
  `gpt-6-luna` call). OpenAI now lists 30-minute and 12-hour cache-write rates; a TTL is
  what would pick between them if Copilot's own `cost` ever needs a cross-check.
- **Noise, deliberately not filed:** Codex `world_state.state.model` as
  `{model, instructions}` (the model is still on `turn_context`); Claude
  `compactMetadata.precomputed` and `runningTurnSends`, `auto_mode.finishExposedWork`,
  and image `source` blocks inside `api-request-blob` (request-log records the app skips).
- **To close:** each line is either promoted to its own entry on a second sighting, or
  deleted as settled noise.

### Watch list from the 2026-10-11 format sweep
> **open** · sev: low · urg: low · verified 2026-10-11

- **Copilot `model.*` events** (`model_call_started/success/failure`, `turn_*`,
  `message`, `response`, `messages_snapshot`) — seen in 1 of 8 local sessions (1.0.89,
  a `gpt-4o-mini` side call with 151 prompt tokens). They fall to the parser's
  `default:` branch and render as `[model.*]` meta rows, 14 rows for two turns.
  `model_call_success` carries `responseUsage`, `copilotUsage.total_nano_aiu` and
  `quotaSnapshots.premium_interactions` (`remainingPercentage`, `resetDate`). Promote if
  main-model calls start emitting them: that would be Copilot's first per-call token
  source and a quota source with no probe. Also check then whether the meta rows are
  noise in the transcript.
- **Codex `turn_attribution`** (`task_started`, `compacted.resume_metadata`) — 2 of 60
  recent sessions; `turn_trigger` values `composer` and
  `send_user_message_async_question`, with `parent_turn_id` and `initiating_agent_path`.
  `task_complete.root_turn_id` is in 54 of 60. Possible source for turn and subagent
  hierarchy.
- **Codex `sender_user_messages` / `sender_deliveries`** — 1 of 60 sessions. Cross-agent
  message delivery records with `text`; check for duplicated or missing transcript text
  on a second sighting.
- **Pi 1.0 system-prompt record** — every 1.0.3 session starts with a `role: "system"`
  message whose `content` is empty and whose `sections` (`preamble`, `tools`, `rules`,
  `docs`, `cwd`) and `toolsAdded` hold the prompt and tool list. Assistant messages gain
  `thinkingLevel`. Seen in the two prebump sessions only; no real 1.0 session is on disk
  yet. Check how the empty system row renders once real sessions exist.
- **Pi 1.1.0 assistant `durationMs`** (2026-10-13) — source-reported time per assistant
  message. It joins the Kimi duration entry if per-turn timing gets a UI.
- **Antigravity `GENERIC.error`** — settled 2026-10-21 as noise: 2 records on disk, both
  `status: ERROR` permission denials whose `content` already carries the same text, and
  `content` now renders as the tool result (GENERIC was meta before 2026-10-21).
- **Claude `thinkingDisplay`** (2026-10-13 scan) — 1 record in 32 sessions from three
  days, on 2.1.296 with `claude-sonnet-5`: value `omitted`, with an empty `thinking`
  block and `thinkingDurationMs` 15906. It marks a turn whose reasoning text was not
  stored. Promote if it spreads: the transcript should then say the thinking was
  omitted instead of showing an empty block.
- **Claude `requestedModel`** — 1 of 179 sessions. Requested versus served model; it
  matters for `$` pricing only if the two differ.
- **Noise, deliberately not filed:** Claude `serverClassifierRequest`,
  `serverClassifierContext`, `deferred_tools_delta.surfacedDefinitions`,
  `removedByBlock`, `deferred_tools_record.toolInputCopies`, `prompt_snapshot.inlineTools`,
  `toolChangeHeader`, `renderedBesideToolResult`, `queue-operation` ids; Codex
  `world_state.state.tools` (keyed by tool name, now opaque in the fingerprint) and
  `model_catalog`; Copilot `session.resume.data.eventsFileSizeBytes`, `autoTier`.
- **Handled, fixture only:** Antigravity `PLANNER_RESPONSE.{input_tokens,output_tokens,
  cache_read_tokens}` — read by `AntigravityTelemetryAccumulator`.
- **To close:** each line is either promoted to its own entry on a second sighting, or
  deleted as settled noise.

### Watch list from the 2026-10-21 Qwen 0.25.3 source review
> **open** · sev: low · urg: low · verified 2026-10-21

Read from the v0.25.3 writer only; no 0.25.x transcript exists here, so nothing below
could be measured (§1e "measure before promoting"). Each line is a candidate the day a
real session shows it.

- **`session_approval_mode`** (system, `{mode, prePlanMode?, planExecutionMode?}`) — a
  mode change the UI hides. Renders as a meta row today.
- **User `executionContext`** (`{modelId, authType?, approvalMode}`) on every prompt —
  per-turn model and approval mode. The session model still comes from assistant records.
- **`omni_recall`** — the memory-recall payload given to the model for a turn.
- **`agent_message.systemPayload.totalTokens` and `author`** — tokens and identity of a
  session agent's run (daemon multi-agent only). The records render as meta rows now.
- **`/goal` title fallback** — upstream names a session whose only prompt was `/goal`
  with the goal objective (`extractGoalObjectiveFromRecords`); we show the raw prompt.
- **Managed sessions** (`qwen serve --experimental-paired-engines`) — history is in
  `managed_session_*_v1` journal records and is not projected; such a session shows
  meta rows only. Revisit if Managed leaves experimental.
- **Pre-existing, not a 0.25 change:** upstream titles a session only from subtype-less
  user records; we also accept `mid_turn_user_message` and `realtime_message`.
- **To close:** promote a line on a real sighting, or delete it as settled.

### fx schema 4: value pass from the 2026-10-21 source build
> **open** · sev: med · urg: med · verified 2026-10-21

Built from the vercel-labs/fx v0.0.14 writers (`session_event.zig`, `session_codec.zig`,
`session_log.zig`); no real 0.0.8+ session has been read here, so nothing below is
measured (§1e). **Handled** (reader + `FxSessionParserTests` schema-4 tests): frame text,
tool calls/results keyed by `call_id`, `preview` + `tool-results/<artifact_ref>`,
`completeness`, `created_at_ms`, frame `timestamp_ms`, `turn_summary.started_at_ms` (prompt
time), `steering`, `interrupted`, `context_checkpoint`, manifest `title`/`model`/`effort`,
`recovery.json`. **Noise:** `argument_integrity`, `final_identity`, `provenance`,
`provisional_id`, `provider_result`, `provider_replay.parts_json`, `permission_feedback`,
`review_feedback`, `command_replay_*`, `work_id`, `fast_mode`, `conversation_language`.

- **Candidate — token totals regressed for schema 4.** `FxTelemetryReader` reads the
  schema-3 manifest's `total_input_tokens`/`total_output_tokens`; the schema-4 manifest has
  neither, so 0.0.8+ sessions show no tokens. Every `turn_completed`/`interrupted` carries
  `turn_summary.token_progress {input_tokens, output_tokens, input_exact, output_exact}`
  plus `turn_duration_ms` and `thinking_duration_ms`: a per-turn token and duration
  source. `usage-v2.json` is unaudited. **Fix shape:** sum `token_progress` per turn in a
  schema-4 telemetry path; keep the exact flags. **To close:** measure on a steward session.
- **Watch — `subagent_child: true`** manifests: child sessions list as top-level rows; the
  parent's `children.json` names them. Matches the existing "subagent hierarchy"
  unsupported surface.
- **Watch — `committed_file_presentation`** (per-edit diff lines, `content_handle` into
  `tool-results/diff-*.json`), `command_process_presentation` (exit code),
  `turn_completed.files[]` (file evidence per turn), `tool_image_handle`.
- **Watch — sessions v2.** fx 0.0.14 has an opt-in `--sessions-v2` store under
  `~/.fx/sessions/v2/` (skipped by discovery). fx `main` after v0.0.14 removes the
  schema-4 store and converts sessions into v2 (PR vercel-labs/fx#1328, 2026-10-19), so
  the next fx release likely needs a new reader. **Why deferred:** unreleased.
- **Preferences copy** (`PreferencesView+Fx.swift`) still says sessions hold
  `checkpoint.json`. Changing it changes a String Catalog key, which needs a reviewed
  update of the `validate_localization_catalogs.py` key baseline.

### Codex retained-context completeness is not visible
> **open** · sev: low · urg: low · verified 2026-09-29

- **What:** the 2026-09-29 sweep found `compacted.payload.retained_context` completeness
  for both user and assistant messages, plus per-message `complete` state under
  `retained_source`. The current parser preserves the records as metadata but does not
  expose whether the retained context is complete.
- **Where:** the fields are present in the redacted Codex normal fixture. Codex event
  parsing retains the raw record, but no model or transcript view consumes these keys.
- **Fix shape:** determine how retained messages and verified answers relate to the
  visible transcript, then show an explicit completeness state without implying that
  omitted history is available locally.
- **Risk if wrong:** presenting the snapshot as complete could mislead a user when the
  source marks its retained context incomplete.
- **To close:** fixtures cover complete and incomplete retained context, and the session
  detail view explains which records are present and which are omitted.

### Codex session roots are not represented in the session scope
> **open** · sev: low · urg: low · verified 2026-09-25

- **What:** current Codex sessions can record `runtime_workspace_roots` on both session
  metadata and thread settings. The sampled values include multiple roots, while the
  session model currently presents a single working directory.
- **Where:** the additive fields are covered by the redacted normal fixture. No session
  model or view consumes these arrays.
- **Fix shape:** establish precedence and deduplication across session metadata and
  thread settings, then expose the roots as session scope while preserving the existing
  primary working directory.
- **Risk if wrong:** treating every listed root as the primary working directory could
  misstate the session's scope.
  - **To close:** a real multi-root session displays the correct primary root and full
  workspace scope, with duplicate and missing roots handled explicitly.

### Weekly Codex monitoring omits archived transcript roots
> **open** · sev: low · urg: low · verified 2026-10-01
- **Review 2026-10-01:** App discovery still scans archived_sessions, but the v5.5.1 archive change applies to Quota Meter calibration; weekly format monitoring still configures only the active sessions roots. Recommendation: keep open as a monitor-coverage gap and test active/archive discovery without duplicate paths.
- **Evidence:** AgentSessions/Services/SessionDiscovery.swift:136-147; docs/agent-support/agent-watch-config.json:18; docs/CHANGELOG.md:25.

- **What:** app discovery scans both `sessions` and the sibling `archived_sessions`
  directory, but weekly format monitoring samples only the active `sessions` roots.
  An archived rollout with a new schema could therefore be absent from the monitored
  union.
- **Where:** `AgentSessions/Services/SessionDiscovery.swift:136-147` adds archived roots;
  `docs/agent-support/agent-watch-config.json:17-21` configures only active roots.
- **Fix shape:** include `$CODEX_HOME/archived_sessions` and
  `~/.codex/archived_sessions` in the weekly sample roots and allow their date-folder
  layout in the discovery contract, deduplicating overlapping configured roots.
- **Risk if wrong:** an archived format change is missed until a matching active session
  appears, or overlapping roots count the same rollout twice.
- **To close:** add active/archive synthetic discovery fixtures, prove the path contract
  accepts both layouts, and verify overlapping roots contribute each file once.

### Codex recorded questions are preserved but not presented
> **open** · sev: low · urg: low · verified 2026-09-25

- **What:** one sampled `item_completed` record contains a `questions` array with a
  title and options. The app preserves the record as metadata but does not render the
  question as an interactive or historical transcript item.
- **Where:** the redacted Codex fixture covers the question shape; the generic event
  parser retains it in `rawJSON` without interpreting it.
- **Fix shape:** decide whether these records are pending user input, a historical
  approval prompt, or another task-control item before choosing a transcript treatment.
- **Risk if wrong:** showing stale options as an actionable prompt could invite a reply
  that the original task can no longer accept.
- **To close:** a current example establishes lifecycle semantics, and the app either
  renders a clearly historical question or safely links to the live task state.

### Antigravity sidecars carry the working directory and a generated title; nothing reads them
> **open** · sev: low · urg: low · verified 2026-10-21

- **What:** Antigravity transcripts carry no cwd, so every Antigravity session has a nil
  working directory and a title cut from the first prompt line. Both brain roots keep
  sidecars that have them, keyed by the conversation id:
  `<root>/conversation_summaries.db` table `conversation_summaries` (`title`, `preview`,
  `step_count`, `workspace_uris` as a JSON array of `file://` URIs, `source`
  `CORTEX_TRAJECTORY_SOURCE_CLI` or empty for the desktop app), and
  `<root>/annotations/<id>.pbtxt` (protobuf text, `title:"..."`). Here `<root>` is
  `~/.gemini/antigravity-cli` or `~/.gemini/antigravity`.
- **Measured 2026-10-21:** CLI summaries 58 rows, 41 with `workspace_uris`, 24 with a
  title; 24 of 54 CLI conversations have an annotation title; the desktop 2.25.0 session
  has both a title ("List and Read Scratchpad Files") and an empty `workspace_uris`. The
  desktop summaries DB also lists CLI conversations.
- **Fix shape:** read the annotation title (plain file, one regex) as the preferred
  title; read `workspace_uris[0]` from a copied or read-only summaries DB as the cwd.
- **Why deferred:** the DB is a WAL SQLite file the agent writes live, so it needs the
  same read-only and copy care as the other SQLite readers; the gain is cosmetic.
- **Risk if wrong:** a stale or wrong `workspace_uris` would mis-group sessions by project.
- **To close:** Antigravity sessions show the generated title and a cwd when the
  sidecars carry them, pinned by a fixture test.

### Watch list from the 2026-10-21 desktop-surface check (Cline, OpenCode)
> **open** · sev: low · urg: low · verified 2026-10-21

- **Cline source-reported cost** — assistant `metrics.cost` and manifest
  `metadata.totalCost`/`usage.totalCost` are dollars Cline computed. Measured: 1 of 21
  local sessions non-zero (the paid Desktop 0.0.48 route); free routes write 0.
  `ClineTelemetryReader` sets `costEstimate: nil`, and the price lookup cannot key
  `~anthropic/claude-fable-latest` (a `~` "latest" alias). Promote if paid sessions
  become common: prefer the source cost over an estimate.
- **Cline workspace-less desktop sessions** record `cwd: "/"`, so the repo label reads
  "/". One session; promote if it recurs.
- **Cline `<user_input mode="...">` wrapper** — every CLI and Desktop prompt since
  3.0.62 is wrapped; the transcript shows the tag. Pre-existing, not a 0.0.48 change; the
  CLI fixture carries unwrapped text, so no test sees it.
- **OpenCode one-store weekly sample** — `_opencode_sqlite_latest_session_schema_fingerprint`
  samples only the store holding the newest session. Desktop 1.19.3 still writes v1
  while CLI 2.x writes v2, so each surface is checked only in weeks it was used last,
  and a lone short desktop session can trip `blocked_thin_sample`. Fix shape if it bites:
  union the newest v2-preferred session with the newest v1 session that has no
  `session_v2` row (a live 1.x writer).
- **To close:** promote a line on a second sighting, or delete it as settled.

### Grok session sidecars are neither watched nor read
> **open** · sev: low · urg: low · verified 2026-08-17

- **What:** a Grok session is a directory, and beyond `chat_history.jsonl` +
  `summary.json` it also holds `rewind_points.jsonl`, `events.jsonl`, `updates.jsonl`,
  `prompt_context.json`, `resources_state.json`, `signals.json` and `system_prompt.txt`.
  No fixture covers any of them, the schema fingerprint ignores them, and no Swift reads
  them — so upstream could restructure any one without the weekly scan noticing.
  Surfaced 2026-08-17 from a kept prebump sandbox.
- **Where:** [GrokSessionParser.swift](../AgentSessions/Services/GrokSessionParser.swift)
  and [GrokSessionDiscovery.swift](../AgentSessions/Services/GrokSessionDiscovery.swift)
  read the transcript and `summary.json` only; the weekly `local_schema` glob is
  `*/*/chat_history.jsonl`.
- **Two separate jobs, do not conflate:** (a) *monitoring* — decide which sidecars are
  load-bearing and add them to the fingerprint or to `required_companion_files`, the way
  `summary.json` already is; (b) *product* — `rewind_points.jsonl` is the interesting one,
  since it records the session's rewind history and nothing in the app exposes that.
- **Related, still open from 2026-08-13:** `subagents/<childId>/meta.json` (the only place
  `parent_session_id` / `subagent_type` appear, so the hierarchy feature depends on it)
  and the `compaction/` subtree.
- **To close:** each sidecar is classified as watched, deliberately ignored, or a feature
  candidate — with the ruling written down so this is not re-derived a third time.

### Image extraction for Kimi, Pi, Hermes and Cursor is wired but inert
> **open** · sev: low · urg: low · verified 2026-08-14

- **Where:** the per-source gates in
  [CodexSessionImagePayload.swift](../AgentSessions/Utilities/CodexSessionImagePayload.swift)
  and [ImageBrowserIndexCache.swift](../AgentSessions/Utilities/ImageBrowserIndexCache.swift),
  shipped in `da428bf3`.
- **What:** those four providers were pointed at the generic
  `Base64ImageDataURLScanner` alongside Grok, but nothing confirms they ever emit an
  inline image. Verified 2026-08-14: **zero** occurrences of `data:image/` across every
  local session tree for them — `~/.kimi-code` (26 files), `~/.pi` (5), `~/.hermes`
  (2,973 + 3 SQLite), `~/.cursor` (255 incl. 20 `store.db`) — text and binary alike.
  Independently, they take the conservative `isLikelyImageURLContext` filter, whose regex
  requires an unescaped `"image_url":` immediately before `"data:image`; the real Grok
  payload uses a bare `"url"` key, so even a Grok-shaped URI would be filtered out for
  these four.
- **Why deferred:** additive and harmless while inert, and there is nothing to verify
  against without a real session. If one of them references images by path or https URL
  instead of a data URI, it needs its own reader — the generic scanner will never find it.
- **Note:** the 4.8 changelog says the scanner is *extended* to them, deliberately
  avoiding a promise that images appear. Keep that wording honest if this is revisited.

---

## Session Info, startup and crash diagnostics

### Runway burn does not apply long-context tiers to Claude rows
> **open** · sev: low · urg: low · verified 2026-10-15

- **What:** `ClaudeRunwayTokenActivityParser` builds burst and weekly components without
  `contextInputTokens`, so `CodexRunwayModel` prices Claude components at base rates. Only
  `claude-haiku-5-5` has a long-context tier (5x above 100k prompt tokens), so the Runway
  `$/h` for long-context Haiku 5.5 requests is understated. Session Info and the weekly
  bootstrap scan apply the tier per request.
- **Why deferred:** components sum many requests, so a per-request threshold needs the
  slices split by context band before pricing. Found by the 2026-10-14 review.

### Enabling every provider can fan out into a multi-thousand-session scan and block paging
> **open** · sev: high · urg: high · verified 2026-10-07

- **What:** enabling all 17 providers at once can make the indexer fan out across roughly
  4,500 sessions. During the manual smoke test, the Session list stopped responding while
  paging and the UI automation scroll operation timed out after 120 seconds.
- **Evidence:** manual built-app smoke test on 2026-10-07: the one-provider checks stayed
  usable, while the all-provider configuration reached about 4,540 sessions and became
  unresponsive during paging. The new timing and coalescing counters are recorded by
  [SessionInfoMetrics.swift](../AgentSessions/Support/SessionInfoMetrics.swift), but the
  indexer does not yet expose an equivalent bounded-scan or backpressure result for this
  startup fan-out.
- **Fix shape:** make broad discovery incremental and cancellable, bound concurrent source
  work, keep the visible page responsive, and publish an explicit indexing state while the
  remaining sources are still loading. Add a regression fixture for a large mixed-provider
  library and measure first paint separately from full indexing completion.
- **Current status:** phase 1 now bounds unified provider refreshes to two active sources,
  makes the wait cancellation-aware, and keeps the UI in an explicit indexing state while
  queued sources are waiting. The mixed-provider stress fixture, measured paging baseline,
  and final closure remain open.
- **Additional QA observation:** a later all-provider selection attempt saw the app process
  disappear while the index held roughly 4,548 sessions. No new `.ips` report was produced;
  the unified log recorded a normal `proc_exit` rather than `EXC_CRASH` or `SIGABRT`. Treat
  the termination cause as unconfirmed until the same interaction is reproduced from an
  app-launched build with a process-exit reason captured.
- **Follow-up evidence:** an app-launched Debug build with all 17 providers enabled kept
  PID 33839 alive while the list was indexing, but two consecutive accessibility reads each
  timed out. The same run logged repeated AppKit `NSTableView` reentrant-delegate warnings
  and five missing Cursor `store.db-wal` files. This confirms the large-library UI hang
  independently of the earlier unexplained process exit; the missing WAL reads are a
  concurrent-file condition, not evidence of a crash by themselves.
- **Risk if wrong:** users with several enabled providers can mistake a long scan for a hung
  app and cannot reliably inspect or switch sessions during the scan.
- **To close:** a mixed-provider stress test proves bounded concurrency, cancellation, and
  responsive paging; the manual run records first-row and settled-index timings without a
  UI automation timeout.

### Detailed telemetry can remain in Loading while quick info is already available
> **open** · sev: med · urg: med · verified 2026-10-07

- **What:** the provider-neutral quick facts now paint independently, but a detailed scan can
  remain in `Loading` for a long-lived or large transcript. Codex stayed in that state during
  the manual check even though its current model was already visible.
- **Evidence:** manual built-app smoke test on 2026-10-07: Codex showed current model
  metadata while detailed telemetry remained `Loading` during the observation window. The
  split is implemented in [SessionTelemetryEngine.swift](../AgentSessions/Telemetry/SessionTelemetryEngine.swift)
  and [SessionInfoQuickFacts.swift](../AgentSessions/Telemetry/SessionInfoQuickFacts.swift).
- **Fix shape:** enforce a visible timeout/cancellation outcome, surface scan progress or a
  precise unavailable reason, and retain the quick facts without presenting an indefinite
  spinner. Add a cold-start Codex fixture that exercises the same path.
- **Current status:** phase 2 now bounds detailed telemetry with a five-second,
  cancellation-aware timeout. The panel keeps quick facts, reports a distinct timeout
  reason, and offers Refresh; a cold-start fixture and real-use baseline remain open.
- **Why deferred:** the first implementation established the immediate-vs-detailed split and
  in-flight coalescing; the remaining work is provider-specific latency measurement and
  cold-start coverage.
- **Risk if wrong:** users cannot distinguish a slow scan from unsupported telemetry or a
  broken provider reader.
- **To close:** the detailed panel reaches success, unsupported, cancelled, or failed within
  a bounded policy and tests cover cancellation during the first scan.

### Provider metadata can contain prompt text or raw storage labels
> **open** · sev: med · urg: med · verified 2026-10-07

- **What:** manual checks found user-facing metadata that is not a clean model or title:
  Antigravity's model value included appended prompt instructions; Hermes and Copilot titles
  exposed raw prompt/system text; Cursor displayed a timestamp-only/raw markup title.
- **Evidence:** manual built-app smoke test on 2026-10-07 across the enabled providers;
  the affected values were visible in the Session Info/session list surfaces. The relevant
  source adapters are [AntigravitySourceDescriptor.swift](../AgentSessions/Model/AntigravitySourceDescriptor.swift),
  [HermesSourceDescriptor.swift](../AgentSessions/Hermes/HermesSourceDescriptor.swift),
  [CopilotSessionParser.swift](../AgentSessions/Services/CopilotSessionParser.swift), and
  [CursorChatMetaReader.swift](../AgentSessions/Cursor/CursorChatMetaReader.swift).
- **Fix shape:** validate model fields against the provider's model grammar, strip known
  prompt-wrapper/instruction suffixes, and use a deterministic title fallback that prefers a
  clean user prompt over raw serialized metadata. Preserve the raw value only for diagnostics.
- **Current status:** phase 3 adds a provider-neutral presentation sanitizer. Prompt/XML
  wrappers and Cursor timestamp-only titles are rejected, Antigravity-style model suffixes
  keep only a clean first line, and unsafe values are marked ambiguous without changing raw
  session storage.
- **Why deferred:** the values are provider-format-specific and need fixtures before a shared
  sanitizer can be made safely without truncating legitimate model names or titles. The
  remaining work is broader fixture coverage for newly observed provider formats.
- **Risk if wrong:** the app can display instructions as if they were configuration, or expose
  internal prompt text in a title.
- **To close:** redacted fixtures reproduce each shape, sanitization is source-scoped, and
  the UI never shows prompt-wrapper text as a model or default title.

### Startup indexing can show an empty intermediate state before a provider settles
> **open** · sev: low · urg: med · verified 2026-10-07

- **What:** Grok briefly showed zero sessions while its source was still indexing, then
  populated after roughly ten seconds. This is an ambiguous state rather than a confirmed
  empty library.
- **Evidence:** manual built-app smoke test on 2026-10-07: the provider initially rendered
  an empty result while the indexer reported work, then settled to approximately ten sessions.
- **Fix shape:** show the provider's indexing state and prior/partial count explicitly, and
  reserve the empty state for a completed scan with zero results.
- **Why deferred:** the current indexer has source-level progress but the list's empty-state
  copy does not consistently consume it for every provider.
- **Current status:** phase 4 now consumes unified launch/indexing state and distinguishes
  indexing, transient refresh, failure, active filters, and a completed zero-session result.
  Per-provider cold-start coverage and the all-provider paging baseline remain open.
- **Risk if wrong:** users may conclude that a provider has no history or that enabling it
  failed.
- **To close:** cold-start tests distinguish indexing, cancelled, unavailable, and completed
  empty states for every source.

### Session Info performance counters have only a controlled one-run baseline
> **partial** · sev: med · urg: med · verified 2026-10-07

- **What:** the quick-info/detailed-telemetry split now needs real-use measurements across
  provider-isolated and mixed-provider launches. Without them, the UI can be visibly fast
  while the detailed scan still consumes substantial time and bytes.
- **Evidence:** launching the manual build with `AS_SESSION_INFO_METRICS=1` emitted a final
  all-provider snapshot with model-first-paint averaging 58.6 ms across 2 paints, one
  5,396.9 ms telemetry scan, 5,570,560 bytes scanned, 0 cache hits, 0 in-flight joins,
  0 duplicate parses, and 2 transcript/telemetry overlaps. The snapshot sink is
  [SessionInfoMetrics.swift](../AgentSessions/Support/SessionInfoMetrics.swift); the values
  are process-local and opt-in.
- **Follow-up evidence:** three killed-and-relaunched provider-isolated runs produced these
  small-sample nearest-rank p50/p95 results (so p95 is the maximum of three observations):

  | Source | Model-first-paint p50 / p95 | Telemetry p50 / p95 | Bytes scanned per run | Overlap |
  | --- | ---: | ---: | ---: | ---: |
  | Codex | 95.2 / 116.5 ms | 5,211.7 / 5,328.8 ms | 22,085,632–24,117,248 | 1 each |
  | OpenCode | 12.0 / 12.0 ms | 26.3 / 28.5 ms | 1,633,068 | 0 |
  | Claude | 13.0 / 22.4 ms | 1,099.0 / 1,106.1 ms | 17,732,831 | 1 each |

  All nine runs recorded zero cache hits, in-flight joins, and duplicate parses. These are
  diagnostic baselines, not a statistically stable release benchmark.
- **Current status:** phase 5 makes the requested counters observable without adding normal
  user-facing log noise, and the manual smoke pass captured a reproducible starting point.
  The first repeated source-isolated distribution is now captured; repeat-run cache/coalescing
  behavior and a paging responsiveness measure remain open.
- **Risk if wrong:** a single fast first paint can hide an expensive telemetry scan or
  transcript/telemetry overlap that still makes large libraries feel slow.
- **To close:** collect repeated cold/warm samples for the most-used providers, publish
  p50/p95 model-first-paint and telemetry duration, and show nonzero cache/coalescing
  behavior on a repeat selection without stale data.

### Crash diagnostics surfaced XCTest test-host aborts as end-user crashes
> **partial** · sev: med · urg: low · verified 2026-10-15
- **Update 2026-10-15:** fixed in code. `Later` persists dismissed IDs (`testLaterSuppressesTheSameCrashOnNextLaunchWhileRetainingTheReport`); XCTest-injected reports are ignored (`testDetectOnLaunchIgnoresXCTestInjectedIPSReport`); the Droid reader stats the open descriptor (`SessionFileStat.precise(fromFileDescriptor:)`, `testDroidPropagatesDescriptorReadErrorsAsUnavailable`). Left: the manual restart check and one green full-suite run. Close after those.

- **What:** the app repeatedly showed a crash report after restart because choosing `Later`
  left the queued report eligible for detection on every launch. The queued reports were not
  equivalent product crashes: one was an XCTest expectation assertion, and another was a
  Foundation `FileHandle` exception raised while `DroidTelemetryReader` was scanning.
- **Evidence:**
  `~/Library/Logs/DiagnosticReports/AgentSessions-2026-10-06-210056.ips` contains
  `libXCTestBundleInject`, `_XCTTerminateHandler`, and
  `XCTestExpectation fulfill`; `AgentSessions-2026-10-07-025119.ips` contains
  `NSConcreteFileHandle readDataUpToLength:error:`,
  `SessionFileStat.precise(from:)`, `DroidTelemetryReader.loadTelemetry`, and
  `SessionTelemetryEngine.compute`. The startup prompt is in
  [AgentSessionsApp.swift](../AgentSessions/AgentSessionsApp.swift), report filtering is in
  [CrashReportDetector.swift](../AgentSessions/Support/CrashReporting/CrashReportDetector.swift),
  and the file-stat helper is in [Session.swift](../AgentSessions/Model/Session.swift).
- **Fix applied:** `Later` now persists a dismissed report ID without deleting the report;
  XCTest-injected DiagnosticReports are ignored; telemetry readers capture the POSIX file
  descriptor before reading and use `fstat` for the post-read freshness check. Regression
  coverage was added to [CrashReportingServiceTests.swift](../AgentSessionsTests/CrashReportingServiceTests.swift).
- **Why it escaped / why it was not fixed earlier:** these were two separate paths found on
  different launches. The restart loop was a prompt-state bug, not the crash root cause;
  the abort was only reproducible when a telemetry read failed inside `FileHandle`, and the
  existing tests did not force that failed-read path. The detector also matched the app
  bundle inside XCTest, so a test-host abort was mistaken for a product crash. With no
  regression covering those combinations, the normal build/test path stayed green while
  the diagnostic prompt kept resurfacing.
- **Risk if wrong:** a normal restart can repeatedly interrupt the user with a stale prompt,
  while a malformed or concurrently changing transcript can abort the host process instead
  of being reported as unavailable.
- **To close:** the stable test suite is green, a fresh manual restart produces no repeated
  prompt for the known test-host reports, and a changing/failed telemetry file returns an
  unavailable result without aborting the app.

---

## Transcript UI

### Release scroll-performance preflight follow-ups
> **partial** · sev: med · urg: high · verified 2026-11-20

- **What:** the final Sol 6.2 High review found no remaining P0/P1 after the Codex tail-first ownership fix, but four lower-priority concurrency/performance gaps remain. A superseded provider worker can pass its lease check and later kick search or consume focused-reload intent after an `await`; focused monitoring records a file signature before hydration is accepted; search FileRefs resolve artifacts and stat every row on the main actor; and OpenCode SQLite can begin full hydration when scrolling resumes after its cheap revision probe.
- **Where:** provider completion and idle cleanup are in `AgentSessions/Services/UnifiedSessionIndexer.swift:2070-2093` and `:2221-2279`; focused signature acknowledgement is at `:2644-2692`; main-actor FileRef construction and filesystem reads are at `:2336-2352` and `:2577-2618`; the missing second OpenCode scroll checkpoint is at `AgentSessions/Services/OpenCodeSessionIndexer.swift:362-411`. The Codex publication path also emits Swift 6 async-lock warnings at `AgentSessions/Services/SessionIndexer.swift:751-787`.
- **Fix shape:** make lease validation and its side effects one main-actor transaction; retain a revision-specific focused reload until accepted or superseded; snapshot sessions/authority on main and construct FileRefs off-main; add a second quiet check before OpenCode SQLite hydration; replace async-context `NSCondition` calls with a scoped lock helper.
- **Why deferred:** the owner set P0/P1 as the closure threshold for this pass. These P2/P3 items need their own race fixtures and a Release replay rather than another unbounded review/fix cycle.
- **Risk if wrong:** a rare refresh interleaving can start redundant search work, consume a newer manual intent, or leave a focused transcript stale until another change. Main-thread stats and OpenCode hydration can still add CPU during a gesture.
- **To close:** implement the four fixes, run the focused concurrency suite and full preflight suite, then repeat the 100-gesture Release Time Profiler replay. Recheck the previously measured 338.57 ms SwiftUI/AppKit layout stall with Hangs and record peak/p95 CPU, total/main-thread CPU, samples at or above 160%, and stalls over 250 ms before merging.

### Session window becomes unresponsive during live syntax review
> **open** · sev: high · urg: low · verified 2026-11-11

- **Implementation (2026-11-11):** Shared off-main presentation bundles now own groups, filtered counts and timing; content revisions invalidate same-size changes and image mapping. Code and synthetic validation are recorded in [the implementation ledger](reviews/2026-11-10-search-responsiveness-implementation.md). The owner explicitly deferred live profiling; the 8,000-message cause and production improvement remain unproven.
- **What:** the owner observed beachballs and inability to scroll the November 7 Session transcript in the fresh Debug build. PID 47916 reached 186.6% CPU, a 1.4 GB physical footprint, and a 2.2 GB peak while system CPU idle exceeded 50%.
- **Owner follow-up:** the deployed release scrolls normally on the November 7 session, but opens the approximately 8,000-message session `01a0e10e-4ff2-7f80-9a41-65eb91364db4` slowly. The owner explicitly deferred this work to another session on November 10.
- **Where:** [live review and profile evidence](reviews/2026-11-10-syntax-highlighting-live-review.md). The sampled main thread includes SwiftUI toolbar/layout and `UnifiedTranscriptView.roleOccurrenceCount` at `TranscriptPlainView.swift:1423`. Background discovery and search ingestion were active. The cause is unresolved.
- **Why deferred:** owner request. Profiles and a standalone Release build are saved; the slow large-session opening interval still needs to be captured.
- **Risk if wrong:** attributing the lag to one sampled stack could leave the actual trigger active.
- **To close:** reproduce the same session and scroll/Find/fold interactions, identify the dominant work with repeated samples, fix the cause, and complete the live review in both appearances.

### Claude cloud Keychain read can block the main thread
> **open** · sev: high · urg: low · verified 2026-11-11

- **Implementation (2026-11-11):** The credential service now owns physical Security work on a serial background queue; epoch/lease checks cover clients, usage persistence and UI delivery. Deterministic delayed-read and stale-owner tests are recorded in [the implementation ledger](reviews/2026-11-10-search-responsiveness-implementation.md). Real delayed-Keychain launch acceptance remains deferred.
- **What:** the new standalone Release app stalled before window inspection. All 525 main-thread samples were blocked inside `SecItemCopyMatching` through the synchronous session-key provider. The wait later cleared. A concurrent usage refresh was also reading the Keychain.
- **Where:** `AgentSessions/ClaudeCloud/ClaudeCloudSessionCatalog.swift:122` invokes the provider on the main actor. `AgentSessions/ClaudeStatus/ClaudeOAuth/ClaudeManualWebCookie.swift:114` calls the synchronous Security API. Profile is `/private/tmp/as-live-current-release-launch.sample.txt`.
- **Fix shape:** move credential retrieval off the main actor, then apply catalog state on its actor. Recheck the enabled state after the asynchronous read.
- **Why deferred:** the owner requested that responsiveness fixes move to another session.
- **Risk if wrong:** moving catalog mutation across actors could introduce races or publish cloud rows after the feature is disabled.
- **To close:** a delayed credential read permits main-thread UI work, disabling during that wait prevents a fetch, and the real app opens while the credential provider is delayed.

### Known session ID cannot locate its session in list search
> **open** · sev: med · urg: low · verified 2026-11-11

- **Implementation (2026-11-11):** The normal search entry point now matches source-qualified own IDs and known provider ID hints before content-query parsing. Synthetic collision/identity coverage is recorded in [the implementation ledger](reviews/2026-11-10-search-responsiveness-implementation.md); the owner-visible live query remains deferred.
- **What:** list search for `01a1b92f-e29b-7b82-964d-86140e9652fa` returned zero matches. Prompt-text search located the same session as “Review transcript readability plan”.
- **Where:** `AgentSessions/Services/FilterEngine.swift:663` searches title and repository metadata without an explicit session-ID match. [Live evidence](reviews/2026-11-10-syntax-highlighting-live-review.md).
- **Fix shape:** add an explicit session-ID lookup through the normal list-search entry point.
- **Why deferred:** recorded during syntax review; the current focus is the unresponsive Session window.
- **Risk if wrong:** adding identity matching only in the metadata fallback could leave an earlier indexed-candidate filter excluding the session.
- **To close:** paste a complete known ID into list search and open the correct session.

### Tool-output list search loses content and overstates deep-scan coverage
> **open** · sev: med · urg: low · verified 2026-11-11

- **Implementation (2026-11-11):** Return now verifies all eligible rows through bounded semantic scanners, including sampled hits; UI reports incomplete and unresolved coverage. Ordinary/Tool I/O formats are 6/2 and migration obligations bypass cooldowns. Provider and large-field fixtures are recorded in [the implementation ledger](reviews/2026-11-10-search-responsiveness-implementation.md); private-corpus profiling remains deferred.
- **What:** the [tool-output search diagnosis](reviews/2026-11-10-tool-output-search.md) reproduces Claude output placeholders replacing source text in the index, sampled output recall gaps, and Return skipping indexed sessions under the default deep-scan setting. In-session Find can locate text that list search misses.
- **Where:** `ToolTextBlockNormalizer.swift:212`, `SessionSearchTextBuilder.swift:273`, `SearchCoordinator.swift:947`, and the linked report's concrete database probes.
- **Why deferred:** diagnosis is saved; a search-specific implementation and index migration need their own scoped change.
- **Risk if wrong:** widening indexing or deep scanning without bounds could add large storage and CPU costs.
- **To close:** correct the omitted-output fallback, align Return behavior and help with actual coverage, and verify exact output-only queries across the recorded source and size cases.

### Switching to Text or JSON view beachballs
> **open** · sev: low · urg: low · verified 2026-11-09

- **What:** switching the Session view to Text or JSON is very slow and shows the spinning cursor (owner QA, 2026-11-09, build 8c53f7bf). Blocks view is fine.
- **Why low:** owner: almost nobody uses Text or JSON; Blocks is the default.
- **To close:** profile the switch on a large session (PerfBench + `sample`), move the full-transcript build off the main thread.

### Mixed Codex messages: known edge cases after the 2026-11-09 review loop
> **open** · sev: low · urg: low · verified 2026-11-09

- **What:** a Codex user message can mix injected items (environment, AGENTS.md) with typed ones (`content_item_kinds`). User-facing paths now read the typed items (`SessionEvent.typedText`); raw text stays for search and cwd. Four Codex review rounds left these cases, all built by hand, none seen in real logs:
  - Items that are all labeled `user.text`: a whole `<environment_context>` item is dropped as context, so a typed literal example of that block is dropped too; two such items with no prompt stay a user message.
  - A whole environment block inside an aligned mixed message (other kinds + `user.text`) is shown as typed.
  - A typed quote of an environment block with `<cwd>`, placed before the real one, wins `cwd` detection (`Session.codexCwd(in:)`).
  - An unresolved mixed message containing `<turn_aborted>` still produces a meta notice.
  - Search indexes typed and raw text from one budget; many long mixed messages can push a later prompt out of the Instant sample.
  - Extending the message-group index copies the cached dictionaries (copy-on-write) on the main actor; not measured.
  - First-prompt jump misses a prompt whose image marker coalescing rewrote.
  - Stored index rows keep old titles and search text until their file changes (no forced reindex).
- **Why deferred:** each fix moved a heuristic and the next round found the opposite case; log labels cannot tell these shapes apart.
- **To close:** find a real log with one of these shapes, then fix that shape with a fixture.

### Transcript polish: code and diff highlighting, better layout
> **open** · sev: low · urg: low · verified 2026-11-08

- **What:** after 6.4 (tool view) and 55aec3c4 (message origin), transcripts are readable but plain. Code snippets and diffs in tool rows have no color, and the overall layout can improve. Owner: "we still can better", not urgent.
- **Where:** tool row bodies in `AgentSessions/ToolRendering/` (no diff or code coloring today); the only coloring is JSON in `AgentSessions/Views/TranscriptPlainView.swift` (`jsonSyntaxHighlightRanges`, `applySyntaxColors`).
- **Before any spec, answer two questions (owner, 2026-11-08):**
  1. **Prior art.** How do the Codex, Claude and OpenCode desktop apps show a session? What UI, UX and formatting can we borrow: diff view, code blocks, tool rows, message layout, collapse rules? Capture screenshots of the same kinds of turns in each app.
  2. **User need.** What do Agent Sessions users actually need from a transcript, and why? AS is a history browser, not a live chat, so what users do there (search, review, resume, copy) decides what earns the effort.
- **Research done 2026-11-08:** both questions answered in `docs/superpowers/specs/2026-11-08-transcript-polish-research.md`. No user asked for highlighting or layout; every peer colors diffs and code. Proposal ranked a per-turn "Worked for …" fold first, then diff coloring.
- **Layout part done 2026-11-09:** owner rejected the "Worked for …" line (bloat) and chose hiding tool work behind the Tools chip, default off (spec `docs/superpowers/specs/2026-11-08-transcript-hide-tool-work-design.md`). Remaining: code and diff coloring in tool rows.
- **Why deferred:** not urgent; the readability work just shipped and needs time in use.
- **Risk if wrong:** a spec written before these two answers would copy chat-app styling that does not fit a history browser, or polish rows that users seldom open.
- **To close:** both answers written up, then a spec, then the work.

### Session info does not expose known models for most agents
> **partial** · sev: low · urg: low · verified 2026-10-15
- **Update 2026-10-15:** the premise is stale. All 17 sources have telemetry and every descriptor declares `configuration` supported or partial (`testQuickFactsCoverEveryRegisteredSource`). Line citations below have drifted. Residue: per-provider model-history gaps marked `.partial` (Devin, Fx, Antigravity, Claude).
- **Review 2026-10-07:** provider-neutral quick facts now use loaded `Session` metadata for all registered sources, while detailed telemetry remains source-specific. Keep partial for the remaining raw-metadata, latency, and unsupported-history gaps recorded above.
- **Evidence:** [SessionInfoQuickFacts.swift](../AgentSessions/Telemetry/SessionInfoQuickFacts.swift), [SessionTelemetryEngine.swift](../AgentSessions/Telemetry/SessionTelemetryEngine.swift), and [SessionSourceRegistry.swift](../AgentSessions/Model/SessionSourceRegistry.swift).

- **What:** Session info currently shows model facts and model-change history only
  when the source produces `SessionTelemetry`. OpenCode and most other agents fall
  through to “No supported telemetry,” even when the session/indexer already knows
  a model. This blocks the requested minimum (starting/known model) and the ideal
  model-history timeline for non-Codex/Claude/Pi/Copilot agents.
- **Where:** [TranscriptTelemetryView.swift:488-513](../AgentSessions/Views/TranscriptTelemetryView.swift:488)
  renders no sidebar facts when telemetry is nil; the model row reads only
  `telemetry.currentConfiguration` at [TranscriptTelemetryView.swift:596-611](../AgentSessions/Views/TranscriptTelemetryView.swift:596).
  The history timeline is already modeled from an initial configuration plus
  configuration changes at [TranscriptTelemetryView.swift:380-412](../AgentSessions/Views/TranscriptTelemetryView.swift:380).
  The engine currently dispatches only Codex, Claude, Pi, and Copilot
  ([SessionTelemetryEngine.swift:86-92](../AgentSessions/Telemetry/SessionTelemetryEngine.swift:86),
  [SessionTelemetryEngine.swift:181-205](../AgentSessions/Telemetry/SessionTelemetryEngine.swift:181));
  OpenCode is explicitly `.allUnavailable` in its descriptor
  ([OpenCodeSourceDescriptor.swift:7-14](../AgentSessions/OpenCode/OpenCodeSourceDescriptor.swift:7),
  while its reader already stores a model on `Session` at
  [OpenCodeSqliteReader.swift:121-129](../AgentSessions/OpenCode/OpenCodeSqliteReader.swift:121)).
- **Evidence boundary:** a scalar `Session.model` is not automatically a starting
  model. The existing OpenCode audit found the session-table model blob populated
  on only 20/76 rows, while per-message `modelID` is the reliable source
  ([docs/backlog.md:257-263](../docs/backlog.md:257)). Each displayed value needs
  provenance such as session metadata, first observed record, or provider change
  event; unknown must remain unknown.
- **Fix shape:** phase 1 should add a model-only session-info capability that can
  show a clearly labeled known/current model for every source with trustworthy
  scalar evidence, without requiring token/cost telemetry. Phase 2 should add
  source-specific model/configuration adapters and feed explicit changes into the
  existing history timeline. Sources with no model evidence should still have a
  consistent Session info surface with an honest unavailable reason, rather than
  disappearing behind a generic telemetry failure.
- **Why deferred:** the immediate model/configuration phase is implemented. The remaining
  work is source-specific history, metadata sanitization, and bounded detailed-scan UX.
- **Risk if wrong:** users cannot tell which model produced an agent session, and
  labeling a last/current model as the starting model would create false historical
  evidence.
- **To close:** every supported agent has a Session info result; fixtures and tests
  distinguish starting/first-observed/current values from model changes, OpenCode's
  SQLite and message records are covered, and agents with no trustworthy model
  evidence say so explicitly without invented history.

### Copilot split assistant messages cannot be coalesced by their logical message ID
> **open** · sev: low · urg: low · verified 2026-09-09

- **What:** Copilot assistant records carry `data.messageId`, `chunkIndex`, and
  `chunkCount`, but the parser assigns `SessionEvent.messageID` from the JSONL envelope's
  per-line `id`. If Copilot starts emitting more than one chunk for a logical message,
  each chunk will have a different event identity and render as a separate assistant row.
- **Where:** [CopilotSessionParser.swift:155](../AgentSessions/Services/CopilotSessionParser.swift)
  reads the envelope ID, and
  [SessionTranscriptBuilder.swift:482](../AgentSessions/Services/SessionTranscriptBuilder.swift)
  coalesces assistant blocks only when their message IDs match. The normal Copilot fixture
  preserves the logical `data.messageId` and chunk fields.
- **Why deferred:** every locally observed record is currently a single chunk, so this is
  a latent compatibility risk rather than a transcript known to render incorrectly.
- **Fix shape:** use non-empty `data.messageId` for assistant events, fall back to the
  envelope ID for older records, and mark multi-part records as deltas when their chunk
  metadata demonstrates splitting.
- **To close:** parser and transcript tests cover two records with distinct envelope IDs
  but one logical message ID, plus a legacy record without `data.messageId`.

### Grok backend tool rows discard operation names and inputs
> **open** · sev: low · urg: low · verified 2026-09-08

- **What:** Grok 1.0.13 `backend_tool_call.kind` records can carry `name` and `input`.
  The parser reads only `tool_type` and `action`, so an x-search-style backend operation
  can be anonymous even though its raw event identifies the operation and query.
- **Where:** [GrokSessionParser.swift:297](../AgentSessions/Services/GrokSessionParser.swift)
  builds the tool event without either field. The redacted normal fixture now preserves
  both keys in `Resources/Fixtures/stage0/agents/grok/chat_history.jsonl`.
- **Fix shape:** use `name` as the optional tool label and serialize `input` as the
  fallback tool input when `action` is absent. Preserve the existing behavior for older
  records and never treat either field as required.
- **Why deferred:** current backend actions still retain their structured `action`,
  including the newly observed URL, so this is provenance/detail loss rather than a
  broken transcript.
- **To close:** parser tests cover records with `action`, with only `name`/`input`, and
  with neither, and the transcript shows the optional operation label without changing
  legacy rows.

### Copilot reasoning blocks are not visible
> **open** · sev: med · urg: low · verified 2026-09-29

- **What:** Copilot 1.0.82 added `assistant.message.data.reasoningBlocks` with legacy
  `{type: "thinking", thinking, signature}` blocks. Copilot 1.0.89 also writes Responses
  blocks with `content`, `summary`, `encrypted_content`, and `id`; one observed summary
  contains a `summary_text` item. Nothing in `AgentSessions/` reads either form, so the
  transcript drops source-provided reasoning that Claude can present.
- **Where:** `reasoningBlocks` appears nowhere in `AgentSessions/`. It arrives on the
  `assistant.message` record that the Copilot path already parses for `data.content`, so
  this is an additional read on a record already being decoded, not a new discovery path.
- **Fix shape:** decode `blocks[]` where `type == "thinking"` and render it the way Claude
  thinking blocks are rendered today — collapsed by default, same styling — rather than
  inventing a Copilot-specific presentation. `provider` names which backend produced the
  reasoning and is worth showing on the block header when it is not the session's main
  model.
- **Risk if wrong:** `signature`, `encrypted_content`, and the provider block ID are
  opaque metadata, not text, and must never be rendered. Reasoning content is also the most sensitive part of a
  transcript to surface by accident, so it should follow whatever collapse/redaction
  default the Claude thinking path already uses, not a looser one.
- **Why deferred / measure first:** the 2026-09-29 sweep found **8 records across 4 of 16
  local Copilot sessions**: six legacy thinking blocks and two Responses blocks. That remains thin evidence for a
  render path. Count again on a machine that uses Copilot heavily before building it —
  the `budget_usd` lesson.
- **To close:** a Copilot session carrying either reasoning-block form shows its text or
  summary with the same affordance as a Claude session; signatures, ciphertext, and IDs
  never reach the view; a session
  without the field is unchanged. Fixture covers a `thinking` block and an assistant
  record with a Responses summary and an assistant record with no `reasoningBlocks` at all.

### Copilot 1.0.89 model and effort can exist only on the user message
> **open** · sev: med · urg: low · verified 2026-10-01
- **Review 2026-10-01:** The Copilot parser and telemetry accumulator still read explicit session.model_change records; neither consumes user.message.data.responsesReasoning. Recommendation: keep open and use that record only as an initial/current fallback, preserving explicit model changes as authoritative transitions.
- **Evidence:** AgentSessions/Services/CopilotSessionParser.swift:54,142,307; AgentSessions/Telemetry/CopilotTelemetryAccumulator.swift:46; `rg -nF responsesReasoning AgentSessions/` returns no matches.

- **What:** a fresh 1.0.89 session emitted no `session.model_change`. Its effective
  `model`, `effort`, and `initialEffort` were instead recorded under
  `user.message.data.responsesReasoning`. The parser and telemetry accumulator only read
  model configuration from `session.model_change`, so Session Info can omit the model and
  reasoning effort even though the transcript records both.
- **Where:** [CopilotSessionParser.swift](../AgentSessions/Services/CopilotSessionParser.swift)
  and [CopilotTelemetryAccumulator.swift](../AgentSessions/Telemetry/CopilotTelemetryAccumulator.swift)
  handle `session.model_change`; the sanitized normal fixture now covers the 1.0.89 user
  message shape.
- **Fix shape:** use `responsesReasoning.model` and effective `effort` as initial/current
  fallbacks when no explicit model-change record exists. Keep `session.model_change` as
  the authoritative transition source and pin the relationship between `initialEffort`
  and `effort` before presenting a change.
- **To close:** parser and telemetry tests cover a session with only
  `responsesReasoning`, a later explicit model change, and a legacy session with neither.

### Codex `content_item_kinds` states what the app currently guesses by string-matching
> **open** · sev: low · urg: low · verified 2026-08-30

- **What:** Codex now stamps `internal_chat_message_metadata_passthrough.content_item_kinds`
  — an array naming what a synthetic message actually contains — on
  `response_item.payload:message` and on each `compacted.payload.replacement_history`
  entry. **Measured 2026-08-30** across 1188 rollouts: 923 `message` records carry it, in
  29 files. Observed kinds include `agents_md.instructions` (34), `host_skills.instructions`
  (45), `environments.environment_context` (39), `collaboration_mode.instructions` (30),
  `permissions.instructions` (29), `multi_agent.mode_instructions` (29), plus `user.text`
  (149) and `unknown` (619) for ordinary turns. The app classifies these same blobs today
  by matching English strings.
- **Where:** `content_item_kinds` and `internal_chat_message_metadata_passthrough` appear
  nowhere in `AgentSessions/`. `role: "developer"` is absent from the role switch at
  [SessionEvent.swift:52-59](../AgentSessions/Model/SessionEvent.swift:52) so it reaches
  `return .meta` at [:61](../AgentSessions/Model/SessionEvent.swift:61) — the right answer
  by accident. `role: "user"` maps to `.user` at
  [:54](../AgentSessions/Model/SessionEvent.swift:54), and the only thing reclassifying a
  synthetic user blob is a literal sniff for `<environment_context>` at
  [SessionIndexer.swift:2504](../AgentSessions/Services/SessionIndexer.swift:2504). Title
  derivation runs a second, larger sniff —
  [`Session.looksLikeAgentsPreamble`](../AgentSessions/Model/Session.swift:610), ~15
  hardcoded anchors, called from six sites — while
  [`Session.listTitle`](../AgentSessions/Model/Session.swift:460) documents that it
  deliberately skips those heuristics.
- **Honest impact today: small.** Of the 34 `role: "user"` records carrying an
  `*.instructions` kind, **6** escape the `<environment_context>` sniff (2.7K–32K chars).
  Those 6 begin `# AGENTS.md instructions` / `<INSTRUCTIONS>`, which
  `looksLikeAgentsPreamble` *does* anchor on — so the second heuristic almost certainly
  catches them and little is visibly broken right now.
- **Fix shape:** the value is not fixing 6 titles, it is replacing ~15 hardcoded English
  anchors with a field upstream now states outright — before those anchors silently stop
  matching. Read `content_item_kinds`, use it to reclassify an instruction-bearing message
  to `.meta` regardless of `role`, and demote `looksLikeAgentsPreamble` to a pre-0.151
  fallback. Optionally give the collapsed meta block a real heading from its kinds instead
  of a dim JSON wall.
- **Risk if wrong:** the field is new, so every older session lacks it — it must
  *strengthen* the heuristics, never replace them, or older sessions lose preamble
  suppression entirely. Reclassifying too aggressively is the worse failure: `user.text`
  and `unknown` are the majority (768 of 923) and a message mixing `user.text` with an
  instruction kind contains real user words, so demoting it to `.meta` hides a prompt
  behind a toggle. Leave mixed messages on the `.user` path.
- **Not the noise call:** the watch list parks
  `internal_chat_message_metadata_passthrough.create_time` as deliberately-not-filed noise.
  This is different in kind — `create_time` duplicates a timestamp the app already has,
  whereas `content_item_kinds` is the only machine-readable signal for a classification the
  app currently performs with string matches that upstream can invalidate without notice.
- **To close:** a Codex session whose head carries `generic.developer_instructions` shows a
  labeled collapsed block; a `["user.text"]` message stays a user turn; a session predating
  the field still suppresses its preamble via the existing heuristics.

### Codex `memory_citation` names the prior sessions a turn cited
> **open** · sev: low · urg: low · verified 2026-08-21

- **What:** Codex 0.149's `item_completed` items can carry `memory_citation`, holding
  `entries` (`path`, `lineStart`, `lineEnd`, and a human `note`) and `rolloutIds` — the
  ids of the *other rollout sessions* this turn drew on. That is a session-to-session
  edge, and a session browser is the one surface positioned to render it; nothing else
  has both sessions on hand.
- **Where:** found 2026-08-21 in the weekly sweep. `memory_citation` and `rolloutIds`
  appear nowhere in `AgentSessions/`; the events arrive on the `event_msg` path and fall
  to `.meta`, so both survive in `rawJSON` unread.
- **Fix shape:** resolve `rolloutIds` against the session index and offer them as links
  from the citing turn — the index already keys sessions by id.
- **Why deferred:** only observed on 0.149+, so the corpus is one session deep. Confirm
  it appears in ordinary use before building navigation on it.
- **Risk if wrong:** an id that resolves to an unindexed or deleted rollout must degrade
  to plain text; a dead-end link is worse than no link.
- **To close:** a Codex turn that cited prior sessions offers navigation to them, and a
  fixture covers a citation whose `rolloutIds` are absent from the index.

### Codex `item_completed` describes shell calls the transcript still renders raw
> **open** · sev: low · urg: low · verified 2026-08-21

- **What:** Codex 0.149 added an `item_completed` event family — 264 records in the first
  local session that had it — whose items carry `parsed_cmd`, a structured read of the
  command (`{type: read, name: "SKILL.md", path: …}`), plus a per-call `duration`
  (`secs`/`nanos`). Tool rows show the raw command string and derive timing from
  timestamps.
- **Where:** `parsed_cmd`, `duration` and `item_completed` appear nowhere in
  `AgentSessions/`. The canonical stream is unaffected — `response_item.custom_tool_call`
  is still emitted (135 in the same session) and still maps to `.tool_call` at
  [SessionEvent.swift:32](../AgentSessions/Model/SessionEvent.swift:32) — so this is
  additive detail, not a parse break.
- **Fix shape:** label a tool row from `parsed_cmd.type` + `name` ("Read SKILL.md") with
  the raw command still reachable; feed `duration` to
  [TranscriptTurnTiming.swift](../AgentSessions/Services/TranscriptTurnTiming.swift).
  That is the same source-reported-vs-derived question as the Kimi `turn.ended` entry
  under *Kimi Code* — decide it once for both.
- **Risk if wrong:** `item_completed` is 0.149-only, so every older Codex session lacks
  it. The label must enhance the raw command, never replace it and leave older rows bare.
- **To close:** Codex tool rows show a parsed label where one exists and fall back
  cleanly where it does not.

The 2026-09-25 sweep also found `item_completed.item.delivery` and recorded questions;
the latter is tracked separately above until its lifecycle semantics are known.

### Codex completed tool outputs contain nested execution details
> **open** · sev: low · urg: low · verified 2026-09-25

- **What:** five sampled `function_call_output` records contain an `executed_tool_calls`
  array and a `tool_calls_complete` flag. Those nested executions may describe work that
  is not represented by the outer tool-result event.
- **Where:** the keys are covered in the redacted Codex fixture. The parser keeps the
  complete event as raw metadata; it does not create transcript rows from the nested
  calls.
- **Fix shape:** compare nested calls with the visible outer call/result pair and expose
  only activity that is otherwise missing. Keep tool-defined `arguments` opaque and
  preserve the completeness flag.
- **Risk if wrong:** rendering both the nested and outer calls could duplicate activity
  or expose tool input that the transcript intentionally omits.
- **To close:** a real nested execution is mapped to its outer call, and tests prove
  there are no duplicate rows and no argument leakage.

### Claude generated-turn provenance is preserved but ignored
> **open** · sev: low · urg: low · verified 2026-09-25

- **What:** five sampled user records include `turnOrigin`, which matched `promptSource`
  in this sample. Claude's local format distinguishes additional generated-turn origins,
  but no non-human origin was present in the inspected records.
- **Where:** the key survives in `rawJSON`; the parser assigns every top-level `user`
  record the user role without consulting provenance.
- **Fix shape:** collect a sanitized count by provenance category and a real non-human
  example before adding explicit provenance to the event model or a transcript badge.
- **Risk if wrong:** silently changing role assignment could hide a real user message or
  present generated content as user-authored.
- **To close:** a non-human example establishes its rendering semantics, and a fixture
  pins both human and generated turns without silently reclassifying either.

### Claude structured API errors are not classified
> **open** · sev: low · urg: low · verified 2026-09-25

- **What:** one sampled assistant record contains `apiError` and `apiErrorCode`, alongside
  a status, an error marker, details, and normal message content. The available shape
  does not prove that field presence means the assistant response failed.
- **Where:** all keys survive in the assistant event's `rawJSON`; role selection currently
  follows the message role and does not inspect API-error metadata.
- **Fix shape:** correlate the structured fields with the existing error marker and
  message content across ordinary and failed requests before changing event kind or UI.
- **Risk if wrong:** treating an incidental or retried API error as a failed assistant
  response could hide valid text or create a false error row.
- **To close:** fixtures cover a confirmed failure and a non-failure/retry case, and the
  parser classifies each without hiding assistant content.

### Claude context-stripping attachments are not visible
> **open** · sev: low · urg: low · verified 2026-09-25

- **What:** one sampled `thinking_stripped` attachment carries a type discriminator and
  a scope. The parser keeps the attachment as raw metadata but does not show that the
  source removed context from the turn history.
- **Where:** the redacted fixture covers the attachment; attachment records without text
  currently resolve to metadata.
- **Fix shape:** determine whether the scope identifies the affected history and whether
  the event can be shown as a compact context-change marker without exposing stripped
  content.
- **Risk if wrong:** a marker that implies a specific amount or category of removed
  reasoning when the source only identifies a scope.
- **To close:** a second real example establishes the scope semantics and a fixture proves
  the marker does not render hidden content.

### Codex and Claude secondary format findings from the 2026-09-25 sweep
> **open** · sev: low · urg: low · verified 2026-09-25

- **Codex:** `replacement_history_metadata` and `client_authored` describe compaction
  provenance; `user_messages` and `verified_answers` were empty; `delivery`,
  `cyber_access_program`, and `disabled_plugin_ids` are preserved without interpretation.
- **Claude:** `message.input_transformations` was empty in every observed record; promote
  only after a non-empty transformation is seen. `advisorModel` duplicates
  `message.model` in the inspected sample. Dynamic `wireIngestContext` and
  `wireToolInputs` maps are intentionally opaque. The `session_context.changed` and
  `reason` pair remains watch-only after one observation; `system.error.noResponse` was
  null, so promote it only after a non-null example. `prompt_snapshot.tools.server` is
  declaration provenance and is classified as noise.
- **To close:** promote only a field with demonstrated user-facing meaning; remove settled
  noise from this watch entry after its classification is recorded in the tracker.

### OpenCode parent sessions are unsearchable for their own subagent reports
> **open** · sev: low · urg: low · verified 2026-08-21

- **What:** an OpenCode `task` tool result carries the subagent's full report (8–12 KB
  each; 7 of them in one Triada session). `SessionSearchTextBuilder.build` caps a
  session's search text at 48 000 chars and walks events in order, so the parent's budget
  is spent on prompts/reasoning/`read` output before the task outputs are reached. A search
  for a phrase from the report hits only the child session, never the parent that
  commissioned it.
- **Where:** [SessionSearchTextBuilder.swift:164](../AgentSessions/Search/SessionSearchTextBuilder.swift)
  (the cap); task outputs are already unwrapped at parse time by
  `OpenCodeSessionParser.unwrapTaskOutput` (2026-08-21).
- **Fix shape:** give `task` results priority inside the budget (emit them first, or
  reserve a slice), or index them into `session_tool_io` for the parent.
- **Note:** search ingest is keyed on file mtime/size with no parser-version stamp, so the
  2026-08-21 unwrap fixes (OpenCode `task`, Qwen `{"output"}`, Hermes `delegate_task`)
  improve search text only for sessions (re)indexed after the change.
- **Why deferred:** recall gap only — the child session is searchable and nests under
  the parent in the list. Decided 2026-08-21 with the task-envelope fix.
- **Not doing:** exempting `task` cards from the 20-line "Show all" fold — one click,
  consistent with every other tool card; not worth four edit sites in
  `TranscriptBlockListView`.
- **To close:** searching a phrase that appears only in a subagent's report matches the
  parent session.

### MCP tool calls render anonymously though Codex now names the connector
> **open** · sev: low · urg: low · verified 2026-09-08

- **What:** Codex `mcp_tool_call_end` events gained `app_name`, `connector_id`,
  `action_name` and `link_id` (found 2026-08-17 sweeping 1209 local sessions). Every MCP
  tool row in the transcript currently shows the raw tool name with no indication of
  which connector ran it, even though the record now says. Codex 0.153.4 also emits the
  parallel `item_completed.item.pluginId`, reinforcing the same candidate rather than
  creating a separate feature request.
- **Where:** the Codex tool-event path in
  [SessionTranscriptBuilder.swift](../AgentSessions/Services/SessionTranscriptBuilder.swift);
  none of the four keys appear anywhere in `AgentSessions/`.
- **Fix shape:** surface `app_name` (or `connector_id` when the friendly name is absent)
  as a label or subtitle on MCP tool rows.
- **Risk if wrong:** the keys are new, so older sessions lack them — the label must be
  optional, never a layout requirement.
- **To close:** an MCP tool row shows its originating connector, and a fixture covers a
  record both with and without the keys.

### Qwen reports its context window size and nothing shows it
> **open** · sev: low · urg: low · verified 2026-08-17

- **What:** Qwen assistant records carry `contextWindowSize`. There is no context-fullness
  indicator anywhere in the app, and this is the only source that states the window
  directly rather than requiring a per-model lookup table.
- **Where:** [QwenSessionParser.swift](../AgentSessions/Services/QwenSessionParser.swift);
  `contextWindowSize` appears nowhere in `AgentSessions/`.
- **Why deferred:** only useful next to a token count, so it naturally follows the Qwen
  usage entry under *Usage Tracking*. Do that one first.
- **To close:** context usage is displayable for at least one source without hardcoding
  per-model window sizes.

### Inline images lost their right-click menu everywhere
> **open** · sev: low · urg: low · verified 2026-08-13

- **Where:** the inline image row in the transcript —
  [InlineImageThumbnailGridView.swift](../AgentSessions/Views/InlineImageThumbnailGridView.swift)
  and its host [TranscriptBlockListView.swift](../AgentSessions/Views/TranscriptBlockListView.swift).
- **What:** inline image thumbnails no longer offer a right-click context menu in any
  provider's transcript. Click-to-open still works and is the preferred primary
  interaction, so this is about the secondary actions the menu carried (copy, reveal,
  open externally), not about changing how a plain click behaves.
- **Why deferred:** reported 2026-08-13 while verifying Grok inline images; explicitly
  deferred by the owner rather than fixed in that pass. Not caused by the Grok inline
  image work, which only widened the per-source gating in
  `SessionInlineImageMapper` / `refreshRichInlineImages` and touched no gesture or menu
  code — so the loss predates it and needs its own bisect.
- **Note:** any fix should keep click-to-open as the primary gesture; the menu is
  additive, not a replacement.

---

## Agent Source Plumbing

### OpenClaw monitoring reads JSONL while OpenClaw 2026.9 writes SQLite
> **open** · sev: med · urg: low · verified 2026-10-11

- **What:** the 2026-10-11 prebump ran OpenClaw 2026.9.8 to a normal stop, and no file
  appeared under `agents/*/sessions/*.jsonl`; the newest transcript there is dated
  2026-08-16. The run wrote `agents/main/agent/openclaw-agent.sqlite` and a Codex rollout
  under `agents/main/agent/codex-home/sessions/`. The driver returned that rollout and
  failed its own contract (`discovery_violation`). The app already reads
  `openclaw-agent.sqlite`; weekly monitoring and the prebump driver do not, so OpenClaw
  sits at `blocked_stale_sample` and SQLite schema drift is unwatched.
- **Where:** `docs/agent-support/agent-watch-config.json` (`agents.openclaw.weekly.local_schema`
  and `prebump.discover_session`, both `jsonl_newest`);
  [OpenClawSessionDiscovery.swift](../AgentSessions/Services/OpenClawSessionDiscovery.swift)
  (the SQLite path the monitor should mirror).
- **Fix shape:** a SQLite-first fingerprint and discovery contract for OpenClaw, with the
  JSONL tree as the legacy fallback — the same split OpenCode and Hermes already use.
- **Why deferred:** found at the end of the 2026-10-11 sweep; it needs a new fingerprint
  function and a baseline, not a config edit.
- **Risk if wrong:** not verified that the app lists the 2026-10-11 session; only that
  the store it reads was written at that time.
- **To close:** weekly fingerprints the SQLite store, the prebump driver passes on a
  current build, and `max_verified_version` moves off 2026.7.1.

### OpenClaw monitoring unions roots that app discovery selects by precedence
> **open** · sev: low · urg: low · verified 2026-10-01
- **Review 2026-10-01:** The watcher still unions OPENCLAW_STATE_DIR, ~/.openclaw, and ~/.clawdbot; app discovery selects one custom/environment/canonical-or-legacy root. Recommendation: keep open and align watcher root selection with app precedence to avoid sampling ignored stores.
- **Evidence:** docs/agent-support/agent-watch-config.json:353-356; AgentSessions/Services/OpenClawSessionDiscovery.swift:18-39.

- **What:** weekly monitoring unions `OPENCLAW_STATE_DIR`, `~/.openclaw`, and
  `~/.clawdbot`, while app discovery selects a custom root first, then the environment
  root, then the first valid canonical or legacy root. When multiple roots contain
  sessions, monitoring may inspect transcripts the app does not discover.
- **Where:** `AgentSessions/Services/OpenClawSessionDiscovery.swift:18-40`;
  `docs/agent-support/agent-watch-config.json:344-367`.
- **Fix shape:** represent the app's root precedence in the monitor and constrain
  discovery to `agents/<id>/sessions/*.jsonl`, including the documented environment
  override.
- **Risk if wrong:** an ignored sibling store can raise false schema drift, while a
  selected environment/custom root can be missed.
- **To close:** tests cover simultaneous canonical/legacy roots, an environment override,
  and a transcript outside `agents/<id>/sessions`.

### Two Release-build concurrency warnings remain
> **open** · sev: low · urg: low · verified 2026-10-22

- **What:** the `UnifiedSessionIndexer` and `OpenClawSessionIndexer` warnings are fixed
  (see CHANGELOG `[Unreleased]`). Left: a non-Sendable `UserDefaults` capture at
  `AgentSessionsApp.swift:941` and an `NSEvent` Sendable conformance at
  `QuotaStripController.swift:238`. The second becomes an error in Swift 6 mode.
- **Why deferred:** not in the 2026-10-22 batch; each needs its isolation decided, not an
  annotation.
- **To close:** a Release build emits no concurrency warnings.

### Newest-5 sampling can still miss informative evidence in thin stores
> **partial** · sev: low · urg: low · verified 2026-10-01
- **Review 2026-10-01:** The monitor still unions five newest sessions, but v5.2 changed thin, stale, or inconclusive checks to cannot-check rather than a clean verdict or version bump. Older informative Antigravity sessions can still be excluded by the newest-five window. Recommendation: keep partial at low priority; consider adaptive sampling only when this blocks a real format-verification decision.
- **Evidence:** scripts/agent_watch.py:653-657; docs/CHANGELOG.md:131.
- **2026-10-21:** weekly now samples both Antigravity brain roots (CLI and desktop app).
  The newest five are still one 6-line desktop session and four 4-line prebumps: 22
  events, coverage 0.29, so `blocked_thin_sample` stays. A second root does not fix it.

- **What:** `_LOCAL_SCHEMA_SAMPLE_COUNT = 5`
  ([agent_watch.py:657](../scripts/agent_watch.py:657)) is a global constant, and the
  weekly unions the **newest** five sessions. For an agent whose store is mostly tiny
  sessions that window can miss every informative transcript it has. **Measured
  2026-08-31 for antigravity:** 31 transcripts on disk, **29 of them under 10 lines**;
  the newest five total **19 events at 0.308 coverage**, which trips
  `blocked_thin_sample`. The only two substantial transcripts — **60 and 81 lines** — are
  from 07-21 and 06-24 and are excluded purely by age. The agent is therefore reported as
  un-evidenced while the evidence sits on disk, unread.
- **Not the diagnosis it first looked like.** This was initially written up as
  self-inflicted: real-home prebumps dropping stub sessions into the newest-5 window
  (§1a's documented degradation). Prebumps did contribute — three of the five sampled are
  from prebump runs — but **two of the five are pre-existing 3-line sessions from 08-18**,
  so the window would have been thin with zero prebumps. The root cause is the sampling
  rule meeting a thin store, not the prebump.
- **Fix shape:** make the sample width adaptive rather than a fixed count — keep taking
  the next-newest session until the union clears the thin-sample floor (or a hard cap is
  hit), instead of stopping at exactly five. A per-agent override in
  `agent-watch-config.json` would also work and is smaller, but it needs a human to
  notice and set it, which is the drift class the entry below this one is about.
- **Risk if wrong:** do **not** just raise the constant. §5a explains what the count is
  for — one session must not decide the verdict — and widening it globally pulls
  progressively staler sessions into every agent's union, which is how a long-retired
  event family starts re-reporting as present. Any change must keep the newest session
  dominant and be pinned by the existing
  `test_thin_prebump_does_not_override_rich_weekly_union`.
- **Why deferred:** it changes the sampling rule for all 14 agents to fix one, and the
  affected agent is low-traffic. Antigravity recovers on its own the moment the maintainer
  uses it for real work.
- **To close:** antigravity reports a real verdict from its existing 60/81-line
  transcripts rather than `blocked_thin_sample`, and no other agent's union changes shape.


### `rebuild_stage0_baseline.py` is blind to `db_roots`, so it sweeps the wrong OpenCode store
> **done** 2026-10-02 (`2a2b25e0`)

The rebuild tool now reads `db_roots` and fails closed for OpenCode DB baselines instead
of reporting a false clean (`rebuild_stage0_baseline.py`; the commit adds 17 regression
tests).

### Hand-maintained per-source lists drift every time an agent is added
> **done** 2026-08-16

Closed by the Session Source Registry program (Tasks 0-9, `main` at `760382ed`):
descriptors, `SessionSourceRegistry` and `SessionProviderCatalog` replaced the hand lists,
and the four silent `default:` holes named in SPEC §6.C (`resume(_:)`,
`Session.computeIsHousekeeping`, the two inner `ImageBrowserIndexCache` switches) became
exhaustive along with several others. Two hand-maintained lists
survive on purpose, both test-enforced: `SessionSourceRegistry.ordered` and
`PreferencesTab.sidebarAgentSources` (frozen sidebar order, so it cannot be registry-derived).
Spec: [2026-08-14-session-source-registry-SPEC.md](superpowers/plans/2026-08-14-session-source-registry-SPEC.md).
The remaining cost of a new source, and the PR #56 dry-run that measured it, are in
[adding-a-session-source.md](adding-a-session-source.md).
Tests: `testRegistryOrderEqualsSessionSourceAllCases`,
`testSidebarAgentSourcesAreEveryRegistrySourceExceptTheHiddenOnes`.

### Registry program follow-ups (final whole-branch review, 2026-08-16)
> **partial** · sev: low · urg: low · verified 2026-08-28

- **Closed 2026-08-28** (four of the original six):
  - **2. Stale header comment** — found already correct on re-check;
    [SessionSourceRegistry.swift:21](../AgentSessions/Model/SessionSourceRegistry.swift:21)
    names the sidebar ordering as the second hand-maintained list. The entry had rotted.
  - **3. Dead `?? same-key` double-reads** — deleted at `PresenceEngine.swift` in
    `claudeSessionsRoots`, `claudeSessionScanRoots` and `opencodeSessionsRoots`. Each read
    the same key twice, so the second read could never contribute.
  - **4. `AvailabilityContext.live()`** — still zero callers, so it is now
    `@available(*, unavailable)` with the reason
    ([SessionSourceDescriptor.swift:125](../AgentSessions/Model/SessionSourceDescriptor.swift:125)).
    Fenced rather than deleted: two comments elsewhere cite it by name as the uncached
    detector, and a compile error stops a hot-path adopter better than a comment does.
  - **6. `@AppStorage` enablement-default islands** — all three views now take their
    defaults from `AgentEnablement.isEnabled`. **The filed paths were wrong**: the views
    are [AnalyticsView.swift](../AgentSessions/Analytics/Views/AnalyticsView.swift) and
    [FirstRunSetupView.swift](../AgentSessions/Onboarding/Views/FirstRunSetupView.swift),
    and the third island is not `PreferencesView+General` but the properties it renders,
    declared at [PreferencesView.swift:77](../AgentSessions/Views/PreferencesView.swift:77).
    Worse than filed, too: `hermes` and `cursor` were literal `true` and `openclaw`
    literal `false`, but all three are `.whenAvailable` sources, so the literals disagreed
    with the canonical default in *both* directions. Analytics gates its per-source rows on
    these, so an installed OpenClaw could be counted in the main window and silently
    excluded from Analytics.
- **Still open (two):**
  1. **Guide-rot sentinel:** [adding-a-session-source.md](adding-a-session-source.md) §6 is a
     hand snapshot; two review rounds each found omissions in it. Fix shape: a test that
     brace-matches exhaustive `SessionSource` switches in `AgentSessions/` against a
     pinned file list, failing when a new switch appears unlisted.
  5. `testAllowedSearchSourcesIsEnabledAndIncluded` needs a non-emptiness pin + one
     unconditional positive-membership assertion (two legs are tautological).
- **Why the rest were deferred:** none affected a fresh install; the program's correctness
  bar was behavior preservation, and each was cleanup beyond it.
- **Risk if wrong:** low — the two survivors are a doc-rot sentinel and a test-strength gap;
  neither corrupts data or search.
- **To close:** each remaining item is a short self-contained task.

### Three per-source behaviors the registry refactor deliberately preserved
> **partial** · sev: low · urg: low · verified 2026-08-28

- **Where / what:** SPEC §8 items 6–8, each found during the refactor and left as-is so the
  program stayed behavior-preserving —
  - `UnifiedSessionIndexer.triggerRefresh` drops `mode` / `trigger` / `executionProfile`
    for OpenCode only (now inside that source's `ProviderHandle` wrapper,
    [OpenCodeSourceDescriptor.swift:88](../AgentSessions/OpenCode/OpenCodeSourceDescriptor.swift:88)).
    **Open.**
  - **RULED 2026-08-28 — Droid's hidden pane stays hidden.** Owner: Droid is not a supported
    source and will not be until a steward takes it on; there is no subscription here to test
    sessions against, so shipping a configuration pane would advertise support that has never
    been exercised. `PreferencesTab.sidebarHiddenSources = [.droid]` is therefore correct, at
    [PreferencesView.swift:1322](../AgentSessions/Views/PreferencesView.swift:1322) (the filed
    line 1232 had drifted). Verified the same day that this strands nothing: Settings → General
    builds its agent rows from `SessionSourceRegistry.ordered`
    ([PreferencesView+General.swift:80](../AgentSessions/Views/Preferences/PreferencesView+General.swift:80)),
    not from `sidebarAgentSources`, so Droid still has a reachable on/off toggle — only the
    per-agent paths pane is hidden.
  - `effectiveWorkingDirectoryURL(for:)` has no kimi/grok arm, so both fall to the generic
    `session.cwd` via its `default:`. **Open.**
- **Why deferred:** each is an owner decision, not a defect — the refactor's whole
  correctness argument was bit-for-bit preservation, so changing any of them there would
  have been unreviewable.
- **Risk if wrong:** low — both survivors are the pre-refactor behaviors, unchanged; the risk
  is only that they stay unexamined (OpenCode refresh triggers stay coarser than the other
  fourteen) because nothing but this entry tracks them.
- **To close:** an owner ruling on the two that remain. Neither is user-visible.
- **Follow-on, RULED and shipped 2026-08-28:** Droid was `defaultEnabled: .always`, so it was
  on for every user including those with no Droid install. Now `.whenAvailable`
  ([DroidSourceDescriptor.swift:43](../AgentSessions/Droid/DroidSourceDescriptor.swift:43)).
  The `.always` was never a product call — only a mirror of pre-refactor runtime behavior
  (K7). Scope was narrower than it looks: `seedIfNeeded` writes every source's key from
  availability on first run, so only installs seeded *before* droid joined the registry ever
  reached the default, leaving upgraders as the one affected cohort. Explicit choices are
  untouched — `isEnabled` reads a stored preference first. Four pinning sites updated
  (`SessionSourceRegistryTests.testDefaultEnablementSemanticsPreserved`, and three in
  `NewProviderDiscoverabilityTests` including `testIsEnabled_droidIsOffByDefaultWhenItIsNotAvailable`,
  rewritten to carry the ruling). The registry SPEC/PLAN still describe K7 as preserved; they
  are the historical record of that program and were deliberately not rewritten.

---

## Kimi Code

### Kimi 2.0.2 agent messages may be hidden by the legacy transcript projection
> **closed 2026-09-27** · commit: this commit · test: `KimiSessionParserTests.testAgentMessageProjectionDoesNotDuplicateVisibleTranscript`

Fresh 2.0.2 Bash evidence proved parity for user, assistant, tool-call, and tool-result rows; sanitized fixture coverage keeps the duplicate projection as metadata.

### Kimi reports provider-blocked time on step completion
> **open** · sev: low · urg: low · verified 2026-09-25

- **What:** Kimi 2.0.2 adds `event.step.end.llmClientBlockedMs`, a source-reported
  duration for time the LLM client was blocked. The installed local projection reads it
  into step timing, but Agent Sessions currently keeps the event as metadata.
- **Where:** `scripts/probe_scan_output/agent_watch/20260925-181536-476753Z-p13847-prebump/report.json`;
  installed Kimi `main.mjs`; [KimiSessionParser.swift](../AgentSessions/Services/KimiSessionParser.swift).
- **Fix shape:** measure its occurrence and compare it with existing turn/step timing
  before deciding whether it belongs in transcript details or Analytics.
- **Why deferred:** it appeared in one fresh validation session; one observation does not
  establish how it relates to elapsed step duration or whether it should be aggregated.
- **Risk if wrong:** presenting it as wall-clock latency could label provider wait time
  incorrectly or double-count time already represented by the step timestamps.
- **To close:** measure across ordinary sessions, establish its semantics, then add a
  focused fixture and behavior test if the UI can explain the distinction.

### `agentId` now attributes every event to an agent and nothing reads it
> **open** · sev: low · urg: low · verified 2026-08-21

- **What:** Kimi 0.38.0 stamps `agentId` on 13 wire event types — `turn.prompt`,
  `turn.ended`, `llm.request`, `usage.record`, `context.append_message`,
  `permission.set_mode` among them — and `profile.bind` gained a `subagents` list. Kimi
  events are currently anonymous as to which agent produced them.
- **Where:** found in the 2026-08-21 prebump (`kimi_prompt` driver, fresh 0.38.0
  session). `agentId` occurs in `AgentSessions/` only in unrelated Cursor and OpenClaw
  path contexts, never in
  [KimiSessionParser.swift](../AgentSessions/Services/KimiSessionParser.swift).
- **Fix shape:** the app already models subagent reports for other sources; this is the
  per-event key that would let Kimi join that model instead of staying a flat stream.
- **Why deferred:** the evidence is one thin prebump session of 24 events. Confirm
  `agentId` actually varies inside a real multi-agent Kimi session first.
- **Risk if wrong:** if it is always the main agent in ordinary use, an attribution UI
  adds a column that never changes.
- **To close:** `agentId` is confirmed to vary in a real session and Kimi subagent events
  become attributable — or it is recorded here as constant and dropped.

### Kimi turn and tool durations are not visible
> **open** · sev: low · urg: low · verified 2026-09-29

- **What:** Kimi's `turn.ended` wire event carries `durationMs` and `reason`, and Kimi
  2.1.1 adds `durationMs` to `tool.result.result`. The 2026-08-13 ledger entry already
  named the turn field "the natural source of a
  per-turn duration UI" and it has sat unused since — filed here so it stops living as an
  aside in a ledger note.
- **Where:** [KimiSessionParser.swift](../AgentSessions/Services/KimiSessionParser.swift) —
  `turn.ended` falls through the `default:` branch to `.meta`, so both fields survive in
  `rawJSON` and are never read. Tool-result duration is likewise retained without a
  presentation path.
- **Fix shape:** per-turn timing already has a home in
  [TranscriptTurnTiming.swift](../AgentSessions/Services/TranscriptTurnTiming.swift),
  which currently derives timing from timestamps; a source-reported duration is more
  accurate where it exists.
- **Risk if wrong:** only Kimi reports this, so any UI must degrade cleanly for the other
  eleven sources rather than showing a gap.
- **To close:** Kimi turns and tools show source-reported durations, or the fields are
  explicitly declared redundant against derived timing.

### Fixture does not cover image / audio / video content parts
> **open** · sev: low · urg: low · verified —

- **Where:** `KimiSessionParser.textContent(from:)` —
  [KimiSessionParser.swift](../AgentSessions/Services/KimiSessionParser.swift), the
  `image_url` / `audio_url` / `video_url` arms that render `[image]` / `[audio]` /
  `[video]` placeholders. Fixtures:
  `Resources/Fixtures/stage0/agents/kimi/{small,assistant_tools,subagent_agent-0}.jsonl`.
- **What:** Kimi's `ContentPart` union is `text | think | image_url | audio_url |
  video_url` (kosong `message.ts`), but every checked-in capture contains only `text`
  and `think`. The three media branches are written and unexercised — the same shape of
  gap that hid the loop-event defect, where an unexercised branch looked correct for a
  week because no fixture reached it.
- **Why deferred:** needs a capture that actually attaches media. `ReadMediaFile` is in
  Kimi's tool list, so an image round-trip is reachable — it just was not part of the
  command set run on 2026-08-01.
- **Risk if wrong:** low severity, bounded blast radius. A mis-mapped media part
  degrades one event's text; it cannot break discovery, counting, or the other ten
  agents. Contrast with the loop-event defect, which silently emptied whole transcripts.
- **To close:** in a scratch dir, have Kimi read an image (e.g. `ReadMediaFile` on a PNG),
  capture the resulting journal, add it beside the existing fixtures, and assert the
  placeholder rendering plus `.meta`/`.assistant` classification.

### No `agent_watch` prebump driver for kimi
> **done** 2026-08-14 (`15a7f21b`) — found stale 2026-08-30

Shipped in `15a7f21b`, which added `KimiPromptDriver` (`DRIVERS["kimi_prompt"]`,
[agent_watch_prebump_drivers.py:1085](../scripts/agent_watch_prebump_drivers.py:1085)) and
the `agents.kimi.prebump` config block. No test pins driver *existence* — the config gate
(exit 4 for an agent with no `prebump` block) is the enforcement;
`test_every_monitored_agent_is_registered_in_the_rebuild_tool` pins matrix-key wiring, not
this. The entry sat `verified —` and read as open work for two weeks.

---

## Codex Usage Meter

### Transient-failure cooldowns lock out both live sources with no reachable bypass
> **open** · sev: med · urg: low · verified 2026-10-01
- **Review 2026-10-01:** The OAuth failure cooldown remains 30 minutes and the CLI-RPC failure cooldown remains 60 minutes. Refresh now still uses the regular gates; explicit recheck clears OAuth retry state but does not clear CodexCLIRPCProbe.lastProbeFailed, and the transient footer chip has no action. Recommendation: keep open; add a reachable retry that clears both sources, with tests for both clocks and fallback order.
- **Evidence:** AgentSessions/CodexStatus/CodexOAuth/CodexOAuthUsageFetcher.swift:123,176; AgentSessions/CodexStatus/CodexCLIRPCProbe.swift:46-51; AgentSessions/CodexStatus/CodexStatusService.swift:2293-2319; AgentSessions/Views/CockpitFooterView.swift:418.

- **What:** After a failed usage fetch, `CodexOAuthUsageFetcher` sets a 30-minute
  failure cooldown, and the CLI-RPC probe it falls through to sets a **60-minute**
  one. A single offline launch or network blip therefore locks out both authoritative
  sources — the RPC probe for a full hour — while the ~3-minute poll keeps being
  rejected by the gate.
- **Where:** the cooldown gates — **two** in the OAuth fetcher, one per API:
  [`fetchUsage`:123](../AgentSessions/CodexStatus/CodexOAuth/CodexOAuthUsageFetcher.swift:123)
  and [`fetchUsageResult`:176](../AgentSessions/CodexStatus/CodexOAuth/CodexOAuthUsageFetcher.swift:176)
  (the live polling path), sharing actor state; plus
  [CodexCLIRPCProbe.swift:46](../AgentSessions/CodexStatus/CodexCLIRPCProbe.swift:46);
  the fallthrough at
  [CodexStatusService.swift:2675](../AgentSessions/CodexStatus/CodexStatusService.swift:2675);
  `refreshNow` in `CodexStatusService.swift` and its only user-facing caller,
  [PreferencesView+Usage.swift:77](../AgentSessions/Views/Preferences/PreferencesView+Usage.swift:77).

#### Re-verified 2026-08-14 — the original entry was partly stale and partly understated
- **A bypass has since landed, but it does not cover this case.**
  `resetForUserRecheck()`
  ([:96](../AgentSessions/CodexStatus/CodexOAuth/CodexOAuthUsageFetcher.swift:96))
  clears `lastFetchAt` / `lastFetchFailed` / `rateLimitedUntil`, reached via
  `recheckAuthNow`. But it sits behind `AuthRemediationBanner`, which only replaces
  the meter when the auth verdict is **alarming**. A transient network failure is not
  alarming, so the user gets `FooterRetryChip` instead — a spinning "Codex —
  reconnecting…" with **no Button and no gesture**
  ([CockpitFooterView.swift:418](../AgentSessions/Views/CockpitFooterView.swift:418)).
  The one control a user would actually reach for, Preferences → Usage → "Refresh
  now", routes through `refreshNow` straight into the gate.
- **The recovery path only half-clears.** `recheckAuthNow` calls
  `resetForUserRecheck()` on the OAuth fetcher but passes the RPC probe merely
  `cooldownSuccess: 0`
  ([:2319](../AgentSessions/CodexStatus/CodexStatusService.swift:2319)) —
  `lastProbeFailed` stays set, so the 60-minute *failure* cooldown still rejects it.
  `CodexCLIRPCProbe` has no `resetForUserRecheck` equivalent. The "authoritative
  recovery attempt" therefore cannot recover the source with the longer lockout.
- **The silent auto-recovery does not apply.** `shouldSilentlyRecheckAuth`
  ([:858](../AgentSessions/CodexStatus/CodexStatusService.swift:858)) fires only on
  `.unauthorized`, never on `.transient` — correctly, since retrying a dead network
  immediately is pointless.
- **Severity is lower than first written.** The JSONL fallback still runs (local
  `rate_limits` from `~/.codex/sessions`, no network, no cooldown, honestly labeled as
  a fallback source), so the meter usually still shows something and never shows a
  *wrong* number. All retry state is in-memory actor vars with no `UserDefaults`
  persistence in either file, so **quit-and-reopen clears it instantly**. This is
  recovery latency, not correctness: medium-low severity, low urgency.
  The earlier "largest remaining real defect in Codex cold-start behaviour" framing is
  retracted.
- **Fix shape:** give `CodexCLIRPCProbe` a `resetForUserRecheck()` and call it beside
  the OAuth one; make the retry chip's recovery action reachable during transient
  failures; have `refreshNow` carry a user-initiated flag that bypasses the failure
  gate. NWPathMonitor reset on network-path change is the nice-to-have on top.
- **Why deferred (2026-08-01, re-confirmed 2026-08-14):** the code change is small, but
  the **test burden is not** — that asymmetry is the whole reason this keeps sliding.
  Verification has to cover both cooldown clocks independently, the OAuth/RPC
  fallthrough order, the reachable-vs-alarming branch that decides which footer chip
  renders, and the interaction with the `.idle` promotion below (which shares this code
  path and should be fixed in the same change). Several states are only reachable by
  seeding retry state — `seedRetryStateForTesting`
  ([:103](../AgentSessions/CodexStatus/CodexOAuth/CodexOAuthUsageFetcher.swift:103))
  exists for the OAuth half; the RPC probe has no equivalent yet, so the fix likely has
  to add one before it can be tested at all. Do not ship this as a one-line bypass
  without that suite.

### `.idle` can mislabel a cold-start transient failure
> **open** · sev: low · urg: low · verified 2026-10-01
- **Review 2026-10-01:** With a present token, the classifier maps .transient to .ok, then the no-data promotion publishes .idle; testCompletedFetchWithNoDataPublishesIdle covers that path. No Codex-side 429 or user-visible mislabel is recorded in this checkout. Recommendation: keep as a low-priority watch and change it only after a real cold-start failure demonstrates that .idle is misleading.
- **Evidence:** AgentSessions/CodexStatus/CodexAuthClassifier.swift:35-38; AgentSessions/CodexStatus/CodexStatusService.swift:826-850; AgentSessionsTests/CodexUsageModelAuthWiringTests.swift:122; AgentSessionsTests/CodexAuthClassifierTests.swift:23.

- **What:** `CodexUsageModel.handleAuthFetchResult` promotes `.ok` → `.idle`
  ("No active Codex session") when a completed fetch returned nothing and nothing
  has ever been applied. `CodexUsageFetchResult.transient` covers offline, 5xx AND
  429 alike, so a cold launch during a rate-limit window reads "no active session"
  when the truth is "rate limited, retrying — no session needed".
- **Where:** `AgentSessions/CodexStatus/CodexStatusService.swift` (the promotion
  before `applyAuthState`), `QuotaData.codex(from:)` in
  `AgentSessions/Views/CockpitFooterView.swift:159-176` (passes neither
  `dataIsStale` nor `transientReason`, unlike `claude(from:)`).
- **Fix shape:** carry a reason on `.transient`, plus a latch — follow-up ticks
  return `.skippedCooldown`, which would otherwise flip the caption back — then make
  the promotion reason-aware. Best done together with the cooldown item above.
- **Why deferred (2026-08-01):** requires a three-way conjunction (cold launch AND
  no rollout from today/yesterday AND a transient first fetch), self-heals on the
  next success, and **no 429 has ever been observed on the Codex endpoint** (the
  documented 429 storms were Claude's edge). Also strictly better than the infinite
  "reconnecting…" spinner it replaced. Revisit only if a Codex-side 429 is actually
  seen.

### Two smaller findings from the same review
> **open** · sev: low · urg: low · verified —

- `.idle` does not reset `AuthStatusNotifier`'s one-shot episode where `.ok` did
  (`AgentSessions/Shared/AuthStatusNotifier.swift:43-46`), so a second genuine
  sign-out within one run could go unnotified.
- `UsageMenuBar` renders a moon glyph for Codex idle, but the dropdown's idle
  explainer is Claude-only (Codex rows go through `codexResetMenuTitle`), so the
  glyph has no explanation anywhere in the menu.

---

## Claude Cloud Sessions

### `bridge-session` carries the local↔bridge join key the dedup rule only assumes
> **open** · sev: low · urg: low · verified 2026-10-01
- **Review 2026-10-01:** A source search still finds no bridge-session/bridgeSessionId parser. The cloud catalog continues to exclude non-anthropic_cloud rows without joining bridge IDs to local transcripts. Recommendation: keep as verification before adding a bridge badge or changing cloud-row inclusion.
- **Evidence:** AgentSessions/ClaudeCloud/ClaudeCloudSessionCatalog.swift:23; `rg -n 'bridge-session|bridgeSessionId' AgentSessions/` returns no matches.

- **What:** Claude transcripts now carry a `bridge-session` record — 569 of them across
  13 of 60 recent sessions — holding `sessionId`, `bridgeSessionId` (`cse_…`),
  `lastSequenceNum`, and owner account/org uuids.
- **Where:** `bridge-session` and `bridgeSessionId` appear nowhere in `AgentSessions/`.
  [ClaudeCloudSessionCatalog.swift:20](../AgentSessions/ClaudeCloud/ClaudeCloudSessionCatalog.swift:20)
  already drops bridge rows from the cloud list on the stated grounds that "the local
  indexer already surfaces them, so including them would double-render rows" — 168 of the
  177 rows measured. Nothing has ever joined a bridge row to the local session it
  supposedly duplicates, so that exclusion has been unverifiable. This record is the join
  key.
- **Fix shape:** use it first to *verify* the exclusion — does every dropped bridge row
  have a local transcript? — and only then consider badging a local session as
  bridge-run.
- **Why deferred:** it corrects an assumption rather than adding a surface, which makes
  it worth doing before any bridge-facing UI rather than after.
- **Risk if wrong:** this does **not** soften the finding that cloud sessions leave no
  local trace. Sessions with `environment_kind == anthropic_cloud` still leave none;
  bridge sessions are the ones running against a local device, which is why they have a
  transcript at all. Conflating the two would re-open a question already settled.
- **To close:** the bridge exclusion is verified against local sessions instead of
  assumed, and the answer is recorded here.

### Reconsider the surface: presence badge instead of runway rows
> **open** · sev: low · urg: low · verified —

- **What:** Cloud sessions currently render as rows inside the Quota Meter's runway
  block, with the literal "Cloud" where a rate would be. **The owner questioned
  whether this belongs there at all, and the question is a good one.** Runway's
  grammar is rate-per-session — every row answers "how fast is this eating my
  budget?" A cloud row answers "unknown", takes a slot in a consumption-ranked list,
  and cannot be acted on (no reveal, no navigation, no resume).
- **Decisive argument:** cloud sessions bill the same account-level quota, so the
  Claude 5h/weekly figures **already include them**. Nothing is missing from the
  measurement. What is missing is only awareness — "something is running over
  there" — which is a presence signal, not a metering one.
- **Evidence it is the wrong container:** the friction during implementation
  (slot competition, an empty progress bar, a pseudo-rate label, three rounds of
  ordering corrections) is what happens when an object is put into a container whose
  language it cannot speak.
- **Proposed shape:** a compact indicator on the Claude provider row — e.g.
  `⛅ 2 cloud · 1 working` — outside the consumption ranking. Keeps the awareness
  value, frees the 4 detail slots for rows that carry real rates, removes the
  pseudo-rate and empty bar, and makes the ordering question disappear.
- **Cost to switch:** small. The endpoint, filter, catalog and live model all stand
  unchanged; only `appendingClaudeCloudRows` and the `RunwayAttributionConfidence
  .cloud` case (~80 lines) would be replaced.
- **Sizing input:** the account has 6 cloud sessions total and 0-2 live at any time,
  which argues for a low-weight affordance rather than rows.
- **Also unresolved if rows are kept:** the pinned window's hard 270pt cap
  (`limitsRowHeight × limitsMaximumRows`) has no scrolling, so a saturated panel
  clips silently; and with 4+ local sessions burning, cloud rows lose every detail
  slot and are not counted in the "+N sessions" summary either, so a live cloud
  session can go invisible on a busy day.
- **Why deferred (2026-08-01):** a design decision, deliberately not made at the end
  of a long session. Nothing shipped is stranded by it.

---

## Usage Tracking

### Weekly quota calibration cannot tell two Claude accounts apart
> **open** · sev: med · urg: low · verified 2026-09-09

- **What:** the `Wk` weekly calibration (percentage points per API-equivalent dollar) is
  cached per provider and account, but Claude's normalized snapshot carries no account or
  org id, so every Claude account persists to the literal scope `unscoped`. Two Claude
  accounts on one machine share one carry-over slot: whichever reaches the larger weekly
  percentage wins it, and the other account is then served a conversion learned from a
  plan it is not on. Codex now requires every relevant bootstrap transcript to prove the
  same durable account hash as the live usage observation, excluding mismatches and
  rejecting missing or conflicting identity.
- **Where:** `WeeklyQuotaCalibrationStore.bootstrapKey`
  ([:519](../AgentSessions/CodexStatus/WeeklyQuotaCalibration.swift:519)) and
  `bestBootstrapKey` ([:533](../AgentSessions/CodexStatus/WeeklyQuotaCalibration.swift:533))
  fall back to `"unscoped"` when `accountHash` is nil; the Claude caller passes
  `accountHash: nil` with the reason inline
  ([ClaudeUsageModel.swift:616](../AgentSessions/ClaudeStatus/ClaudeUsageModel.swift:616)).
  `WeeklyQuotaCalibrationScope.isPersistable` already refuses to persist an unscoped LIVE
  tracker for exactly this reason — the bootstrap cache is the surface that does not.
- **Why deferred (owner decision 2026-08-30):** the honest fix is not a better cache key.
  It is **multi-account support for Claude** — knowing which account a session, a usage
  poll and a stored calibration each belong to, and letting the user see and switch
  between them. That is a separate job and is not planned soon. Scoping the calibration
  alone would produce a key nothing else in the app understands.
- **Mitigations already in place:** an account switch clears the provider's in-memory
  bootstraps, tracker, ledger and scan bookkeeping; a scan that completes after a switch is
  discarded via its scope generation; and a bootstrap is stamped with the price revision and
  limit shape it was measured under, so a plan change invalidates it. None of these help
  for Claude when both accounts report the same shape under the same `unscoped` key.
- **Risk if wrong:** a wrong `%/h` for the account that did not win the slot, silently — the
  row looks identical to a correct one. The reset anchor discriminates in practice (it is an
  account's own reset instant at second precision), so a collision needs two Claude accounts
  whose weekly windows align within 120s.
- **To close:** an account identity for Claude that survives a restart; calibration keyed by
  it; and a test proving two accounts on one machine keep separate carry-over slots.
  Blocked on the multi-account work above.

### Storage rollup in Analytics: bytes per source and S4-eligible waste
> **open** · sev: low · urg: low · verified 2026-08-23

- **What:** a read-only Analytics surface showing bytes per source, the largest
  sessions, and where bench gate S4 applies — "N MB reclaimable by rule X —
  upstream issue Y". Flagged-but-untouchable items (Hermes' credential-bearing
  pre-update snapshot) are shown with the reason nothing touches them.
- **Where:** new surface; aggregation over `Session.fileSizeBytes` for the
  file-backed sources (Codex: [SessionIndexer.swift:2100](../AgentSessions/Services/SessionIndexer.swift),
  Claude: [ClaudeSessionParser.swift:133](../AgentSessions/Services/ClaudeSessionParser.swift)) —
  but NOT the shared-database ones: Devin sets it `nil` unconditionally
  ([DevinSqliteReader.swift:328](../AgentSessions/Devin/DevinSqliteReader.swift)), and
  Hermes/Cursor nil it on placeholder paths, so shared-DB sources need a
  per-source store-size rule (report the shared db's size whole or apportioned)
  before the rollup can claim per-source coverage —
  plus the canonical S4 collapse-rule definitions in
  [Session-Bench measure.py](https://github.com/jazzyalex/session-bench/blob/main/scripts/measure.py)
  and the seeded numbers in
  [data/measurements.json](https://github.com/jazzyalex/session-bench/blob/main/data/measurements.json).
- **Why deferred:** owner sequenced it after S4 landed in the bench so the
  product side reuses one definition instead of inventing a second
  ([discussion #54](https://github.com/jazzyalex/agent-sessions/discussions/54#discussioncomment-18121398)).
  Reclamation in any form was declined outright — same thread.
- **Risk if wrong:** a second, divergent definition of "superseded bytes"
  between the bench and the product.
- **To close:** Analytics shows per-source byte totals, largest sessions, and
  per-source reclaimable-by-rule figures traceable to the bench manifest.

### Kimi and DeepSeek Harness report measured token counts that nothing surfaces
> **open** · sev: low · urg: low · verified 2026-10-01
- **Review 2026-10-01:** Kimi token-counting records and DSH message usage still do not feed app Analytics; the v5.5 notes explicitly keep DSH source usage out of Analytics. Recommendation: fold Kimi into the shared telemetry work in the Kimi/Qwen/OpenClaw entry, and keep DSH as separate lower-priority scope with message/stream deduplication evidence.
- **Evidence:** AgentSessions/Kimi/KimiSourceDescriptor.swift:13; docs/CHANGELOG.md:40.

- **What:** Kimi 0.38.0 added `token_counting.measured` and
  `token_counting.turn_recorded`, carrying `tokens`, `length`, `turnId` and `time`. This
  is source-measured accounting, not an estimate derived from a per-model table.
  DeepSeek Harness also writes `assistant/message.data.usage` with input, output, total,
  cache-read, cache-write, and reasoning token counts. Its assistant stream also carries
  `stream.chunk.type=usage` with the same token-count field family. In the 2026-09-24
  weekly sample, all 4 sessions had message usage on all 137 sampled assistant messages.
  A fresh DSH 0.2.0-rc.2 v4 headless tool session on 2026-09-29 also carried usage on
  both assistant messages and matching stream usage chunks. Only field names and
  occurrence counts were inspected; token values were not copied.
- **Where:** `token_counting` appears nowhere in `AgentSessions/`; both Kimi types fall to
  `.meta` in [KimiSessionParser.swift](../AgentSessions/Services/KimiSessionParser.swift).
  DSH's [DeepSeekHarnessPayloadValidator.swift](../AgentSessions/DeepSeekHarness/DeepSeekHarnessPayloadValidator.swift)
  validates `usage`, while [DeepSeekHarnessSessionParser.swift](../AgentSessions/DeepSeekHarness/DeepSeekHarnessSessionParser.swift)
  does not read it into Analytics.
- **Fix shape:** the same shape as the Qwen entry below — a source that states its own
  usage. Build one path that serves Qwen, Kimi, and DSH rather than separate
  single-source paths.
- **Why deferred:** pairs with the Qwen usage entry; these sources should use one shared
  Analytics path rather than each gaining bespoke handling.
- **Risk if wrong:** message-level usage and stream usage may describe the same accounting
  point, and `totalTokens`, cache counts, and reasoning counts may overlap with input/output
  totals; confirm semantics and deduplication before aggregating.
- **To close:** Qwen, Kimi, and DSH source-reported token usage appears in Analytics through
  the shared path, and the matrix describes the distinction between emitted and surfaced
  usage accurately.

### Qwen already reports its own token usage and we discard it
> **open** · sev: med · urg: low · verified 2026-10-01
- **Review 2026-10-01:** Qwen still declares telemetry unavailable, and its system telemetry records remain parser metadata rather than usage events. Recommendation: keep this as the Qwen acceptance case for shared accumulator work in the Kimi/Qwen/OpenClaw entry; do not create a second accounting path.
- **Evidence:** AgentSessions/Qwen/QwenSourceDescriptor.swift:31; AgentSessions/Telemetry/SessionTelemetryEngine.swift:91.

- **What:** every Qwen transcript carries complete per-call token accounting that nothing
  reads. The records are `type: system` / `subtype: ui_telemetry`, and
  `systemPayload.uiEvent` holds `input_token_count`, `output_token_count`,
  `cached_content_token_count`, `thoughts_token_count`, `tool_token_count`,
  `total_token_count`, `duration_ms`, and `model`. Values are real and dense — one
  ordinary local session carries **53** such records (e.g. 18022 in / 362 out / 12125
  cached / 35 thinking, 11392 ms).
- **Where:** [QwenSessionParser.swift](../AgentSessions/Services/QwenSessionParser.swift)
  maps every `type: system` record straight to `.meta`, so telemetry is retained in
  `rawJSON` and never extracted. `usageMetadata` on assistant records is touched only to
  carry it across fragment merges — the numbers are never read out.
- **Why this is mis-filed today:** `agent-support-matrix.yml` lists "usage/rate-limit
  tracking" under Qwen's *unsupported surfaces*, which reads as "the data isn't there."
  The data is there; nobody opened it. Fix the matrix wording as part of this.
- **Fix shape:** extract the `uiEvent` counters into the existing usage/analytics path.
  Per-call `duration_ms` + tokens is also enough for a burn-rate view without a price
  table, which is strictly better evidence than estimating from a table that goes stale.
- **Risk if wrong:** double-counting. `usageMetadata` and `uiEvent` may describe the same
  call from two places; confirm which is authoritative on real records before summing.
- **To close:** Qwen sessions show token usage in Analytics, and the matrix no longer
  claims the surface is unavailable.

### Verify the Claude Web API usage source actually works
> **open** · sev: low · urg: low · verified 2026-10-01
- **Review 2026-10-01:** The Web API client and Safari cookie resolver remain implemented, but source inspection cannot establish that a signed-in production app has successfully served a Web API-only reading. Recommendation: keep verification-only and perform the controlled Web API-only check before treating this fallback as operational.
- **Evidence:** AgentSessions/ClaudeStatus/ClaudeOAuth/ClaudeWebUsageClient.swift and AgentSessions/ClaudeStatus/ClaudeOAuth/ClaudeWebCookieResolver.swift; these source files cannot establish a live signed-in result.

- **What:** The Web API fallback (`claudeWebApiEnabled`; "Web API only" mode) is
  implemented — `ClaudeWebUsageClient.swift` + `ClaudeWebCookieResolver.swift`
  (reads the Safari claude.ai session cookie) — but has **never been observed
  serving data at runtime**. The source diagnostic has only ever shown OAuth;
  the CLI OAuth path recovers first and masks it.
- **How to prove:** set Claude Data source → "Web API only" (forces the path),
  reload, confirm the source flips to a web source and serves numbers, then
  restore Auto.
- **Caveats:** needs Safari signed into claude.ai; Full Disk Access is per-binary
  (the grant is on the production build, not the `.deriveddata-run` debug build) —
  so test from the production build, or grant FDA to the test binary.
- **Why deferred (2026-07-10):** owner skipped the live test; normal (OAuth) auth
  is fixed and sufficient for now.

---

## Transcript (Session view)

### Subagent session rows should start with the session name
> **open** · sev: low · urg: low · verified —

- **What:** in the sessions list, rows with subagents currently put the subagent
  count before the session name (for example, `> 1 (12)`). Start every row at the
  same horizontal position with the session name, matching normal session rows.
  Keep the subagent indicator (`> 1 (12)`) after the session name; when the name
  is truncated, place the indicator at the right edge of the available row.
- **Why:** aligned session-name starts make the list much easier to scan visually.
- **Why deferred:** cosmetic UI work with no urgency; the exact truncation and
  trailing-indicator behavior should be designed and tested together.
- **Risk if wrong:** names remain harder to compare across normal and subagent
  sessions, especially when the list contains many similarly named sessions.
- **To close:** verify normal and subagent rows share the same leading alignment,
  long names truncate without overlapping the indicator, and the indicator remains
  visible at the row's right edge.

### Semantic filters (Plan / Code / Diff / Review) in the Session view
> **open** · sev: low · urg: low · verified —

- **First, validate demand — do NOT build on assumption.** The old Terminal view
  had semantic toggles alongside the role toggles; when Terminal was retired only
  the role filters (You/Agent/Tools/Errors) were restored (2026-07-06). Before
  porting semantic filters, confirm they're actually used/wanted — check whether
  anyone relied on "show only code / only diffs / only plans / only reviews", vs.
  role filters + ⌘F covering the real need. If demand is thin, close as WON'T-DO.
- **Where:** filter bar lives in
  [TranscriptPlainView.swift](../AgentSessions/Views/TranscriptPlainView.swift)
  (`sessionRoleFilterBar`); block filtering in
  [TranscriptBlockListView.swift](../AgentSessions/Views/TranscriptBlockListView.swift)
  (`TranscriptRoleFilter`, `applyingRoleFilter`, `matchesUnderActiveRoleFilter`).
  Terminal reference: `SessionTerminalView.swift` `SemanticKind` +
  `semanticFilteredLines` (per-LINE `line.semanticKind`).
- **Why deferred / why it's harder than roles:** roles map 1:1 to
  `LogicalBlock.Kind`, so filtering is a clean block-level predicate. Semantic
  kinds were computed **per line** in Terminal (a single assistant block mixes
  prose + code fences + diffs). Blocks carry no per-block semantic label, so this
  needs either (a) a new per-block semantic classification pass, or (b) sub-block
  (per-run) filtering — both materially larger and with more regression surface in
  the perf-sensitive windowed list. Est. 3–5× the role-filter work.
- **Decision (2026-07-06):** deferred; owner asked to backlog AND to verify need
  before committing to the port. Related: [[project_transcript_redesign_phase01_state]].

---

## QM / Runway

### OpenCode session rates: minor findings deferred from the final review
> **open** · sev: low · urg: low · verified 2026-10-26

- **What:** the fresh whole-branch review of `b7b650e2` (OpenCode per-session tk/h and $/h)
  graded these Minor. None changes a rate a user sees for more than one cycle.
  1. No test for a completed COMPACTION whose tokens are present but invalid.
  2. The performance gate measures cycle 0 (the full load) outside p95, and the 60 s
     force reloads are co-scheduled, so a worst-case cycle is not measured.
  3. The recent window ignores a malformed `tokens.total`; the full Session Info load
     fails closed on it.
  4. Window `observedAt` uses only `time_created`; the full load falls back to
     `time_updated` when `time_created` is 0.
  5. ~~A row that just went idle can show its old rate for about 5–10 s.~~ Superseded
     2026-10-26 (owner): an idle row keeps the fresh rate for 5 min, marked idle. Left:
     for up to one 5 s cycle after the switch, the rate keeps the color of the old state.
  6. ~~The rate cell is not framed with `HUDRunwayLayout.rateWidth`.~~ Fixed 2026-10-26:
     OpenCode rows use the runway's title/rate/bar columns and `HUDRunwayLoadBar`.
  7. The sampler cache never evicts sessions that are no longer demanded.
  8. Idle sessions are still read every cycle.
  9. `v2SessionExists` treats `SQLITE_BUSY` as "not v2" (pre-existing helper), giving one
     cycle of "working".
  10. Demand reporting uses `onChange(initial:)` with no explicit `onAppear`.
  11. v2 transcript raw JSON now carries the adapter's `completedAt` key.
  12. Review Focus 3 (one-mount visibility flip) is pinned through pure helpers, not a
      mounted view.
- **Where:** [OpenCodeRateSampler.swift](../AgentSessions/OpenCode/OpenCodeRateSampler.swift),
  [OpenCodeSqliteReader.swift](../AgentSessions/OpenCode/OpenCodeSqliteReader.swift) (recent
  window section), [AgentCockpitHUDView.swift](../AgentSessions/Views/AgentCockpitHUDView.swift)
  (`HUDOpenCodeSessionsGroup`).
- **Implementation rulings** (not in the plan's Spec amendment, recorded here so they are
  not re-litigated):
  - The window uses its own classifier instead of threading `since` through the full
    reducer, so Session Info's reducer stays unchanged.
  - v1 has no tail limit; the 60 s force reload covers missed changes.
  - A v1 request starts at its owning message's `time_created`: v1 step-finish parts
    have no time field.
  - `adapt(timeUpdatedMillis:)` defaults to 0, so existing callers are unchanged.
  - The store bumps its demand revision on every `setDemand` call, even when the union
    is unchanged. This costs one discarded read at most.
  - DEBUG hooks (`databaseOpenCountForTesting`, `recentUsageAfterTailHookForTesting`,
    `onPublishForTesting`, `demandUnionForTesting`) exist only for the sampler tests.
- **Why deferred:** all Minor by effect; the owner accepted the feature with the two
  data rulings in the plan's Spec amendment.
- **To close:** fix 7 first (unbounded cache); the others as they are touched.

### Notch wings show only Codex and Claude, so OpenCode is invisible in the collapsed strip
> **open** · sev: med · urg: low · verified 2026-10-22

- **What:** running OpenCode sessions show in the expanded drawer (the OpenCode group,
  `5d542c9b`), but not in the collapsed notch. The wings have two slots, filled only from
  the Codex and Claude quota models. Two setups are not covered:
  - **OpenCode only:** both wings are empty (`(nil, nil)`), so the collapsed strip shows
    no sign that sessions are running.
  - **OpenCode + Claude:** Claude takes both wings (5h left, weekly right), and the
    OpenCode sessions have no mark.
  Owner reported 2026-10-22.
- **Where:** [QuotaStripView.swift](../AgentSessions/QuotaStrip/QuotaStripView.swift)
  `QuotaStripWings.cells` (switches on Codex/Claude `QuotaData` only) and
  `sessionActivity` (counts presences per quota provider);
  [QuotaStripCell.swift](../AgentSessions/QuotaStrip/QuotaStripCell.swift)
  `QuotaStripWingCell` (names only Codex or Claude);
  [AgentCockpitHUDView.swift](../AgentSessions/Views/AgentCockpitHUDView.swift)
  `OpenCodeHUDGroup.make` (the drawer's filter to reuse).
- **Fix shape:** OpenCode has no quota windows, so it needs a wing cell of its own kind:
  OpenCode logo, running count, and the same working dot / your-turn ring as the other
  wings. Slot rules to decide: OpenCode only → one wing or both; OpenCode + one quota
  provider → provider keeps one wing (which window?), OpenCode takes the other; all three
  → OpenCode adds its mark to a wing or stays drawer-only.
- **Why deferred:** needs a layout decision from the owner; the drawer group shipped first.
- **Risk if wrong:** a wing that shows OpenCode when no session runs looks broken.
  Gate it the same way as the drawer (detection on, agent on, at least one row).
- **To close:** with only OpenCode enabled and a session running, the collapsed strip
  shows it; with OpenCode + Claude, both are visible; with no OpenCode session, the wings
  look as they do now.

### Menu bar strip cannot tell "waiting on a permission prompt" from "finished its turn"
> **open** · sev: med · urg: low · verified 2026-10-19

- **What:** the menu bar strip's wing shows one agent-level mark: a dim dot while a
  session works, a blue ring when a session stopped working within the last 10 minutes
  ("your turn"). A session blocked on a tool-approval or permission prompt needs the user
  *now*, but it looks the same as one that simply finished, and after 10 minutes it shows
  nothing at all. The owner asked for this signal on 2026-10-19.
- **Where:** [QuotaStripView.swift](../AgentSessions/QuotaStrip/QuotaStripView.swift)
  `sessionActivity` (derives working/finished from presence state over time);
  [QuotaStripCell.swift](../AgentSessions/QuotaStrip/QuotaStripCell.swift)
  `StripCell.Activity`; [CodexActiveSessionsModel.swift](../AgentSessions/Services/CodexActiveSessionsModel.swift)
  `CodexLiveState` has only `activeWorking` and `openIdle`.
- **Fix shape:** add an "awaiting approval" live state per agent from approval-specific
  records, not from timing: for Claude, a pending tool call whose permission prompt is
  open (see *Claude reports thinking time and permission decisions* for the
  `permissionDecision` records written after a decision); for Codex, the rollout's
  approval request events without a matching response (exact event names to confirm with
  the format-check skill). Then a distinct, stronger mark in the wing that wins over the
  ring and dot, and a label on the session row in the panel.
- **Why deferred:** needs per-agent format research; the strip shipped with the
  timing-based ring (`9fb13f95`).
- **Risk if wrong:** a false "needs you" is worse than none. A long-running tool call
  also has no result yet, so a missing result alone must never count as a prompt.
- **To close:** a session sitting at an approval prompt shows the new mark within one
  presence poll, for Claude and Codex, and a long tool run does not.

### Headless Codex and OpenCode CLI sessions disappear from live presence discovery
> **done** 2026-10-02 (`b7893c77`)

Headless Codex and OpenCode PID sets now reach discovery (`PresenceEngine.swift`
`headlessAgentPIDs`). Tests: `PresenceEngineTests` no-TTY admission, same-cwd join and
registry/process dedupe; `HeadlessAgentPresenceTests` app-bundle separation. Not
re-checked: the OpenCode live-token-total join beyond the exact-session test.

### Quota Meter v2 needs one immutable, end-to-end evidence contract
> **partial** · sev: high · urg: low · verified 2026-10-01
- **Review 2026-10-01:** The v5.2/v5.3 work shipped substantial safeguards: immutable price snapshots, manifest revisions, scoped account/window provenance, event deduplication, and incomplete-coverage rejection. The current Codex ledger still accepts token events and prices them during ingestion, while bootstrap persists aggregate dollars and provenance separately; there is no shared immutable priced-event record consumed by display, live calibration, and bootstrap. Recommendation: keep partial as one coordinated schema/migration project; do not split the remaining contract across independent fixes.
- **Evidence:** AgentSessions/CodexStatus/RunwayPriceTable.swift:135-147; AgentSessions/CodexStatus/WeeklyQuotaCalibration.swift:29-54,353-425; AgentSessions/CodexStatus/WeeklyQuotaBootstrap.swift:21-54,307-321; docs/CHANGELOG.md:122,135.

- **What:** replace the remaining parallel display, live-calibration and bootstrap pricing
  representations with one immutable priced-event contract. Each event must carry its model,
  request boundary, billing modifiers, event identity, quota-window identity, source/root
  provenance, coverage state and the exact price quote used to value it.
- **Where:** `RunwayPriceTable.swift`, `CodexRunwayModel.swift`,
  `ClaudeRunwayTokenActivityParser.swift`, `WeeklyQuotaCalibration.swift`, and
  `WeeklyQuotaBootstrap.swift`, plus the persisted calibration schema and migration tests.
- **Fix shape:** introduce provider-specific semantic price fingerprints; exact manifest aliases
  and fail-closed unknown modifiers; durable provider request IDs where available; explicit
  archive/root coverage manifests; bounded quota-quantization candidates; and v2 persistence
  scoped by provider, account, source family, root, limit identity, price fingerprint and
  algorithm revision. Display and both calibration paths must consume the same immutable quote.
- **Why deferred:** the 2026-09-08 correction closes the confirmed inflated-rate and denominator
  inconsistency without a persistence migration. V2 is one coordinated data-model, provenance
  and migration project; splitting it into isolated follow-ups would recreate the same
  cross-path disagreement under different types.
- **Risk if wrong:** an account/root switch, incomplete archive scan, price refresh, unknown
  billing modifier or reused request identity could admit stale or underpriced evidence and show
  a confident but false weekly rate. Ambiguous evidence must fail closed.
- **To close:** ship the v2 schema and migration with cross-provider request fixtures,
  source/root/coverage invalidation tests, bounded quantization tests, semantic-price migration
  tests, and preservation tests for 5h, weekly, token, dollar, cache, child-session, idle and
  stopped behavior. Record a full XCResult and exact test-name delta.

### Runway overflow "+X sessions" undercount (`withPendingRows`)
> **done** 2026-07-09

Shipped with the single-orphan promotion: `withPendingRows` now merges
`burnSummary.count + pendingIdentities.count`, burn summary keeping rate/deadline.
Test: `testRunwayPendingOverflowMergesWithBurnSummaryCount`.

### Runway "pause impact" projection is modeled but never displayed
> **open** · sev: low · urg: low · verified —

- **Where:** [CodexRunwayModel.swift](../AgentSessions/CodexStatus/CodexRunwayModel.swift) —
  `RunwayPauseImpactRow.deadline` / `.gainedSeconds`, the `RunwayDeadline` enum
  ([:11](../AgentSessions/CodexStatus/CodexRunwayModel.swift:11)), `deadline()`
  ([:512](../AgentSessions/CodexStatus/CodexRunwayModel.swift:512)), `gainedSeconds()`
  ([:521](../AgentSessions/CodexStatus/CodexRunwayModel.swift:521)),
  `minimumDisplayedGain`.
- **What:** The model computes, per session, "if you paused this, your quota would run
  out at X instead of Y — you'd gain N minutes" (`.afterReset` / `.runout(Date)` /
  `.noChange`). No view reads `.deadline` or `.gainedSeconds`; `runwayRow` renders only
  name + burn rate + load bar. The sole live consumer is the pressure-branch sort key
  `gainedSeconds` ([:447](../AgentSessions/CodexStatus/CodexRunwayModel.swift:447)); the
  values themselves are never shown.
- **Nature:** latent designed-but-unwired feature, **not a bug**. Cheap to leave.
- **Options:** (a) **surface** it — a small "→ reset" / "+Nm" badge in the row (answers
  "which session do I pause to survive to reset?"); (b) **trim** it — switch the sort to
  `normalizedRate` (already used by the after-reset branch) and delete
  deadline/gainedSeconds/`RunwayDeadline`/`minimumDisplayedGain`; (c) leave as-is.
- **Decision:** open — pending product call on whether the impact number is worth showing.

---

## QM / Runway (Claude)

### Every Claude cache write is billed at the 5-minute rate, but they are all 1-hour
> **done** 2026-08-31 (`c1dcb058`)

Filed and fixed same-day. The `$` view had understated Claude cost by 16.6% (182.9M local
cache-creation tokens, 100% 1-hour, billed at the 1.25x 5m rate instead of 2x). Now priced
by TTL from the `cache_creation` sub-object. Tests:
`testOneHourCacheWritesPriceAtDoubleInput`, `testFiveMinuteCacheWritesPriceAtTheFiveMinuteRate`,
`testFlatCacheCreationStillPricesWhenSubObjectAbsent`,
`testCacheCreationSubObjectReplacesFlatTotalRatherThanAddingToIt`, and
`testServedV2ManifestEqualsTheBundledTable` (renamed in `11c56516`) — which pins the two-copy trap this entry warned
about, and failed for real before `RunwayPriceTable.bundledJSON` was advanced to match
`docs/prices.json`.

### Fast mode doubles Opus rates and nothing reads `usage.speed`
> **done** 2026-08-31 (`c1dcb058`)

Filed latent (no local record ever carried `speed: "fast"`) and implemented same-day, so
the 2x on Opus 5 / Opus 4.8 is priced before anyone meets it on a bill. Reads the observed
`usage.speed` rather than the model name — the trap this entry flagged, since Opus 4.6
accepts `speed:"fast"` and then bills standard. Tests:
`testFastModePricesAtTheFastRateSet`, `testStandardSpeedIsUnchangedByFastModeSupport`,
`testBurstStraddlingASpeedSwitchPricesEachHalf`,
`testFastSpeedOnAModelWithoutFastRatesIsUnpriceable`, plus
`testCrossSessionClampPreservesTheSpeedTier` / `testPerPathClampPreservesTheSpeedTier` for
the clamp-rescaling paths. **Still unverified:** that Claude Code's `/fast` writes
`speed:"fast"` into the JSONL — the pricing is right either way, but nothing has yet
observed a real fast session locally.

### Model-scoped weekly limit is read and shown, but never picked as the bottleneck
> **partial** · sev: low · urg: low · verified 2026-08-28

- **Shipped 2026-08-28 (`0d99ee99`):** the `limits[]` array is decoded tolerantly, and the
  model-scoped weekly window reaches two surfaces — the menu-bar dropdown always names it
  under the Claude meters, and the Quota Meter shows it as an on-demand line under the
  Claude provider row once **70% or less remains**
  ([`ScopedWeeklyWindowVisibility`](../AgentSessions/Views/AgentCockpitHUDView.swift:3377),
  threshold pinned by `ScopedWeeklyWindowVisibilityTests` because "70% remaining" and
  "70% used" are opposite readings that both compile). Selection prefers the server's
  `is_active` flag and falls back to the most-consumed window
  ([ClaudeUsageNormalizer.swift:55](../AgentSessions/ClaudeStatus/ClaudeOAuth/ClaudeUsageNormalizer.swift:55));
  `seven_day_opus` remains the fallback for older payloads. Covered by 8 normalizer tests
  incl. live-shape fixtures with a `weekly_scoped` entry.
- **What is still open:** the compact HUD's bottleneck pick still compares only the two
  original windows —
  [AgentCockpitHUDView.swift:4707](../AgentSessions/Views/AgentCockpitHUDView.swift:4707),
  `entry.fiveHourLeft <= entry.weekLeft` — so a scoped window that is the *binding* one
  (server `is_active`, or lowest remaining) never becomes the headline figure. `Wk:` stays
  the all-models number at all times, by design for now.
- **Residual risk:** narrower than when this was filed. A user on a scoped cap now sees the
  number in the dropdown and, below 70% remaining, in the QM detail line — but the compact
  meter can still read comfortable while the scoped window is the one throttling them.
  Visible-but-not-headline, hence sev dropped med → low.
- **UI decision (owner, 2026-08-28)** supersedes the 2026-08-22 ruling for the compact HUD:
  no scoped row in the compact meter, no `Wk Fable: 10%` substitution, no setting. The
  2026-08-22 idea of swapping the compact figure when the scoped window binds is *not*
  currently wanted — reopen that only with fresh owner intent, not from this entry.
- **To close:** either (a) owner decides the compact meter should defer to `is_active` and
  the bottleneck pick learns about scoped windows, with a test proving a binding scoped
  window wins over both originals; or (b) owner confirms the current split is final and
  this collapses to a tombstone.

### Claude runway rows intermittently show tokens/hour instead of weekly-share in Weekly mode
> **done** 2026-08-31 (792161fed, v5.1.1)
Test: testEffectivePresentationMatrix, testWeeklyPresentationStaysWeeklyWithoutRecentTick, testWeeklyPresentationStaysWeeklyWithoutWeeklyWindow.

---

## Session List

### Hide a project from the session list
> **done** · 2026-11-23 · shipped in 7.0 via `70b35ab6` · `testHiddenProjectsPersistAndFilterExactRoots`

## Resume / Terminal Launch

### PR #89: qualify contributed Ghostty Resume support
> **open** · sev: low · urg: high · verified 2026-11-02

- **What:** [PR #89](https://github.com/jazzyalex/agent-sessions/pull/89) contributes Ghostty Resume for twelve agent adapters plus Codex. The owner authorized review, local fixes and qualification on 2026-11-02; this is not a released feature yet.
- **Where:** `AgentSessions/Resume/AgentTerminalLauncher.swift`, `AgentSessions/Views/UnifiedSessionsView.swift`, `AgentSessionsTests/TerminalKindTests.swift`.
- **Decision:** evaluate this contributed adapter. The [owner's reply on #88](https://github.com/jazzyalex/agent-sessions/issues/88#issuecomment-6550366758) welcomes a Ghostty contribution. This does not accept Kitty or WezTerm from #76, or include its duplicate-Resume guard.
- **Fix shape:** keep Ghostty's AppleScript wait off the main actor, prevent pipe backpressure, and retain compatibility guidance with underlying errors. Local fixes accompany the applied PR patch.
- **Validation 2026-11-02:** corrected local candidate is SHIP for Ghostty 1.4.0: Debug build passed; full suite 4,028 passed, 0 failed, 4 skipped (+10 tests). In-app Codex and Claude Resume passed with marker CLIs, including quoted binary/folder paths and a second Codex launch. Details and limits: [qualification report](reviews/2026-11-02-pr89-ghostty.md).
- **Why deferred:** local qualification is complete; the local fixes must accompany integration. The qualified implementation is committed locally; no push or GitHub PR merge has been made.
- **Risk if wrong:** Resume can hang the UI or report success without running in the intended folder. AppleScript support is required; 1.4.0 is the contributor's tested version, not a verified minimum.
- **To close:** qualify the integrated change, merge with contributor credit and record release evidence. Live-session focus and probing remain outside this PR.


### PR #76: take the duplicate-Resume guard, not the terminal adapters
> **open** · sev: low · urg: low · verified 2026-10-11

- **What:** [PR #76](https://github.com/jazzyalex/agent-sessions/pull/76) adds one shared
  Resume terminal preference and adapters for Ghostty, Kitty and WezTerm, and blocks a
  repeated Resume while a launch is pending.
- **Update 2026-11-02:** contributed Ghostty support is being evaluated separately in #89 (entry above); #76 remains scoped to its duplicate-Resume guard.
- **Decision 2026-10-11:** no per-terminal adapters. The copy-resume-command action already
  serves every terminal with no launch code to maintain. The author was told in the PR. The
  PR stays open for the duplicate-Resume guard only, with no date promised.
- **Where:** 26 files, +748 −11. The author reports 49 focused terminal tests passing after
  a rebase. The guard has not been read in the code yet.
- **To close:** review the duplicate-Resume guard alone, from a smaller PR if the author
  sends one, or lift it with credit. Then close #76.
- **Why deferred:** low priority by owner decision.
- **Risk if wrong:** a double-click on Resume can start two terminal launches.

### `runAppleScript` blocks the main thread for the Terminal / iTerm path
> **open** · sev: low · urg: low · verified 2026-08-04

- **Where:** [AgentTerminalLauncher.swift:189](../AgentSessions/Resume/AgentTerminalLauncher.swift:189)
  (`process.waitForExit()`) → [BoundedProcessWait.swift:9](../AgentSessions/Utilities/BoundedProcessWait.swift:9).
- **What:** `waitForExit` is a busy-poll — `while isRunning { Thread.sleep(0.1) }` on the
  *calling* thread, up to a 10 s deadline, then SIGTERM + 0.5 s grace + SIGKILL +
  `waitUntilExit()`. `runAppleScript` is `private static` inside the `@MainActor enum
  AgentTerminalLauncher`, so it inherits `@MainActor` and every Terminal.app / iTerm2
  resume runs that poll on the main thread. Typical osascript round-trip is under a
  second, so it is invisible in normal use; the visible case is the **first-ever
  Automation consent prompt** for Terminal.app, where osascript sits waiting on the user
  and the UI is pinned for up to the full 10.5 s.
- **Verified 2026-08-04:** read both functions; the `@MainActor` inheritance and the
  `Thread.sleep` loop are both real. Confirmed **pre-existing** — untouched by the async
  launcher change, which only altered the Warp path.
- **Secondary hazard in the same function:** `standardOutput`/`standardError` are set to
  `Pipe()`s that are only drained *after* `waitForExit` returns (stderr) or never at all
  (stdout). An osascript that wrote more than the ~64 KB pipe buffer would block on write
  while we block on exit — a deadlock that only breaks when the 10 s timeout kills it.
  Not reachable with the current fixed scripts, which emit nothing; it becomes reachable
  the moment someone adds a script that prints.
- **Why it is newly cheap:** the `*TerminalLaunching` chain became `async throws` in
  `d4280354` (so the Warp cold start could be awaited and reported). The Terminal/iTerm
  wrappers are now `async` functions that happen to contain no suspension point, so
  hopping the osascript run off the main actor is a local change — no signature churn.
- **To close:** wrap the `Process` run in `await Task.detached { … }.value` the way
  `CodexResumeCoordinator` already does for CLI probes, and drain both pipes concurrently
  with the wait (or set them to `FileHandle.nullDevice` if the output is genuinely
  unwanted).
- **Risk if wrong:** low blast radius, and the failure mode is the current one — a stalled
  UI, not incorrect behavior. The one thing to preserve is that the throw still carries
  osascript's stderr, which is what surfaces "Terminal got an error…" to the user.

## CLI / Automation

### Standalone Codex transcript export
> **open** · sev: low · urg: low · verified 2026-11-23

- **What:** one command a coding agent can call to export a readable transcript of one Codex session to Markdown while Agent Sessions is closed. The reporter clarified this use case before the issue was closed. [Issue #80](https://github.com/jazzyalex/agent-sessions/issues/80)
- **Where:** the app already formats Markdown in [TranscriptMarkdownExporter](../AgentSessions/Views/TranscriptPlainView.swift#L34). The closed Linux console draft shows how a standalone target could reuse the parser. [PR #77](https://github.com/jazzyalex/agent-sessions/pull/77)
- **Fix shape:** evaluate a single read-only export command with an explicit session ID or rollout path and an output destination. Reuse Codex parsing and the app's Markdown formatting.
- **Why deferred:** validate the one-session workflow against existing export tools before committing to command syntax or platform support.
- **Risk if wrong:** a partial export can look like a complete record of the session.
- **To close:** compare output with app export on plain, compressed, and paginated fixtures, and verify clear errors for missing or ambiguous sessions while the app is closed.
