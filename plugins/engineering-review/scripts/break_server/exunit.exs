# The ExUnit break-check server: `mix run <path>/exunit.exs
# [--warnings-as-errors]`, from a project's root in MIX_ENV=test. It speaks
# the protocol in skills/break-check/contract.md: `@@break-check ready` once
# started, then one JSON request per stdin line, each answered by
# `@@break-check done <id> <status>`. Once its arguments and the compile
# manifest are checked, EOF on stdin ends it at any moment.

defmodule BreakServer.Stdin do
  @moduledoc false

  # Sends each stdin line to `main` as `{:request, line}`. The end of stdin,
  # EOF or a read error, halts the VM whatever `main` is doing, so a server
  # whose runner is gone never lingers. Linked: a watcher that dies ends
  # `main` too, rather than leave it waiting on a stdin nobody reads.
  def watch(main), do: spawn_link(fn -> read(main) end)

  defp read(main) do
    case IO.read(:stdio, :line) do
      line when is_binary(line) ->
        send(main, {:request, line})
        read(main)

      _end_of_stdin ->
        System.halt(0)
    end
  end
end

defmodule BreakServer.Manifest do
  @moduledoc false

  @version 35

  @doc """
  Reads mix's compile manifest at `path`: each source file's modules, its
  compile, export and runtime references, and its external resources; and
  for each external resource, the source files that read it. A shape this
  server doesn't know is an error naming the running Elixir version.
  """
  def load(path) do
    manifest = path |> File.read!() |> :erlang.binary_to_term()

    if known_shape?(manifest) do
      sources = Map.new(elem(manifest, 2), fn {file, record} -> {file, source(record)} end)
      {:ok, %{sources: sources, externals: externals(sources)}}
    else
      {:error, "unknown compile manifest shape on Elixir #{System.version()}"}
    end
  end

  defp known_shape?({@version, _, records, _, _, _, _, _, _, _, _}) when is_map(records),
    do: Enum.all?(Map.values(records), &match?({:source, _, _, _, _, _, _, _, _, _, _, _}, &1))

  defp known_shape?(_manifest), do: false

  defp source(
         {:source, _size, _mtime, _digest, compile, export, runtime, _env, external, _, _,
          modules}
       ) do
    %{
      modules: modules,
      compile: compile,
      export: export,
      runtime: runtime,
      external: Enum.map(external, fn {path, _stat, _digest} -> path end)
    }
  end

  defp externals(sources) do
    for {file, %{external: external}} <- sources, path <- external, reduce: %{} do
      acc -> Map.update(acc, path, [file], &[file | &1])
    end
  end
end

defmodule BreakServer.Plan do
  @moduledoc false

  @doc """
  The batches of source files a request's `changed` paths make mix compile,
  each batch compiled after the one before: a manifest source compiles
  itself, an external resource the sources that read it. A path that is
  neither is `{:cold, reason}`: only a cold run can say what it changes.
  """
  def files(%{sources: sources, externals: externals}, changed) do
    touched = Map.new(changed, &{&1, sources_touched(&1, sources, externals)})

    case Enum.find(changed, &(touched[&1] == [])) do
      nil -> {:ok, [changed |> Enum.flat_map(&touched[&1]) |> Enum.uniq()]}
      path -> {:cold, "#{path} is not a source mix compiles"}
    end
  end

  defp sources_touched(path, sources, externals) do
    itself = if Map.has_key?(sources, path), do: [path], else: []
    itself ++ Map.get(externals, path, [])
  end
end

defmodule BreakServer.Restore do
  @moduledoc false

  @doc """
  Puts each of `modules` back as mix built it: loaded again from its beam,
  or purged and deleted when it has none. A beam that won't load, or one
  whose md5 differs from `start_md5s`, is a leak, named in a message.
  """
  def call(start_md5s, modules) do
    Enum.find_value(modules, :ok, fn module ->
      case put_back(module, start_md5s) do
        :ok -> nil
        {:error, reason} -> {:leak, "cannot put #{inspect(module)} back: #{reason}"}
      end
    end)
  end

  defp put_back(module, start_md5s) do
    :code.purge(module)
    :code.delete(module)

    case :code.where_is_file(~c"#{module}.beam") do
      :non_existing -> :ok
      beam -> load(module, beam, start_md5s)
    end
  end

  defp load(module, beam, start_md5s) do
    case :code.load_abs(:filename.rootname(beam)) do
      {:module, ^module} -> same_md5(module, start_md5s)
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  defp same_md5(module, start_md5s) do
    if module.module_info(:md5) == Map.get(start_md5s, module),
      do: :ok,
      else: {:error, "its md5 differs from the start"}
  end
end

