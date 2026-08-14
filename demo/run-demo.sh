#!/usr/bin/env bash
set -euo pipefail

demo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$demo_root"

echo "=== AFVM demo: interactive policy authoring and live-quote simulation ==="
node --experimental-strip-types demo/tui.ts

echo
echo "=== AFVM demo: deterministic execution and rollback ==="
HTTP_PROXY= HTTPS_PROXY= ALL_PROXY= forge test --offline \
  --match-path test/demo/AFVMDemo.t.sol \
  --match-test 'testDemo_' -vv
