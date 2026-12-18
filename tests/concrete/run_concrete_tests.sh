#!/bin/bash
# =============================================================================
# Concrete Bridge acceptance suite (Epic 3).
#
# Builds the engine test images once, then runs every T-number. Unit tests
# (if any) run in the foreground on the host; every engine process runs inside
# Docker Compose under the deterministic project name `laroca-test`.
# =============================================================================
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

GREEN='\033[0;32m'; RED='\033[0;31m'; BOLD='\033[1m'; NC='\033[0m'
export ENGINE_IMAGE="${ENGINE_IMAGE:-la-roca-pubsub:2.1.0-test}"
export ENGINE_STRACE_IMAGE="${ENGINE_STRACE_IMAGE:-la-roca-pubsub:2.1.0-strace}"

echo -e "${BOLD}Building engine test images...${NC}"
docker build -q -t "$ENGINE_IMAGE" . >/dev/null || exit 1
docker build -q -f tests/concrete/Dockerfile.strace -t "$ENGINE_STRACE_IMAGE" . >/dev/null || exit 1

bash tests/concrete/test_concrete_bootstrap.sh
STATUS=$?
bash tests/concrete/test_concrete_egress.sh || STATUS=1
bash tests/concrete/test_concrete_state.sh || STATUS=1
bash tests/concrete/test_concrete_ingress.sh || STATUS=1

if [ $STATUS -ne 0 ]; then
    echo -e "${RED}  Concrete Bridge suite FAILED${NC}"
    exit 1
fi
echo -e "${GREEN}  ✅ Concrete Bridge suite is green${NC}"
