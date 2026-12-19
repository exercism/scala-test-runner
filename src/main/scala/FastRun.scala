import dotty.tools.dotc.Driver
import dotty.tools.dotc.reporting.ConsoleReporter

import java.io.{File, FileOutputStream, OutputStream, PrintStream}
import java.nio.file.Files
import java.util.concurrent.{Callable, Executors}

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
        // A restored checkpoint would otherwise start every job from the same point in scala.util.Random's sequence.
        // The JDK reseeds its own generators on restore, but not this one.
        scala.util.Random.setSeed(new java.util.Random().nextLong())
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

  /** Compiles the sources, writing everything the compiler prints to the build log as `scalac &> build.log` did.
    *
    * A compile with errors is done again by a fresh compiler. The compiler's suggestions of imports that might fix an
    * error are drawn from the classes it has already loaded, so the loaded compiler kept in the checkpoint can suggest
    * imports that a fresh `scalac` would not. Doing it again keeps the messages the same as `scalac`'s.
    */
  def compile(job: Job): Unit =
    val args     = Array("-classpath", testRunnerJar, "-d", job.classesFolder) ++ job.sources
    val compiler = takeCompiler()
    val compiled = compileLogging(compiler, args, job.buildLogFile)
    if !compiled && compiler.loaded then compileLogging(new LoadedCompiler, args, job.buildLogFile)

  /** Returns whether the compile had no errors. */
  private def compileLogging(compiler: LoadedCompiler, args: Array[String], buildLogFile: String): Boolean =
    val log = new PrintStream(new FileOutputStream(buildLogFile), true, System.err.charset)

    // `Console.withErr` only applies to the thread it is called on, so the redirection happens on the compiler's thread.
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

  /** A compiler that keeps what it has loaded from the libraries from one compile to the next.
    *
    * Loading the standard library and ScalaTest is most of the work of compiling a small solution. The checkpoint holds
    * one of these that has already compiled a file using them (see [[prime]]), so a job only compiles its own code.
    */
  final class LoadedCompiler:
    private object driver extends Driver:
      def newRootContext = initCtx
    private val root = driver.newRootContext

    /** Whether this compiler has compiled anything yet. */
    var loaded = false

    /** Compiles as `dotty.tools.dotc.Main.process(args)` does, reporting to the current `Console.err`. Returns whether
      * the compile had no errors. Each compile starts from the default settings, so none is left over from the last.
      */
    def compile(args: Array[String]): Boolean =
      val context = root.fresh.setSettings(root.settings.defaultState).setReporter(new ConsoleReporter())
      loaded = true
      !driver.process(args, context).hasErrors

  // The compiler refuses to be used from a second thread, so every compile happens on this one.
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

  /** Makes a compiler that has compiled a small ScalaTest suite, for the next compile to use. */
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

  // The class names of the runner's own default package are visible to the solution, so FastRun keeps this one inside.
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
