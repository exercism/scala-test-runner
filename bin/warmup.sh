#!/usr/bin/env bash

# Synopsis:
# Build the class caches that bin/run.sh starts its JVMs with: an AOT cache for
# the compiler, and class data sharing archives for the runner.
# Run once, while the image is being built - not once per solution.

# Most of a run went on loading classes rather than on the student's code. The
# compiler alone loads around 6500 of them, and every run parsed, verified and
# linked all 6500 from scratch. An archive holds those classes in the form the
# JVM would otherwise have to derive each time, ready to be memory-mapped
# instead. That, and holding the JIT at its first tier, takes about three fifths
# off a compile.
#
# The only way to dump an archive is to do a real run, so that is what this is:
# a throwaway exercise, compiled and tested exactly the way bin/run.sh does it.
# What the exercise computes does not matter; what matters is that it is a
# ScalaTest suite written the way the track's exercises are written, so that the
# classes it pulls in are the ones a real solution will need.

# Example:
# ./bin/warmup.sh

set -euo pipefail

test_runner_jar=/opt/test-runner/target/test-runner.jar
# Dumped and verified under the same flag bin/run.sh runs with; see there.
unsafe_warning_off=--sun-misc-unsafe-memory-access=allow
cds_dir=/opt/test-runner/cds

workdir=/tmp/warmup
workdir_target="${workdir}/target"

rm -rf "${workdir}"
mkdir -p "${workdir}/src/main/scala" "${workdir}/src/test/scala" "${workdir_target}" "${cds_dir}"

cat > "${workdir}/src/main/scala/Warmup.scala" <<'SCALA'
object Warmup {
  def leapYear(year: Int): Boolean = {
    def divisibleBy(i: Int) = year % i == 0
    divisibleBy(4) && (divisibleBy(400) || !divisibleBy(100))
  }
}
SCALA

cat > "${workdir}/src/test/scala/WarmupTest.scala" <<'SCALA'
import org.scalatest.funsuite.AnyFunSuite
import org.scalatest.matchers.should.Matchers

class WarmupTest extends AnyFunSuite with Matchers {

  test("a passing test") {
    Warmup.leapYear(2015) should be (false)
  }

  test("a failing test, so that the reporting path is loaded too") {
    Warmup.leapYear(1900) should be (true)
  }
}
SCALA

# The compiler's cache is an AOT cache, dumped under the same JIT and garbage
# collector options bin/run.sh compiles with, so the build verifies it under the
# exact options a run uses.
echo "warmup: dumping ${cds_dir}/scalac.aot"
scalac -J-XX:AOTCacheOutput="${cds_dir}/scalac.aot" -J-XX:TieredStopAtLevel=1 -J-XX:+UseSerialGC \
    "-J${unsafe_warning_off}" \
    -classpath "${test_runner_jar}" -d "${workdir_target}" \
    "${workdir}"/src/main/scala/* "${workdir}"/src/test/scala/*

echo "warmup: dumping ${cds_dir}/runner.jsa"
java -XX:ArchiveClassesAtExit="${cds_dir}/runner.jsa" "${unsafe_warning_off}" \
    -classpath "${test_runner_jar}" TestRun "${workdir_target}" "${workdir}/test-results.json" \
    "${workdir}/src/test/scala"

# An archive the JVM cannot use is ignored rather than reported: the run simply
# goes back to being slow, which is not the sort of thing anyone notices in a
# build log. `-Xshare:on`, and `-XX:AOTMode=on` for the AOT cache, turn that
# silence into a refusal to start, so a classpath that has drifted out of step
# with bin/run.sh fails the build here instead of quietly costing every run a
# second. bin/run.sh itself leaves the defaults in place, `-Xshare:auto` for the
# archives and `-XX:AOTMode=auto` for the AOT cache, where a bad one only costs
# speed.
echo "warmup: verifying the archives are usable"
scalac -J-XX:AOTMode=on -J-XX:AOTCache="${cds_dir}/scalac.aot" -J-XX:TieredStopAtLevel=1 -J-XX:+UseSerialGC \
    "-J${unsafe_warning_off}" \
    -classpath "${test_runner_jar}" -d "${workdir_target}" \
    "${workdir}"/src/main/scala/* "${workdir}"/src/test/scala/*
java -Xshare:on -XX:SharedArchiveFile="${cds_dir}/runner.jsa" "${unsafe_warning_off}" \
    -classpath "${test_runner_jar}" TestRun "${workdir_target}" "${workdir}/test-results.json" \
    "${workdir}/src/test/scala"
java -Xshare:on -XX:SharedArchiveFile="${cds_dir}/runner.jsa" "${unsafe_warning_off}" \
    -jar "${test_runner_jar}" /dev/null "${workdir}/test-results.json" "${workdir}/results.json"

rm -rf "${workdir}"

echo "warmup: done"
