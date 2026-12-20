#!/usr/bin/env bash

# Synopsis:
# Run the test runner on a solution.

# Arguments:
# $1: exercise slug
# $2: absolute path to solution folder
# $3: absolute path to output directory

# Output:
# Writes the test results to a results.json file in the passed-in output directory.
# The test results are formatted according to the specifications at https://github.com/exercism/docs/blob/main/building/tooling/test-runners/interface.md

# Example:
# ./bin/run.sh two-fer /absolute/path/to/two-fer/solution/folder/ /absolute/path/to/output/directory/

# If any required arguments is missing, print the usage and exit
if [ -z "$1" ] || [ -z "$2" ] || [ -z "$3" ]; then
    echo "usage: ./bin/run.sh exercise-slug /absolute/path/to/two-fer/solution/folder/ /absolute/path/to/output/directory/"
    exit 1
fi

slug="$1"
input_dir="${2%/}"
output_dir="${3%/}"

workdir=/tmp/exercise
workdir_target="${workdir}/target"
workdir_test_sources="${workdir}/src/test/scala"
test_results_file="${workdir}/test-results.json"

results_file="${output_dir}/results.json"
build_log_file="${output_dir}/build.log"

# Create the output directory if it doesn't exist
mkdir -p "${output_dir}"

# ensure a clean workdir
rm -rf "${workdir}"
mkdir -p "${workdir}"
mkdir -p "${workdir_target}"

echo
echo "${slug}: testing..."

cp -R "${input_dir}"/src "${workdir}"

# Enable all pending tests
sed -i 's/pending//g' "${workdir}"/src/test/scala/*

# We start from the warm JVM saved by bin/checkpoint.sh, so the compiler and
# ScalaTest are already loaded and fast. FastRun then compiles the solution, runs
# the tests and writes results.json in that one JVM.
source /opt/test-runner/bin/jvm-options.sh

# If the checkpoint isn't in memory yet, reading it straight through is faster than
# letting the JVM read it in small pieces.
cat "${checkpoint_dir}/core.img" > /dev/null &
java -XX:CRaCRestoreFrom="${checkpoint_dir}" -XX:CRaCEngineOptions=log_level=error -classpath "${fast_run_classpath}" \
    FastRun "${workdir_target}" "${test_results_file}" "${workdir_test_sources}" "${build_log_file}" "${results_file}" \
    "${workdir}"/src/main/scala/* "${workdir}"/src/test/scala/*

# change workdir back to the original input_dir in the final results file
sed -i "s~${workdir}~${input_dir}~g" "${results_file}"

echo "${slug}: done"
