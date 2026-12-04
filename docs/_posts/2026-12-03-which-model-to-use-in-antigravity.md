---
layout: post
title: "Hydrogen, Neon or Carbon: which Gemini is the big one?"
subtitle: "Carbon. Think gas, heavier gas, solid: the denser the element, the bigger the model. Here’s when each one is worth picking in Antigravity."
seo_title: "Which Model to Use in Antigravity: Hydrogen, Neon or Carbon"
description: "Hydrogen, Neon or Carbon: which Gemini 4 model is the big one, and when to pick each in Antigravity. Prompts to paste, plan prices and limits."
date: 2026-12-03
published: true
title_card:
  - { number: 1, symbol: H, name: Hydrogen, note: "Small and fast", size: 1, color: "#c9e6db" }
  - { number: 10, symbol: Ne, name: Neon, note: "The middle one", size: 2, color: "#f0cf9c" }
  - { number: 6, symbol: C, name: Carbon, note: "The big one", size: 3, color: "#cbd7e5" }
image:
  path: /assets/antigravity-gemini-model-guide.png
  width: 1200
  height: 630
  alt: "Hydrogen, Neon or Carbon: which Gemini is the big one? Three element tiles sized small, middle and big."
summary: >-
  Carbon is the big one. Gas, heavier gas, solid: that’s the order of the
  Gemini 4 models. Here’s which to pick for the job in front of you, with
  prompts to paste and what each plan covers.
---

The Gemini 4 names don’t sort themselves. Hydrogen is element 1, Neon is element 10 and Carbon is element 6, and that is not the order of the models. From smallest to biggest it runs **Hydrogen, Neon, Carbon**.

The way I remember it: a light gas, a heavier gas, a solid. The denser the element, the bigger the model. Going by Google’s API prices, it also costs more per answer.

**Pick Hydrogen and stay on it until it gets stuck. Switch to Neon when something is broken and you can’t say why. Use Carbon to plan before you build something big.**

| Model | Size | Pick it when | Terminal-Bench 4.1 | First plan that includes it |
| --- | --- | --- | --- | --- |
| Gemini 4 Hydrogen | Small | You can say what you want: a page, a feature, a bug you can see | 56.4% | Free |
| Gemini 4 Neon | Middle | Something broke and you don’t know why | 61.2% | Google AI Pro, $19.99/month |
| Gemini 4 Carbon | Big | You’re about to build something big and want a plan first | 64.5% | Google AI Pro, $19.99/month |

Scores are from the leaderboard on December 3, 2026, with Hydrogen and Carbon at High thinking and Neon at Extra High. Plans are US individual plans.

