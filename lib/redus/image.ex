defmodule Redus.Image do
  @enforce_keys [:data, :width, :height]
  defstruct [:data, :width, :height]

  @max_input 10_000_000
  @max_pixels 50_000_000
  @timeout 15_000
  @extensions ~w(.jpg .jpeg .png .webp .heic .heif)

  def extensions, do: @extensions
  def max_input_bytes, do: @max_input

  def normalize(path, name, kind) when kind in [:avatar, :photo] do
    with {:ok, %File.Stat{size: size, type: :regular}} when size in 1..@max_input <-
           File.stat(path),
         {:ok, header} <- File.open(path, [:read, :binary], &IO.binread(&1, 64)),
         format when not is_nil(format) <- format(header),
         true <- matches_extension?(format, name) do
      with_slot(path, kind, format)
    else
      _ -> {:error, :invalid_image}
    end
  end

  defp format(<<0xFF, 0xD8, 0xFF, _::binary>>), do: :jpeg
  defp format(<<137, "PNG", 13, 10, 26, 10, _::binary>>), do: :png
  defp format(<<"RIFF", _::32, "WEBP", _::binary>>), do: :webp

  defp format(<<size::32, "ftyp", major::binary-size(4), _::32, brands::binary>>)
       when size >= 16 do
    compatible = binary_part(brands, 0, min(byte_size(brands), size - 16))

    if major in ["heic", "heix"] or
         Enum.any?(
           for(<<brand::binary-size(4) <- compatible>>, do: brand),
           &(&1 in ["heic", "heix"])
         ) do
      :heic
    end
  end

  defp format(_), do: nil

  defp matches_extension?(format, name) do
    extension = name |> Path.extname() |> String.downcase()

    case format do
      :jpeg -> extension in [".jpg", ".jpeg"]
      :heic -> extension in [".heic", ".heif"]
      other -> extension == ".#{other}"
    end
  end

  defp with_slot(path, kind, format) do
    dir =
      Path.join(
        System.tmp_dir!(),
        "redus-image-#{Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)}"
      )

    output = Path.join(dir, "image.webp")

    with :ok <- File.mkdir(dir) do
      try do
        with :ok <- File.chmod(dir, 0o700) do
          start_conversion(path, output, kind, format)
        else
          _ -> {:error, :unavailable}
        end
      after
        File.rm(output)
        File.rmdir(dir)
      end
    else
      _ -> {:error, :unavailable}
    end
  end

  defp start_conversion(path, output, kind, format) do
    caller = self()
    ref = make_ref()

    case Task.Supervisor.start_child(Redus.ImageTasks, fn ->
           send(caller, {ref, convert(path, output, kind, format)})
         end) do
      {:ok, pid} -> await(pid, ref)
      {:error, :max_children} -> {:error, :busy}
    end
  catch
    :exit, {:noproc, {GenServer, :call, [Redus.ImageTasks | _]}} -> {:error, :unavailable}
  end

  defp await(pid, ref) do
    monitor = Process.monitor(pid)

    receive do
      {^ref, result} ->
        Process.demonitor(monitor, [:flush])
        result

      {:DOWN, ^monitor, :process, ^pid, _} ->
        # A worker may have finished before the monitor was installed.
        receive do
          {^ref, result} -> result
        after
          0 -> {:error, :invalid_image}
        end
    after
      @timeout + 1_000 ->
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^monitor, :process, ^pid, _} -> :ok
        end

        {:error, :invalid_image}
    end
  end

  defp convert(input, output, kind, format) do
    deadline = System.monotonic_time(:millisecond) + @timeout
    {edge, max_bytes} = if kind == :avatar, do: {256, 150_000}, else: {2048, 2_000_000}
    loader = if format == :heic, do: "heifload", else: "#{format}load"

    with {:ok, actual_loader} <- command("vipsheader", ["-f", "vips-loader", input], deadline),
         true <- String.trim(actual_loader) == loader,
         {:ok, width, height} <- dimensions(input, deadline),
         true <- width * height <= @max_pixels,
         :ok <- encode_thumbnail(input, output, [edge, div(edge, 2)], max_bytes, deadline),
         {:ok, width, height} <- dimensions(output, deadline),
         true <- max(width, height) <= edge,
         {:ok, data} <- File.read(output) do
      {:ok, %__MODULE__{data: data, width: width, height: height}}
    else
      {:error, :unavailable} = error -> error
      _ -> {:error, :invalid_image}
    end
  end

  defp encode_thumbnail(input, output, [edge | smaller], max_bytes, deadline) do
    with {:ok, _} <-
           command(
             "vips",
             [
               "thumbnail",
               input,
               output <> "[Q=82,keep=none]",
               to_string(edge),
               "--height",
               to_string(edge),
               "--size",
               "down",
               "--fail-on",
               "error"
             ],
             deadline
           ),
         {:ok, %File.Stat{size: size}} when size > 0 <- File.stat(output) do
      cond do
        size <= max_bytes -> :ok
        smaller != [] -> encode_thumbnail(input, output, smaller, max_bytes, deadline)
        true -> {:error, :invalid_image}
      end
    end
  end

  defp dimensions(path, deadline) do
    with {:ok, width} <- dimension(path, "width", deadline),
         {:ok, height} <- dimension(path, "height", deadline) do
      {:ok, width, height}
    end
  end

  defp dimension(path, field, deadline) do
    with {:ok, value} <- command("vipsheader", ["-f", field, path], deadline),
         {n, ""} when n > 0 <- Integer.parse(String.trim(value)) do
      {:ok, n}
    else
      {:error, :unavailable} = error -> error
      _ -> {:error, :invalid_image}
    end
  end

  defp command(app, args, deadline) do
    if executable = System.find_executable(app) do
      port =
        Port.open({:spawn_executable, executable}, [
          :binary,
          :exit_status,
          :stderr_to_stdout,
          args: args,
          env: [{~c"VIPS_CONCURRENCY", ~c"1"}]
        ])

      collect(port, deadline, "")
    else
      {:error, :unavailable}
    end
  rescue
    ErlangError -> {:error, :unavailable}
  end

  defp collect(port, deadline, output) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^port, {:data, chunk}} when byte_size(output) + byte_size(chunk) <= 16_384 ->
        collect(port, deadline, output <> chunk)

      {^port, {:data, _}} ->
        stop_decoder(port)

      {^port, {:exit_status, 0}} ->
        {:ok, output}

      {^port, {:exit_status, _}} ->
        {:error, :invalid_image}
    after
      remaining -> stop_decoder(port)
    end
  end

  defp stop_decoder(port) do
    case Port.info(port, :os_pid) do
      {:os_pid, pid} ->
        System.cmd("/bin/kill", ["-KILL", Integer.to_string(pid)], stderr_to_stdout: true)

      nil ->
        :ok
    end

    {:error, :invalid_image}
  end
end
