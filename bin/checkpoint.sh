#!/usr/bin/env bash

# Runs at image build. Warms the one-JVM runner up on the track's exercises,
# saves the warm process with CRaC, then checks that a job restored from it
# passes and is fast. A checkpoint that restores slowly is made again.

set -euo pipefail

source /opt/test-runner/bin/jvm-options.sh

track_dir=/tmp/track
warmup_dir=/tmp/warmup-exercises
rounds="${WARMUP_ROUNDS:-3}"
max_ms="${CHECKPOINT_MAX_MS:-2500}"

# Each of the track's exercises as a student would submit it, with the example
# solution in place of the stub.
assemble_warmup() {
    rm -rf "${warmup_dir}"
    local exercise config target
    for exercise in "${track_dir}"/concept/* "${track_dir}"/practice/*; do
        config="${exercise}/.meta/config.json"
        target="${warmup_dir}/$(basename "${exercise}")"
        mkdir -p "${target}"
        cp -R "${exercise}/src" "${target}/"
        cp "${exercise}/$(jq -r '(.files.example // .files.exemplar)[0]' "${config}")" \
            "${target}/$(jq -r '.files.solution[0]' "${config}")"

        # The untouched stub too: some don't compile, so this warms up the reporting of errors.
        mkdir -p "${target}-stub" && cp -R "${exercise}/src" "${target}-stub/"
    done
}

restored_run_ms() {
    rm -rf /tmp/verify
    cp -R "${warmup_dir}/bob" /tmp/verify
    local start end
    start=$(date +%s%N)
    local output
    output=$(/opt/test-runner/bin/run.sh bob /tmp/verify /tmp/verify)
    end=$(date +%s%N)
    grep -q 'mode=checkpoint' <<< "${output}" || { echo "A run of bob did not use the checkpoint: ${output}" >&2; exit 1; }
    jq -e '.status == "pass"' /tmp/verify/results.json > /dev/null || { echo "A restored run of bob did not pass." >&2; exit 1; }
    echo $(( (end - start) / 1000000 ))
}

assemble_warmup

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
        rm -rf /tmp/verify /tmp/exercise "${warmup_dir}"
        exit 0
    fi
done

echo "Three checkpoints in a row restored slowly." >&2
exit 1
