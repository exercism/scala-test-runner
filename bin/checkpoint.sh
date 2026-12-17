#!/usr/bin/env bash

# Runs at image build. Warms the one-JVM runner up on the track's exercises,
# saves the warm process with CRaC, then checks that a job restored from it
# passes and is fast. A checkpoint that restores slowly is made again.

set -euo pipefail

source /opt/test-runner/bin/jvm-options.sh

warmup_dir=/opt/test-runner/warmup
rounds="${WARMUP_ROUNDS:-3}"
max_ms="${CHECKPOINT_MAX_MS:-2500}"

restored_run_ms() {
    rm -rf /tmp/verify
    cp -R "${warmup_dir}/bob" /tmp/verify
    local start end
    start=$(date +%s%N)
    /opt/test-runner/bin/run.sh bob /tmp/verify /tmp/verify > /dev/null
    end=$(date +%s%N)
    grep -q '"status":"pass"' /tmp/verify/results.json || { echo "A restored run of bob did not pass." >&2; exit 1; }
    echo $(( (end - start) / 1000000 ))
}

for attempt in 1 2 3; do
    rm -rf "${checkpoint_dir}"
    # The JVM is killed once the checkpoint is written, so it never exits cleanly.
    # Generic CPU features let the checkpoint restore on any x86-64 machine.
    java -XX:CRaCCheckpointTo="${checkpoint_dir}" -XX:CPUFeatures=generic "${fast_run_options[@]}" \
        FastRunCheckpoint "${warmup_dir}" "${rounds}" || true
    [ -f "${checkpoint_dir}/core.img" ] || { echo "No checkpoint was written." >&2; exit 1; }
    # Any user may run the container, so any user must be able to read the checkpoint.
    chmod -R a+rX "${checkpoint_dir}"
    restored_run_ms > /dev/null
    ms=$(restored_run_ms)
    echo "checkpoint: a restored run of bob took ${ms} ms"
    if [ "${ms}" -lt "${max_ms}" ]; then
        rm -rf /tmp/verify /tmp/exercise
        exit 0
    fi
done

echo "Three checkpoints in a row restored slowly." >&2
exit 1
