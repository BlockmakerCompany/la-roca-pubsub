#!/bin/bash
# =============================================================================
# Concrete Grid acceptance suite (Epic 5).
#
# Builds the engine test image once, then runs every T-number. Host processes
# are short-lived drivers only; every engine runs inside Docker Compose under
# the deterministic project name `laroca-test`.
# =============================================================================
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

GREEN='\033[0;32m'; RED='\033[0;31m'; BOLD='\033[1m'; NC='\033[0m'
export ENGINE_IMAGE="${ENGINE_IMAGE:-la-roca-pubsub:2.1.0-test}"

echo -e "${BOLD}Building engine test image...${NC}"
docker build -q -t "$ENGINE_IMAGE" . >/dev/null || exit 1

STATUS=0
python3 tests/concrete_grid/test_slab_partition_guard.py || STATUS=1
python3 tests/concrete_grid/test_owner_block_telemetry.py || STATUS=1
bash tests/concrete_grid/test_fast_drain_sigterm.sh || STATUS=1
python3 tests/concrete_grid/test_pressure_routing.py || STATUS=1
bash tests/concrete_grid/test_zero_dns_autodiscovery.sh || STATUS=1
python3 tests/concrete_grid/test_hard_crash_stale_eviction.py || STATUS=1

if [ $STATUS -ne 0 ]; then
    echo -e "${RED}  Concrete Grid suite FAILED${NC}"
    exit 1
fi
echo -e "${GREEN}  ✅ Concrete Grid suite is green${NC}"
