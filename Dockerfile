# A "light" image: sbt is installed, nothing is warmed. Every warmed variant
# names a Scala version in its tag and none of them names 3.9.0 yet, but sbt
# resolves `scalaVersion` from build.sbt either way - the warmed compiler would
# go unused, and the tag would be one more thing to re-pin at the next bump.
FROM sbtscala/scala-sbt:eclipse-temurin-25.0.5_8_2.x@sha256:ba9cdb179d54fb9f2afc0b0d3cab592fdc4814b7696b519476050c2fa9366d9b AS builder

WORKDIR /build

COPY project/ project/
COPY src/ src/
COPY build.sbt build.sbt

# `test` shares the sbt launch with `assembly`, so running the unit tests here
# costs a couple of seconds and no image can be built with a red test suite.
RUN sbt test assembly

# The track's exercises, whose example solutions the checkpoint is warmed up on
# (see bin/checkpoint.sh). They stay in this stage, out of the final image.
ADD --unpack=true https://github.com/exercism/scala/archive/refs/heads/main.tar.gz /track/

# Azul's JRE build with CRaC, which saves a warmed-up JVM at image build and
# restores it for each job (see bin/checkpoint.sh). It is the same JDK release
# as the Temurin image this replaced, on Ubuntu, so the locale is set to UTF-8
# as Temurin's image sets it.
FROM azul/zulu-openjdk:25-jre-crac@sha256:cdb36cca0975a72ec56b864a5c04d3a908d6fe72b4b7f4d364e96f1f4e9aff05 AS runner

ENV LANG=C.UTF-8 LC_ALL=C.UTF-8

# The compiler every solution is built with. build.sbt pins the same version for
# the runner's own jar, and the two are read by different tools, so they are
# spelled out separately - but nothing else in the image repeats either of them.
ARG SCALA_VERSION=3.9.0

WORKDIR /opt/test-runner

RUN apt-get update && apt-get install -y --no-install-recommends jq && rm -rf /var/lib/apt/lists/*
ADD --unpack=true https://github.com/scala/scala3/releases/download/${SCALA_VERSION}/scala3-${SCALA_VERSION}.tar.gz /opt/
RUN ln -s "/opt/scala3-${SCALA_VERSION}" /opt/scala

ENV PATH="/opt/scala/bin:${PATH}"

# Named after neither the Scala version nor its own: one jar under one name the
# scripts keep across a version bump. Were the glob to match anything but the
# assembly jar, the build would stop here rather than ship a wrong classpath.
COPY --from=builder /build/target/scala-*/TestRunner-assembly-*.jar ./target/test-runner.jar
COPY bin/ bin/

# Dump the class caches bin/run.sh starts its JVMs with (see bin/warmup.sh). This
# does a throwaway run to collect them, so it has to come last: an archive is
# tied to the timestamp of every jar it was dumped against, and a later step
# that rewrote the assembly jar would leave the JVM quietly ignoring the
# archive. bin/warmup.sh checks its own work, so such a mistake fails the build.
RUN bin/warmup.sh

RUN --mount=type=bind,from=builder,source=/track/scala-main/exercises,target=/tmp/track \
    bin/checkpoint.sh

ENTRYPOINT ["/opt/test-runner/bin/run.sh"]
