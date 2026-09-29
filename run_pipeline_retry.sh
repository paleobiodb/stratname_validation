#!/usr/bin/env bash
# Written by Claude, under the guidance of Michael McClennen.
# Auto-retry wrapper for run_pipeline.pl. Memory on this host is tight enough
# (Ollama alone can reach ~10GB/11GB) that the pipeline sometimes gets killed
# by an out-of-memory condition -- not a bug in the pipeline itself.
# run_pipeline.pl is fully resumable via its own checkpoint file, so on any
# non-zero exit this just waits a bit and retries, until run_pipeline.pl
# itself finishes the whole input and exits 0, or --max-retries is hit.
#
#   ./run_pipeline_retry.sh [run_pipeline.pl args...]
#   RETRY_DELAY=30 MAX_RETRIES=500 ./run_pipeline_retry.sh --sample-per-country 2 ...
#
# All arguments are passed straight through to run_pipeline.pl. Redirect this
# wrapper's own output (not run_pipeline.pl's) to your log file -- it prints a
# short marker between attempts alongside whatever run_pipeline.pl itself prints.
set -uo pipefail

RETRY_DELAY=${RETRY_DELAY:-30}
MAX_RETRIES=${MAX_RETRIES:-1000}
cd "$(dirname "$0")"

attempt=0
while true; do
  attempt=$((attempt + 1))
  echo "=== [retry wrapper] attempt $attempt: $(date) ==="
  perl run_pipeline.pl "$@"
  status=$?
  if [ $status -eq 0 ]; then
    echo "=== [retry wrapper] finished successfully on attempt $attempt ==="
    exit 0
  fi
  echo "=== [retry wrapper] attempt $attempt exited with status $status ==="
  if [ $attempt -ge "$MAX_RETRIES" ]; then
    echo "=== [retry wrapper] giving up after $MAX_RETRIES attempts ==="
    exit 1
  fi
  echo "=== [retry wrapper] waiting ${RETRY_DELAY}s before retrying ==="
  sleep "$RETRY_DELAY"
done