Small doesn’t mean weak. On that leaderboard Hydrogen, the free one, sits one row under Fable 5.1 in Claude Code (57.6%) and above Opus 5 (53.3%), with overlapping error bars. Carbon is 1.3 points under Opus 5.5 and Fable 5.2, the best Claude entries at 65.8%. [Terminal-Bench leaderboard](https://www.tbench.ai/)

<figure class="post-figure">
<div class="viz-root" style="--viz-ink:#0b0b0b; --viz-ink2:#52514e; --viz-muted:#898781; --viz-grid:#e1e0d9; --viz-axis:#c3c2b7; --viz-surface:#fbfbfd; --viz-box:#f0efec; --viz-accent:#2a78d6; --viz-h:#1baf7a; --viz-ne:#eb6834; --viz-c:#2a78d6; --viz-other:#898781;">
<style>
@media (prefers-color-scheme: dark) {
  .viz-root { --viz-ink:#ffffff !important; --viz-ink2:#c3c2b7 !important; --viz-muted:#898781 !important; --viz-grid:#2c2c2a !important; --viz-axis:#383835 !important; --viz-surface:#000000 !important; --viz-box:#1c1c1e !important; --viz-accent:#3987e5 !important; --viz-h:#199e70 !important; --viz-ne:#d95926 !important; --viz-c:#3987e5 !important; --viz-other:#898781 !important; }
}
.viz-root svg { max-width: 720px; width: 100%; height: auto; display: block; margin: 0 auto; }
.viz-root text { font-family: system-ui, -apple-system, "Segoe UI", sans-serif; }
.viz-root .pt:hover circle.dot { stroke: var(--viz-ink); }
</style>
<svg viewBox="0 0 720 400" role="img" aria-label="Scatter chart of Terminal-Bench 4.1 score against the cost of the benchmark run, December 3, 2026. Gemini 4 in Antigravity CLI: Hydrogen 56.4% at $0.8k, Neon 61.2% at $1.9k, Carbon 64.5% at $1.4k. Claude in Claude Code: Opus 5 53.3% at $6.1k, Fable 5.1 57.6% at $4.9k, Sonnet 5.5 63.9% at $7.3k, Opus 5.5 65.8% at $4.7k, Fable 5.2 65.8% at $16.5k.">
  <text x="12" y="22" font-size="14" font-weight="600" fill="var(--viz-ink)">Tasks solved against the cost of the benchmark run</text>
  <g font-size="11.5" fill="var(--viz-ink2)">
    <circle cx="18" cy="38" r="5" fill="var(--viz-h)"/><circle cx="30" cy="38" r="5" fill="var(--viz-ne)"/><circle cx="42" cy="38" r="5" fill="var(--viz-c)"/>
    <text x="54" y="42">Gemini 4 in Antigravity CLI</text>
    <circle cx="228" cy="38" r="5" fill="var(--viz-other)"/>
    <text x="240" y="42">Claude in Claude Code</text>
    <line x1="392" y1="31" x2="392" y2="45" stroke="var(--viz-muted)" stroke-width="1.5"/>
    <text x="402" y="42">95% confidence interval</text>
  </g>
  <g stroke="var(--viz-grid)" stroke-width="1">
    <line x1="64" y1="56" x2="690" y2="56"/><line x1="64" y1="127" x2="690" y2="127"/><line x1="64" y1="198" x2="690" y2="198"/><line x1="64" y1="269" x2="690" y2="269"/>
  </g>
  <line x1="64" y1="340" x2="690" y2="340" stroke="var(--viz-axis)" stroke-width="1"/>
  <g font-size="11.5" fill="var(--viz-muted)" text-anchor="end">
    <text x="56" y="60">70%</text><text x="56" y="131">65%</text><text x="56" y="202">60%</text><text x="56" y="273">55%</text><text x="56" y="344">50%</text>
  </g>
  <g font-size="11.5" fill="var(--viz-muted)" text-anchor="middle">
    <text x="64" y="358">$0</text><text x="237.9" y="358">$5k</text><text x="411.8" y="358">$10k</text><text x="585.7" y="358">$15k</text>
    <text x="377" y="384" fill="var(--viz-ink2)">Cost Terminal-Bench lists for the full run (left is cheaper)</text>
  </g>
  <g stroke="var(--viz-muted)" stroke-width="1.5" opacity="0.7">
    <line x1="91.8" y1="206.5" x2="91.8" y2="291.7"/><line x1="130.1" y1="141.2" x2="130.1" y2="220.8"/><line x1="112.7" y1="88.7" x2="112.7" y2="179.5"/>
    <line x1="227.5" y1="71.6" x2="227.5" y2="159.6"/><line x1="637.8" y1="75.8" x2="637.8" y2="155.4"/><line x1="317.9" y1="100" x2="317.9" y2="185.2"/>
    <line x1="234.4" y1="185.2" x2="234.4" y2="279"/><line x1="276.1" y1="249.1" x2="276.1" y2="337.1"/>
  </g>
  <g stroke="var(--viz-surface)" stroke-width="2">
    <g class="pt"><title>Opus 5.5 (max) in Claude Code: 65.8% ± 3.1, $4.7k</title><circle cx="227.5" cy="115.6" r="14" fill="transparent" stroke="none"/><circle class="dot" cx="227.5" cy="115.6" r="6" fill="var(--viz-other)"/></g>
    <g class="pt"><title>Fable 5.2 (max) in Claude Code: 65.8% ± 2.8, $16.5k</title><circle cx="637.8" cy="115.6" r="14" fill="transparent" stroke="none"/><circle class="dot" cx="637.8" cy="115.6" r="6" fill="var(--viz-other)"/></g>
    <g class="pt"><title>Sonnet 5.5 (max) in Claude Code: 63.9% ± 3.0, $7.3k</title><circle cx="317.9" cy="142.6" r="14" fill="transparent" stroke="none"/><circle class="dot" cx="317.9" cy="142.6" r="6" fill="var(--viz-other)"/></g>
    <g class="pt"><title>Fable 5.1 (xhigh) in Claude Code: 57.6% ± 3.3, $4.9k</title><circle cx="234.4" cy="232.1" r="14" fill="transparent" stroke="none"/><circle class="dot" cx="234.4" cy="232.1" r="6" fill="var(--viz-other)"/></g>
    <g class="pt"><title>Opus 5 (xhigh) in Claude Code: 53.3% ± 3.1, $6.1k</title><circle cx="276.1" cy="293.1" r="14" fill="transparent" stroke="none"/><circle class="dot" cx="276.1" cy="293.1" r="6" fill="var(--viz-other)"/></g>
    <g class="pt"><title>Gemini 4 Hydrogen (high) in Antigravity CLI: 56.4% ± 3.0, $0.8k</title><circle cx="91.8" cy="249.1" r="14" fill="transparent" stroke="none"/><circle class="dot" cx="91.8" cy="249.1" r="7" fill="var(--viz-h)"/></g>
    <g class="pt"><title>Gemini 4 Neon (xhigh) in Antigravity CLI: 61.2% ± 2.8, $1.9k</title><circle cx="130.1" cy="181" r="14" fill="transparent" stroke="none"/><circle class="dot" cx="130.1" cy="181" r="7" fill="var(--viz-ne)"/></g>
    <g class="pt"><title>Gemini 4 Carbon (high) in Antigravity CLI: 64.5% ± 3.2, $1.4k</title><circle cx="112.7" cy="134.1" r="14" fill="transparent" stroke="none"/><circle class="dot" cx="112.7" cy="134.1" r="7" fill="var(--viz-c)"/></g>
  </g>
  <g font-size="12.5" font-weight="600" fill="var(--viz-ink)">
    <text x="104" y="253.5">Hydrogen</text><text x="142" y="185.5">Neon</text><text x="124" y="131">Carbon</text>
  </g>
  <g font-size="11.5" fill="var(--viz-ink2)">
    <text x="238" y="119.6">Opus 5.5</text><text x="627" y="119.6" text-anchor="end">Fable 5.2</text><text x="328" y="146.6">Sonnet 5.5</text><text x="245" y="236.1">Fable 5.1</text><text x="287" y="297.1">Opus 5</text>
  </g>
</svg>
</div>
  <figcaption>Up is better, left is cheaper. The three Gemini 4 models sit in the top-left corner. Carbon and Fable 5.2 are 1.3 points apart, at $1.4k and $16.5k for the run. Scores and costs are from the leaderboard on December 3, 2026. Hover a point for its figures.</figcaption>
</figure>

## Where do I pick the model in Antigravity?

In the desktop app, open the model selector under the prompt box. Each model also has a thinking level: Low, Medium, High, and Extra on the models that support it. Higher levels think longer, and longer work uses more of your allowance. Medium is a sensible place to start.

Free and Google AI Plus accounts start on Hydrogen. On plans that include Neon, new conversations start on Neon unless you’ve already chosen something else. So if you pay for Pro and never opened the selector, you’ve been using the middle model for everything. [Antigravity model guide](https://antigravity.google/docs/models)

## Hydrogen: when you can say what you want

Most building is this. You know what the page should do, or you can point at the bug. Tell Hydrogen what done looks like and how you’ll check it.

```text
Add a dark mode toggle to the settings page. Save the choice so it
survives a reload. When you finish, list the files you changed and tell
me how to check it myself.
```

The last sentence matters. An agent can make a problem disappear without fixing it, such as hiding a duplicate row and leaving the duplicate in your data. Asking what changed, and then trying it in the running app, catches most of that.

## Neon: when it broke and you don’t know why

The sign is a loop. You describe the bug, the agent patches something, the bug comes back, and you’re five messages in. Stop asking for fixes. Ask Neon for a diagnosis and nothing else.

```text
After I reload the page, the same item shows up twice in the list.
Don't change any code yet. Find out why it happens, show me the lines
responsible, and explain it in plain words.
```

Once you have the cause, switch back to Hydrogen and tell it to make that fix. One clear diagnosis costs less than thirty turns of guessing, in your time and in quota.

## Carbon: plan before you build something big

Carbon earns its place before the code exists. Adding accounts, payments or sync to an app that already has users is where a wrong first step is expensive to undo.

```text
I want to add user accounts and sync to this app. Before writing any
code, give me a step-by-step plan: what to build first, what could lose
my users' data, and how I would undo each step.
```

Read the plan, push back on anything you don’t follow, then hand the steps to Hydrogen one at a time. Google positions Carbon for long-running work and complex reasoning. [Google’s Antigravity engineering overview](https://blog.google/innovation-and-ai/technology/developers-tools/google-antigravity-varun-mohan/)

## Can Antigravity switch models for me?

Yes, on Google AI Pro and Ultra. Pick **Orchestrator** in the model selector. It plans with Neon and hands the editing, builds and tests to Hydrogen, passing control back when something unexpected happens. To change either role, open **Settings → Models → Orchestrator Settings**. For a small change you can already describe, plain Hydrogen is quicker. [Antigravity model guide](https://antigravity.google/docs/models#orchestrator)

## When should I choose Claude over Gemini in Antigravity?

Paid Google AI Pro and Ultra also include Claude Sonnet 5.5 and Opus 5.5 with thinking. They draw on a separate balance from the Gemini models, so using them doesn’t eat your Gemini allowance.

I’d use them for a second opinion. Give Claude the same question you gave Gemini, without showing it Gemini’s answer. Two models that point at the same line on their own tell you more than one model agreeing with the other.

## Is the free plan enough?

**For trying it on real work, yes. Free gets you Hydrogen, the model that scored next to Fable 5.1.** These are the US individual plans as of December 3, 2026.

| Plan | What you get |
| --- | --- |
| Free ($0) or Google AI Plus ($4.99/month) | Hydrogen, with an allowance that refreshes weekly. |
| Google AI Pro ($19.99/month or $199.99/year) | Hydrogen, Neon and Carbon, plus Claude and Orchestrator. The allowance refreshes every five hours until you reach a weekly limit. |
| Google AI Ultra 5x ($99.99/month) or Ultra 20x ($199.99/month) | The same models with limits advertised at 5× or 20× Pro. |

The Pro row means a paid subscription. A standard Pro trial has lower limits and fewer models, so check the selector on the account you’ll actually use. I’d pay for Pro the first time a bug sends you looking for Neon, and for Ultra only after hitting Pro’s limits in an ordinary week. [Antigravity plans and limits](https://antigravity.google/docs/plans) · [Google’s US subscription table](https://gemini.google/us/subscriptions/) · [Google One US pricing](https://one.google.com/about/google-ai-plans/)

## What happens when I hit the limit?

On Pro, the allowance refills every five hours. That stops once you reach the weekly limit, and then you wait for the weekly reset.

<figure class="post-figure">
<div class="viz-root" style="--viz-ink:#0b0b0b; --viz-ink2:#52514e; --viz-muted:#898781; --viz-grid:#e1e0d9; --viz-axis:#c3c2b7; --viz-surface:#fbfbfd; --viz-box:#f0efec; --viz-accent:#2a78d6;">
<svg viewBox="0 0 720 196" role="img" aria-label="Schematic of a week on Google AI Pro. The allowance drains and refills every five hours several times. After the weekly limit is reached it stays empty, with no refills, until the weekly reset.">
  <text x="12" y="20" font-size="14" font-weight="600" fill="var(--viz-ink)">One week on Google AI Pro</text>
  <rect x="430" y="62" width="200" height="98" fill="var(--viz-box)"/>
  <line x1="40" y1="160" x2="700" y2="160" stroke="var(--viz-axis)" stroke-width="1"/>
  <g stroke="var(--viz-muted)" stroke-width="1" stroke-dasharray="3 3">
    <line x1="430" y1="52" x2="430" y2="160"/><line x1="630" y1="52" x2="630" y2="160"/>
  </g>
  <path d="M40,64 L118,140 L118,64 L196,122 L196,64 L274,148 L274,64 L352,128 L352,64 L430,160 L630,160 L630,64 L700,118" fill="none" stroke="var(--viz-accent)" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/>
  <g font-size="11.5" fill="var(--viz-ink2)" text-anchor="middle">
    <text x="196" y="46">refills every 5 hours</text>
    <text x="430" y="46">weekly limit reached</text>
    <text x="630" y="46">weekly reset</text>
    <text x="530" y="102">no refills here</text>
    <text x="530" y="120">Overages “Always”</text>
    <text x="530" y="136">spends credits instead</text>
  </g>
  <g font-size="11.5" fill="var(--viz-muted)">
    <text x="40" y="180">allowance left</text>
    <text x="700" y="180" text-anchor="end">time →</text>
  </g>
</svg>
</div>
  <figcaption>A sketch, not to scale. The five-hour refills stop at the weekly limit, and nothing comes back until the weekly reset.</figcaption>
</figure>

Whether you can be charged more depends on one setting, **AI Credit Overages**. Set it to **Never** and Antigravity waits for the refresh. Set it to **Always** and it spends purchased or promotional AI credits once the allowance runs out, then switches back when the allowance returns. If $19.99 is meant to be your ceiling, check that it says Never. [Antigravity plan rules](https://antigravity.google/docs/plans) · [Google One credit top-ups](https://support.google.com/googleone/answer/17103110?hl=en)

## How much quota does one message use?

Google doesn’t publish a number. Its plans page says only that limits track how much work the agent does. So I measured one.

On December 3, 2026 I sent a single small message to Neon at Medium in Antigravity CLI, with no tools and a fixed reply. The Gemini five-hour balance fell by **0.084 percentage points** and the weekly balance by **0.021 points**. That works out to about **1,190 small messages in a five-hour window** and about 4,760 in a week.

Real work costs more than that. The test message used 7,398 input tokens, 11,974 cached tokens and 79 output tokens. A request that makes the agent read half your project and rewrite three files uses many times as much. Treat 1,190 as the ceiling for small talk, and expect far fewer turns of real building.

API prices are the best public hint at how the models compare. A million output tokens cost $7.50 on Hydrogen, $15 on Neon and $20 on Carbon. If quota follows cost, one short Carbon plan can still use less than four failed Hydrogen attempts. [Gemini API prices](https://aistudio.google.com/docs/pricing)

## Can I use it from the terminal?

Yes. On macOS or Linux, install Antigravity CLI with one line.

```sh
curl -fsSL https://antigravity.google/cli/install.sh | bash
```

Run `agy` once to sign in. `agy models` lists what your account can pick, `/model` opens the picker inside a session, and `agy usage` shows your balances. [Antigravity CLI setup](https://antigravity.google/docs/getting-started?tab=cli)

`agy usage` tells you which balance is running low. It doesn’t tell you which session spent it.

## How do I see which Antigravity session is using my quota?

Agent Sessions supports Antigravity on the Mac. It reads the transcripts Antigravity already saves on disk. [Where Antigravity CLI keeps its history]({{ '/guides/antigravity-cli-local-history.html' | relative_url }}) Open a conversation in the main window to read the transcript and see the model, the recorded tokens and the estimated cost at API rates. [What an API-rate estimate can tell you]({{ site.baseurl }}{% post_url 2026-11-23-what-a-week-of-agent-work-would-cost %})

<figure class="post-figure post-figure-wide">
  <a href="{{ '/assets/antigravity-main-window-search.webp' | relative_url }}"><img src="{{ '/assets/antigravity-main-window-search.webp' | relative_url }}" width="2200" height="1477" loading="lazy" alt="Agent Sessions main window. A search for hydrogen lists sessions from Antigravity, Codex and OpenCode on the left. The open Antigravity session on the right highlights Hydrogen inside a web-search tool call."></a>
  <figcaption>One search for “hydrogen” across every agent on this Mac. The list on the left mixes Antigravity, Codex and OpenCode sessions, each with its project and a matching excerpt. The Antigravity session on the right shows the actual web search the agent ran.</figcaption>
</figure>

Agent Sessions 8 adds Antigravity to the Quota Meter as a preview. Turn on **Settings → Usage Tracking → Enable Antigravity tracking**. The meter groups active CLI sessions under **Gemini** or **Other**, next to each balance and its reset time. Each session shows how fast it is spending, in tokens per hour, estimated API dollars per hour, or weekly quota points per hour. At a steady 8% per hour, another 15 minutes costs about two points of the week. [How the burn-rate estimate works]({{ site.baseurl }}{% post_url 2026-07-09-quota-meter-burn-rate %})

<figure class="post-figure">
  <video controls playsinline preload="none" poster="{{ '/assets/agy-quota-meter-full.webp' | relative_url }}" width="934" height="636" aria-label="The Quota Meter with Codex and Claude above two Antigravity pools, each with an active CLI session and its estimated weekly quota burn rate">
    <source src="{{ '/assets/agy-quota-meter-full.mp4' | relative_url }}" type="video/mp4">
    <a href="{{ '/assets/agy-quota-meter-full.mp4' | relative_url }}">Watch the Quota Meter recording</a>.
  </video>
  <figcaption>The whole Quota Meter. Codex and Claude sit above the two Antigravity pools. Hydrogen is running at about 0.4 weekly percentage points per hour in the Gemini pool. In the Other pool, Sonnet moves from about 8.1 to 7.8. On the same plan in the same hour, Sonnet is draining its pool about twenty times faster.</figcaption>
</figure>

Agent Sessions is free, open source and local-only. [Try Agent Sessions for macOS]({{ '/' | relative_url }})