defmodule BreakServer do
  @moduledoc false

  alias BreakServer.{Manifest, Plan, Restore}

  # What `mix test` 1.20 requires test files with, under the project's own
  # `test_elixirc_options` (lib/mix/compilers/test.ex).
  @test_options [docs: false, debug_info: false, infer_signatures: false]

  def main(argv) do
    with :ok <- check_arguments(argv),
         {:ok, manifest} <-
           Manifest.load(Path.join(Mix.Project.manifest_path(), "compile.elixir")) do
      # Before anything slow: a parent gone while the test helper loads ends
      # the server too. Not before the checks, whose exit 1 EOF would race.
      BreakServer.Stdin.watch(self())
      start = start(manifest)
      IO.puts("@@break-check ready")
      loop(start)
    else
      {:error, message} ->
        IO.puts(:stderr, message)
        System.halt(1)
    end
  end

  defp check_arguments(argv) do
    case Enum.reject(argv, &(&1 == "--warnings-as-errors")) do
      [] -> :ok
      [argument | _] -> {:error, "unknown argument: #{argument}"}
    end
  end

  # Loads the test helper as `mix test` does, with no at-exit run, and
  # records what each request goes back to.
  defp start(manifest) do
    Code.compiler_options(ignore_module_conflict: true)
    Application.ensure_loaded(:ex_unit)
    Application.put_env(:ex_unit, :autorun, false)
    Code.require_file("test/test_helper.exs")
    ExUnit.configure(seed: 0)
    %{manifest: manifest, md5s: md5s(manifest), ex_unit: Application.get_all_env(:ex_unit)}
  end

  defp md5s(%{sources: sources}) do
    for {_file, %{modules: modules}} <- sources, module <- modules, into: %{} do
      {:module, ^module} = Code.ensure_loaded(module)
      {module, module.module_info(:md5)}
    end
  end

  defp loop(start) do
    receive do
      {:request, line} ->
        %{"id" => id, "tests" => tests, "changed" => changed} = JSON.decode!(line)
        status = answer(start, tests, changed)
        restore_ex_unit(start.ex_unit)
        # A test's output without a final newline would swallow the done line.
        IO.write("\n")
        IO.puts("@@break-check done #{id} #{status}")
        loop(start)
    end
  end

  defp answer(start, tests, changed) do
    case Plan.files(start.manifest, changed) do
      {:ok, batches} ->
        compile_and_test(start, batches, tests)

      {:cold, reason} ->
        IO.puts(reason)
        "cold"
    end
  end

  # Whatever the tests do, every module the request compiled goes back to
  # its start before the answer; one that can't ends the server unanswered.
  defp compile_and_test(start, batches, tests) do
    {compiled, status} = compile(batches)

    try do
      if status == 0, do: run_tests(tests), else: status
    after
      put_back(start, List.flatten(batches), compiled)
    end
  end

  # The modules each batch compiled, and 1 once one batch fails: the
  # compiler has printed its error, and no later batch compiles.
  defp compile(batches) do
    Enum.reduce_while(batches, {[], 0}, fn batch, {compiled, 0} ->
      case Kernel.ParallelCompiler.compile(batch, return_diagnostics: true) do
        {:ok, modules, _diagnostics} -> {:cont, {compiled ++ modules, 0}}
        {:error, _errors, _diagnostics} -> {:halt, {compiled, 1}}
      end
    end)
  end

  defp put_back(start, files, compiled) do
    case Restore.call(start.md5s, compiled_modules(start.manifest, files, compiled)) do
      :ok ->
        :ok

      {:leak, message} ->
        IO.puts(:stderr, message)
        System.halt(1)
    end
  end

  # The compiler's own return, the files' modules as mix built them, and any
  # module now in memory from those files: a failed compile returns none of
  # the modules it defined before the error.
  defp compiled_modules(manifest, files, compiled) do
    sources = MapSet.new(files, &Path.expand/1)
    built = Enum.flat_map(files, &manifest.sources[&1].modules)

    in_memory =
      for {module, []} <- :code.all_loaded(),
          MapSet.member?(sources, source(module)),
          do: module

    Enum.uniq(compiled ++ built ++ in_memory)
  end

  defp source(module), do: module.module_info(:compile) |> Keyword.get(:source) |> to_string()

  # 1 when `mix test` would exit non-zero: a failed or an invalid test, or a
  # test file that doesn't compile.
  defp run_tests(tests) do
    Code.unrequire_files(Enum.map(tests, &Path.expand/1))

    case require_tests(tests) do
      {:ok, _modules, _diagnostics} ->
        %{failures: failures} = ExUnit.run()
        if failures > 0, do: 1, else: 0

      {:error, _errors, _diagnostics} ->
        drain_queued_tests()
        1
    end
  end

  # The test files that did compile queued their modules in ExUnit's server:
  # a silent run, as mix runs one with no test files, takes them out, so the
  # next request runs only its own. The loop puts the formatters back.
  defp drain_queued_tests do
    Application.put_env(:ex_unit, :formatters, [])
    ExUnit.run()
  end

  defp require_tests(tests) do
    project_options = Mix.Project.config()[:test_elixirc_options] || []
    previous = Code.compiler_options(Keyword.merge(@test_options, project_options))

    try do
      Kernel.ParallelCompiler.require(tests, return_diagnostics: true)
    after
      Code.compiler_options(previous)
    end
  end

  # A test file's after_suite callbacks and configure calls end with its run.
  defp restore_ex_unit(start) do
    for {key, _value} <- Application.get_all_env(:ex_unit),
        not Keyword.has_key?(start, key),
        do: Application.delete_env(:ex_unit, key)

    Application.put_all_env(ex_unit: start)
  end
end

BreakServer.main(System.argv())
