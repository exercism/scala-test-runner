import java.io.File
import java.nio.charset.StandardCharsets.UTF_8
import java.nio.file.{Files, Path, StandardCopyOption}
import org.json.JSONObject

import scala.jdk.CollectionConverters.*

/** Warms up a JVM by running the track's exercises through [[FastRun]], then saves it to disk with CRaC.
  *
  * bin/checkpoint.sh runs this during the Docker build. For each student's run, bin/run.sh starts the saved JVM, which
  * then calls [[FastRun.main]] with that run's arguments.
  */
object FastRunCheckpoint:

  def main(args: Array[String]): Unit =
    val Array(corpus, rounds) = args
    warmUp(new File(corpus), rounds.toInt)
    FastRun.prime()
    System.gc()
    Class.forName("jdk.crac.Core").getMethod("checkpointRestore").invoke(null)

    // When a student's run starts the saved JVM, FastRun.main runs on another thread. This thread also carries on from
    // here, so we make it sleep.
    Thread.sleep(Long.MaxValue)

  private def warmUp(corpus: File, rounds: Int): Unit =
    val exercises = corpus.listFiles.filter(_.isDirectory).sortBy(_.getName).toList
    for round <- 1 to rounds do
      val start   = System.nanoTime
      val failing = exercises.filterNot(runOne)
      System.err.println(
        f"warm-up round $round: ${exercises.size} exercises in ${(System.nanoTime - start) / 1e9}%.1f s. " +
          s"Not passing: ${failing.map(_.getName).mkString(" ")}",
      )

  private val workdir = new File("/tmp/exercise")

  private def runOne(exercise: File): Boolean =
    deleteRecursively(workdir.toPath)
    Files.createDirectories(workdir.toPath.resolve("target"))
    copyRecursively(exercise.toPath.resolve("src"), workdir.toPath.resolve("src"))
    val testSources = new File(workdir, "src/test/scala")
    for file <- entries(testSources) if file.isFile do
      Files.writeString(file.toPath, Files.readString(file.toPath, UTF_8).replace("pending", ""), UTF_8)
    val results = new File(workdir, "results.json")
    FastRun.prime()
    FastRun.run(
      FastRun.Job(
        s"$workdir/target",
        s"$workdir/test-results.json",
        testSources.getPath,
        s"$workdir/build.log",
        results.getPath,
        (entries(new File(workdir, "src/main/scala")) ++ entries(testSources)).map(_.getPath),
      ),
    )
    val passed = results.isFile && new JSONObject(Files.readString(results.toPath, UTF_8)).optString("status") == "pass"
    deleteRecursively(workdir.toPath)
    passed

  // We skip hidden files and sort by name, so that the compiler gets the same files in the same order as from bin/run.sh.
  private def entries(folder: File): List[File] =
    Option(folder.listFiles).toList.flatten.filterNot(_.getName.startsWith(".")).sortBy(_.getName)

  private def copyRecursively(from: Path, to: Path): Unit =
    val paths = Files.walk(from)
    try
      for path <- paths.iterator.asScala do
        val target = to.resolve(from.relativize(path).toString)
        if Files.isDirectory(path) then Files.createDirectories(target)
        else Files.copy(path, target, StandardCopyOption.REPLACE_EXISTING)
    finally paths.close()

  private def deleteRecursively(path: Path): Unit =
    if Files.exists(path) then
      val paths = Files.walk(path)
      try paths.iterator.asScala.toList.reverse.foreach(Files.delete)
      finally paths.close()
