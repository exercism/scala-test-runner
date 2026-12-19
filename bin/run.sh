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

test_runner_jar=/opt/test-runner/target/test-runner.jar

# Caches of loaded classes, dumped into the image by bin/warmup.sh. They hold
# the compiler's and the runner's classes ready to be memory-mapped, which is
# where most of a short run's time used to go. Should either ever go missing or
# stop matching, the JVM ignores it and the run is merely slow again.
#
# The compiler's cache is an ahead-of-time (AOT) cache. It holds the compiler's
# classes already linked as well as loaded, which a class data sharing archive
# can't, so a compile spends less time setting classes up before using them.
# The runner's JVMs keep their class data sharing archive: an AOT cache made
# them no faster. Unlike an archive, a missing AOT cache makes the JVM print an
# error, which would land in build.log. `-Xlog:aot=off` keeps it out, so a
# missing cache still only costs speed.
scalac_cache=/opt/test-runner/cds/scalac.aot
runner_archive=/opt/test-runner/cds/runner.jsa

# ScalaTest's lazy vals were compiled against the old `scala.runtime.LazyVals`
# API, which reaches for `sun.misc.Unsafe`; on JDK 24 and later every JVM that
# loads them prints four lines about it. The lines land wherever the run's
# output is going - the console, or `build.log`, which is read back as the
# message of a failed compile - so they are turned off rather than filtered out.
# Nothing here can fix the call itself short of a ScalaTest built on Scala 3.9.
unsafe_warning_off=--sun-misc-unsafe-memory-access=allow

workdir=/tmp/exercise
workdir_target="${workdir}/target"
workdir_test_sources="${workdir}/src/test/scala"
test_results_file="${workdir}/test-results.json"

results_file="${output_dir}/results.json"
build_log_file="${output_dir}/build.log"
runner_log_file="${output_dir}/runner.log"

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

# Below, we check for a results file to see whether the run worked, so we first
# remove any file left over from an earlier run.
rm -f "${results_file}"

# We start from the warm JVM saved by bin/checkpoint.sh, so the compiler and
# ScalaTest are already loaded and fast. FastRun then compiles the solution, runs
# the tests and writes results.json in that one JVM.
source /opt/test-runner/bin/jvm-options.sh
java -XX:CRaCRestoreFrom="${checkpoint_dir}" -XX:CRaCEngineOptions=log_level=error -classpath "${fast_run_classpath}" \
    FastRun "${workdir_target}" "${test_results_file}" "${workdir_test_sources}" "${build_log_file}" "${results_file}" \
    "${workdir}"/src/main/scala/* "${workdir}"/src/test/scala/*

# If the checkpoint didn't produce any results, we run the three steps in separate
# JVMs, which is slower. We print which of the two happened, so that it shows in
# the logs. bin/checkpoint.sh also reads that line.
if [ -f "${results_file}" ]; then
    echo "${slug}: mode=checkpoint"
else
    echo "${slug}: mode=fallback, the restored JVM wrote no results, running the three JVMs"
    rm -rf "${workdir_target}" "${test_results_file}"
    mkdir -p "${workdir_target}"

    # Compile source and tests.
    #
    # `-XX:TieredStopAtLevel=1` holds the JIT at its first tier. Compiling a handful
    # of small files never runs long enough for the optimising tier to earn back
    # what it costs to reach it, and the same goes for reading a results file and
    # writing it out in another shape below. The test run in between is left alone:
    # that is the one JVM here running a student's own code, which may well hold a
    # loop worth optimising.
    #
    # `-XX:+UseSerialGC` collects garbage on the compiling thread. The scalac
    # launcher already gives the compiler a fixed 768 MB heap, which a compile of a
    # few small files never fills, so G1's background threads and bookkeeping only
    # take CPU time away from the compile. The cache is dumped with the same
    # collector, so the build verifies it under the exact options a run uses.
    scalac -J-XX:AOTCache="${scalac_cache}" -J-Xlog:aot=off -J-XX:TieredStopAtLevel=1 -J-XX:+UseSerialGC \
        "-J${unsafe_warning_off}" \
        -classpath "${test_runner_jar}" -d "${workdir_target}" \
        "${workdir}"/src/main/scala/* "${workdir}"/src/test/scala/* &> "${build_log_file}"

    # run tests, recording what each test reported, printed, and ran to check it.
    # The test sources are read back for that last one, so they are passed along.
    java -XX:SharedArchiveFile="${runner_archive}" "${unsafe_warning_off}" \
        -classpath "${test_runner_jar}" TestRun "${workdir_target}" "${test_results_file}" "${workdir_test_sources}"

    # Write the results.json file in the exercism format
    java -XX:SharedArchiveFile="${runner_archive}" -XX:TieredStopAtLevel=1 "${unsafe_warning_off}" \
        -jar "${test_runner_jar}" "${build_log_file}" "${test_results_file}" "${results_file}" &> "${runner_log_file}"

fi

# change workdir back to the original input_dir in the final results file
sed -i "s~${workdir}~${input_dir}~g" "${results_file}"

echo "${slug}: done"
