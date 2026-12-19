# The options of the one JVM that compiles, runs the tests and writes results.json
# (see FastRun). Sourced by bin/run.sh and bin/checkpoint.sh, so the checkpoint
# is made under the options every job restores it with.

# The compiler is called with the classpath and properties the scalac launcher uses.
fast_run_classpath="/opt/scala/lib/scala.jar:/opt/scala/lib/with_compiler.jar:/opt/test-runner/target/test-runner.jar"
fast_run_options=(
    -XX:+UseSerialGC -Xmx1g -XX:-UsePerfData

    # Without this, the collections before the checkpoint throw away the compiled
    # code of about half the checkpoints, and every restored job is then slow.
    -XX:-UseCodeCacheFlushing
    --sun-misc-unsafe-memory-access=allow
    -Dscala.expandjavacp=true -Dscala.usejavacp=true -Dscala.home=/opt/scala
    -classpath "${fast_run_classpath}"
)

checkpoint_dir=/opt/test-runner/checkpoint
