#!/bin/bash
set -euo pipefail
fixture=$(cd "$(dirname "$0")" && pwd)
bundle="$1"
app="$bundle/Contents/MacOS/AgentSessions"
profile="$fixture/profile"
mkdir -p "$profile/Library/Preferences" "$profile/.local/share" "$profile/.config"
chmod +x "$fixture/agy"
python3 - "$fixture" <<'PY'
import datetime,json,pathlib,sys
root=pathlib.Path(sys.argv[1])
now=datetime.datetime.now(datetime.timezone.utc)
groups=[]
for name, fractions in (("Gemini", (0.76, 0.62)), ("Claude/GPT", (0.54, 0.38))):
    buckets=[]
    for label, duration, fraction in zip(("5h","weekly"), (datetime.timedelta(hours=4),datetime.timedelta(days=5)), fractions):
        buckets.append(dict(id=f"{name}-{label}", window=label, remaining_fraction=fraction, reset_time=(now+duration).isoformat()))
    groups.append(dict(name=name,buckets=buckets))
payload=dict(status="SUCCESS", num_turns=0, usage={"total_tokens":0}, command={"name":"usage","data":{"groups":groups}})
(root/"quota-fixture.json").write_text(json.dumps(payload))
PY
xcrun clang -dynamiclib -fobjc-arc -fblocks -framework AppKit -Wno-deprecated-declarations "$fixture/notch.m" -o "$fixture/notch.dylib"
sw_vers
exec /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    CFFIXED_USER_HOME="$profile" XDG_CONFIG_HOME="$profile/.config" XDG_DATA_HOME="$profile/.local/share" \
    NOTCH_QA_DIR="$fixture" DYLD_INSERT_LIBRARIES="$fixture/notch.dylib" \
    "$app" -QuotaMeterPlacement menuBar -DidSeedEnabledAgents_v1 YES -OnboardingFullTourCompleted YES \
    -SUEnableAutomaticChecks NO -SUAutomaticallyUpdate NO -UsageDisplayMode left \
    -AgentEnabledAntigravity YES -AntigravityUsageEnabled YES -AntigravityCLIBinaryOverride "$fixture/agy" \
    -AgentEnabledCodex YES -CodexUsageEnabled YES -CodexAllowStatusProbe NO \
    -ClaudeUsageEnabled NO -OpenCodeGoUsageEnabled NO
