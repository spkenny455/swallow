#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
scratch=$(mktemp -d /private/tmp/swallow-router-test.XXXXXX)
trap 'rm -rf "$scratch"' EXIT
export CODEX_HOME="$scratch"
python3 - <<'PY'
from pathlib import Path
import json, os, uuid
root = Path(os.environ["CODEX_HOME"])
thread = str(uuid.uuid4())
stamp = "2026-12-11T12:00:00.000Z"
rollout = root / "sessions/2026/12/11" / f"rollout-2026-12-11T12-00-00-{thread}.jsonl"
rollout.parent.mkdir(parents=True)
meta = dict(id=thread, timestamp=stamp, cwd=str(root), originator="swallow-fixture", cli_version="0.1.0", source="cli", model_provider="openai")
rollout.write_text(json.dumps(dict(timestamp=stamp, type="session_meta", payload=meta)) + "\n")
PY
# Initialize the isolated history index. The deliberately missing thread cannot execute.
codex queue --thread 00000000-0000-4000-8000-000000000001 --message fixture >/dev/null 2>&1 || true
# Internal reviews also have NULL agent_path. Use the same metadata as Desktop.
python3 - <<'REVIEW'
import os, sqlite3, uuid
from pathlib import Path
with sqlite3.connect(Path(os.environ["CODEX_HOME"]) / "state_5.sqlite") as db:
    db.row_factory = sqlite3.Row
    original = dict(db.execute("select * from threads limit 1").fetchone())
    review = dict(original, id=str(uuid.uuid4()), source='{"subagent":{"other":"guardian"}}',
                  thread_source="guardian_review", agent_path=None, title="Guardian review")
    keys = list(review)
    db.execute("insert into threads (" + ",".join(keys) + ") values (" + ",".join("?" for _ in keys) + ")", list(review.values()))
REVIEW
zprefix=$(./Scripts/zstd-prefix.sh)
swiftc -I Sources/CZstd -Xcc "-I$zprefix/include" "$zprefix/lib/libzstd.a" -module-cache-path build/module-cache \
        Sources/Capture/PrivateInput.swift Sources/Handoff/TrustedProviders.swift Sources/Agents/Usage.swift \
        Sources/Agents/ClaudeUsage.swift Sources/Agents/GrokStatus.swift Sources/Agents/ClaudeStatus.swift \
        Sources/Agents/Attention.swift Sources/Capture/ImageCrop.swift Sources/Capture/ScreenContext.swift \
        Sources/Handoff/ConversationRouter.swift Tests/ConversationRouteCheck.swift -o "$scratch/check"
"$scratch/check"
