#!/bin/sh
# =============================================================================
# Launches ROCK_WORKERS engine processes that share TCP :8080 via SO_REUSEPORT.
# Worker 0 starts first: it owns boot recovery, cluster.idx and UDP :8081.
# Runs strictly inside the container (see AGENTS.md).
# =============================================================================
set -u

N=${ROCK_WORKERS:-4}
PIDS=""

start_worker() {
    ROCK_WORKER_ID=$1 /app/micro-pubsub &
    PIDS="$PIDS $!"
}

start_worker 0

# Wait for Worker 0 readiness before siblings join (recovery + cluster.idx).
i=0
while [ $i -lt 100 ]; do
    if wget -q -O /dev/null http://127.0.0.1:8080/ready 2>/dev/null; then
        break
    fi
    i=$((i + 1))
    sleep 0.1
done

i=1
while [ $i -lt "$N" ]; do
    start_worker "$i"
    i=$((i + 1))
done

trap 'kill -TERM $PIDS 2>/dev/null' TERM INT
wait
