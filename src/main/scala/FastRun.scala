import dotty.tools.dotc.Driver
import dotty.tools.dotc.reporting.ConsoleReporter

import java.io.{File, FileOutputStream, OutputStream, PrintStream}
import java.nio.file.Files
import java.util.concurrent.{Callable, Executors}

/** Compiles a solution, runs its tests and writes results.json in one JVM.
  *
  * It does the same three steps as running `scalac`, [[TestRun]] and [[Application]] one after another, and passes the
  * same files between them, so the results are the same. Using one JVM means that we can save it once it is warm, and
  * start each student's run from there. Read bin/checkpoint.sh for details.
  */
object FastRun:

  def main(args: Array[String]): Unit =
    args.toList match
      case classesFolder :: testResultsFile :: testSourcesFolder :: buildLogFile :: resultsFile :: sources =>
        // Every run starts from the same saved JVM, so without a new seed, scala.util.Random would give every student
        // the same numbers. Java's own random generators get a new seed automatically.
        scala.util.Random.setSeed(new java.util.Random().nextLong())
        run(Job(classesFolder, testResultsFile, testSourcesFolder, buildLogFile, resultsFile, sources))
        System.out.flush()
        System.err.flush()

        // If a solution leaves a thread running, the JVM would wait for it forever, so we stop the JVM ourselves.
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
    // If the solution calls System.exit, the JVM stops before we reach the end of this method. The hook makes sure that
    // we still write results.json.
    val hook = new Thread(() => writeResults(job))
    Runtime.getRuntime.addShutdownHook(hook)
    compile(job)

    // If the solution doesn't compile, Application only reports the compile errors, so we skip the tests.
    if Application.findErrorsInLog(job.buildLogFile).isEmpty then runTests(job)
    writeResults(job)
    Runtime.getRuntime.removeShutdownHook(hook)

  private def writeResults(job: Job): Unit =
    Application.writeResultsJSON(job.buildLogFile, job.testResultsFile, job.resultsFile)

  /** Compiles the sources, and writes everything the compiler prints to the build log.
    *
    * If there are errors, we compile again with a new compiler. When the compiler reports an error, it suggests imports
    * from the classes it has already loaded. The compiler saved in the checkpoint has loaded extra classes, so it can
    * suggest imports that `scalac` wouldn't. A new compiler gives the same messages as `scalac`.
    */
  def compile(job: Job): Unit =
    val args     = Array("-classpath", testRunnerJar, "-d", job.classesFolder) ++ job.sources
    val compiler = takeCompiler()
    val compiled = compileLogging(compiler, args, job.buildLogFile)
    if !compiled && compiler.loaded then compileLogging(new LoadedCompiler, args, job.buildLogFile)

  /** Returns whether the compile had no errors. */
  private def compileLogging(compiler: LoadedCompiler, args: Array[String], buildLogFile: String): Boolean =
    val log = new PrintStream(new FileOutputStream(buildLogFile), true, System.err.charset)

    // `Console.withErr` only affects the current thread, so we call it on the compiler's thread.
    try
      onCompilerThread {
        redirected(log) {
          try compiler.compile(args)
          catch
            case error: Throwable =>
              error.printStackTrace(log)
              false
        }
      }
    finally log.close()

  private def redirected[T](stream: PrintStream)(body: => T): T =
    val (out, err) = (System.out, System.err)
    System.setOut(stream)
    System.setErr(stream)
    try Console.withOut(stream)(Console.withErr(stream)(body))
    finally
      System.setOut(out)
      System.setErr(err)

  /** A compiler that remembers the libraries it has loaded.
    *
    * When we compile a small solution, most of the time goes on loading the standard library and ScalaTest. Before we
    * save the checkpoint, [[prime]] makes one of these compilers and loads both libraries into it, so a student's run
    * only has to compile the student's code.
    */
  final class LoadedCompiler:
    private object driver extends Driver:
      def newRootContext = initCtx
    private val root = driver.newRootContext

    var loaded = false

    /** Returns whether the compile had no errors. We reset the settings each time, so that one compile's settings don't
      * carry over to the next.
      */
    def compile(args: Array[String]): Boolean =
      val context = root.fresh.setSettings(root.settings.defaultState).setReporter(new ConsoleReporter())
      loaded = true
      !driver.process(args, context).hasErrors

  // The compiler fails if a second thread uses it, so we run every compile on this thread.
  private val compilerThread = Executors.newSingleThreadExecutor: task =>
    val thread = new Thread(task, "compiler")
    thread.setDaemon(true)
    thread

  private def onCompilerThread[T](body: => T): T =
    try compilerThread.submit((() => body): Callable[T]).get()
    catch case error: java.util.concurrent.ExecutionException => throw error.getCause

  @volatile private var primed: LoadedCompiler | Null = null

  private def takeCompiler(): LoadedCompiler =
    val compiler = primed
    primed = null
    if compiler == null then new LoadedCompiler else compiler

  /** Compiles a small ScalaTest suite, so that the next compile gets a compiler with the libraries already loaded. */
  def prime(): Unit = onCompilerThread {
    val folder = Files.createTempDirectory("prime")
    val source = folder.resolve("Prime.scala")
    Files.writeString(source, Prime.source)
    val compiler = new LoadedCompiler
    val compiled = redirected(new PrintStream(OutputStream.nullOutputStream)) {
      compiler.compile(Array("-classpath", testRunnerJar, "-d", folder.toString, source.toString))
    }
    if !compiled then throw new IllegalStateException("The priming source does not compile")
    Files.walk(folder).sorted(java.util.Comparator.reverseOrder()).forEach(Files.delete)
    primed = compiler
  }

  private def runTests(job: Job): Unit =
    try TestRun.run(Array(job.classesFolder, job.testResultsFile, job.testSourcesFolder))
    catch case error: Throwable => error.printStackTrace()

  // Solutions can see every top-level class in the runner, so we keep this one inside FastRun to avoid a name clash.
  private object Prime:
    val source: String =
      """package exercismprime
        |
        |import org.scalatest.funsuite.AnyFunSuite
        |import org.scalatest.matchers.should.Matchers
        |
        |object Subject:
        |  def greet(name: Option[String]): String = name.map(n => s"Hello, $n").getOrElse("Hello")
        |  def total(xs: List[Int]): Int = xs.filter(_ % 2 == 0).map(_ * 2).sum
        |  def words(s: String): Map[String, Int] = s.split(' ').toSeq.groupBy(identity).view.mapValues(_.size).toMap
        |
        |class PrimeTest extends AnyFunSuite with Matchers:
        |  test("greets"):
        |    Subject.greet(Some("a")) should be("Hello, a")
        |  test("totals"):
        |    Subject.total(List(1, 2, 3)) should be(4)
        |    Subject.words("a b a") shouldBe Map("a" -> 2, "b" -> 1)
        |  test("throws"):
        |    intercept[IllegalArgumentException] { require(false) }
        |    Subject.total(Nil) shouldEqual 0
        |""".stripMargin

  private def testRunnerJar: String =
    sys.props.getOrElse("testrunner.jar", "/opt/test-runner/target/test-runner.jar")
