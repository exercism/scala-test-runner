import java.io.{File, FileOutputStream, PrintStream}

/** Compiles a solution, runs its tests and writes results.json in one JVM.
  *
  * bin/run.sh used to start three JVMs for this: `scalac`, then [[TestRun]], then [[Application]]. This does the same
  * three steps with the same files in between, so the results are the same, and only one JVM has to start and warm up.
  *
  * The compiler is called the way the `scalac` launcher calls it: bin/run.sh puts the launcher's own jars first on the
  * classpath and sets the same `scala.*` properties, so the compiler sees the same classes in the same order.
  */
object FastRun:

  def main(args: Array[String]): Unit =
    args.toList match
      case classesFolder :: testResultsFile :: testSourcesFolder :: buildLogFile :: resultsFile :: sources =>
        run(Job(classesFolder, testResultsFile, testSourcesFolder, buildLogFile, resultsFile, sources))
        System.out.flush()
        System.err.flush()
        // A solution may leave a non-daemon thread running, as TestRun's own main explains.
        Runtime.getRuntime.halt(0)
      case _ =>
        System.err.println(
          "usage: FastRun <classes folder> <test results file> <test sources folder> <build log> <results file> <source>...",
        )
        System.exit(1)

  case class Job(
    classesFolder: String,
    testResultsFile: String,
    testSourcesFolder: String,
    buildLogFile: String,
    resultsFile: String,
    sources: List[String],
  )

  def run(job: Job): Unit =
    // If the solution calls System.exit, TestRun's JVM used to stop without writing its results, and Application then
    // reported whatever the build log held. The hook does the same here.
    val hook = new Thread(() => writeResults(job))
    Runtime.getRuntime.addShutdownHook(hook)
    compile(job)
    // Application ignores the test results whenever the build log holds an error, so there is no need to run them.
    if Application.findErrorsInLog(job.buildLogFile).isEmpty then runTests(job)
    writeResults(job)
    Runtime.getRuntime.removeShutdownHook(hook)

  private def writeResults(job: Job): Unit =
    Application.writeResultsJSON(job.buildLogFile, job.testResultsFile, job.resultsFile)

  /** Compiles the sources, writing everything the compiler prints to the build log as `scalac &> build.log` did. */
  def compile(job: Job): Unit =
    val log = new PrintStream(new FileOutputStream(job.buildLogFile), true, System.err.charset)
    val (out, err) = (System.out, System.err)
    System.setOut(log)
    System.setErr(log)
    try
      Console.withOut(log) {
        Console.withErr(log) {
          dotty.tools.dotc.Main.process(
            Array("-classpath", testRunnerJar, "-d", job.classesFolder) ++ job.sources,
          )
        }
      }
    catch case error: Throwable => error.printStackTrace(log)
    finally
      System.setOut(out)
      System.setErr(err)
      log.close()

  private def runTests(job: Job): Unit =
    try TestRun.run(Array(job.classesFolder, job.testResultsFile, job.testSourcesFolder))
    catch case error: Throwable => error.printStackTrace()

  private def testRunnerJar: String =
    sys.props.getOrElse("testrunner.jar", "/opt/test-runner/target/test-runner.jar")
