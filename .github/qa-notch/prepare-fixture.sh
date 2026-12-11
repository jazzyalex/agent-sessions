#!/bin/bash
set -euo pipefail
fixture=$(cd "$(dirname "$0")" && pwd)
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
