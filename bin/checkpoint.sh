#!/usr/bin/env bash

# The Docker build runs this script, so that each student's run can start from a
# JVM that is already warm.
#
# First, we start a JVM and run the track's exercises through it to warm it up.
# Then we use CRaC to save that JVM to disk, which is called a checkpoint.
# Finally, we run Bob from the checkpoint, to check that it passes and is fast.
#
# If the run is slow, we make a new checkpoint. After three slow ones, the build fails.

set -euo pipefail

source /opt/test-runner/bin/jvm-options.sh

track_dir=/tmp/track
warmup_dir=/tmp/warmup-exercises
rounds="${WARMUP_ROUNDS:-3}"
max_ms="${CHECKPOINT_MAX_MS:-2500}"

# We copy each exercise twice: once with the example solution in place of the stub,
# as if a student had solved it, and once with the stub left as it is.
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

        # Some stubs don't compile, so running them warms up the code that reports compile errors.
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

    # CRaC kills the JVM once it has written the checkpoint, so we ignore the exit status.
    # We build the image and run it on machines with different CPUs. Generic CPU features
    # and LD_BIND_NOW let the checkpoint work on any x86-64 machine. Without LD_BIND_NOW,
    # the JVM crashes when it looks up a new system function on an older CPU.
    LD_BIND_NOW=1 java -XX:CRaCCheckpointTo="${checkpoint_dir}" -XX:CPUFeatures=generic "${fast_run_options[@]}" \
        FastRunCheckpoint "${warmup_dir}" "${rounds}" || true
    [ -f "${checkpoint_dir}/core.img" ] || { echo "No checkpoint was written." >&2; exit 1; }

    # The container can run as any user, so every user needs to be able to read the checkpoint.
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
