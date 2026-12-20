# bin/checkpoint.sh and bin/run.sh both read this file, so that they use the same
# classpath and the same checkpoint.

# We use the same classpath and scala.* properties as the scalac launcher, so that
# the compiler behaves as it does when scalac starts it.
fast_run_classpath="/opt/scala/lib/scala.jar:/opt/scala/lib/with_compiler.jar:/opt/test-runner/target/test-runner.jar"
fast_run_options=(
    -XX:+UseSerialGC -Xmx1g -XX:-UsePerfData

    # Before saving the checkpoint, we run the garbage collector. Without this
    # option, that sometimes deletes the code compiled during the warm-up, and
    # every student's run is then slow.
    -XX:-UseCodeCacheFlushing

    # CRaC saves the whole heap, including the parts that aren't in use. These options
    # keep the heap small, so the checkpoint is smaller and quicker to read from disk.
    -XX:MinHeapFreeRatio=1 -XX:MaxHeapFreeRatio=5
    --sun-misc-unsafe-memory-access=allow
    -Dscala.expandjavacp=true -Dscala.usejavacp=true -Dscala.home=/opt/scala
    -classpath "${fast_run_classpath}"
)

checkpoint_dir=/opt/test-runner/checkpoint
