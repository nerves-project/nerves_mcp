# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP do
  @moduledoc """
  MCP server for working with Nerves devices.

  One server works with any number of devices. Which devices is said by its
  config, a map that is easy to keep as JSON, see `NervesMCP.Config`:

      %{
        "devices" => %{
          "bench" => %{"type" => "uart", "port" => "/dev/ttyUSB0"},
          "kitchen" => %{"type" => "ssh", "host" => "nerves-1234.local"}
        }
      }

  The keys under `"devices"` are device ids. Every MCP tool that works on a
  device takes one as `device`, and so do the functions here and in
  `NervesMCP.Connection`.

  ## Running a server

  Start one with `mix nerves_mcp`, see `NervesMCP.CLI`, or from code:

      {:ok, server} = NervesMCP.start_server(:default, config: config)

      server.url
      #=> "http://localhost:13000/mcp"

  A server does not need any devices to start. They can be added, removed,
  connected and disconnected while it runs, here and through its MCP tools:

      NervesMCP.add_device("attic", %{"type" => "ssh", "host" => "attic.local"})
      NervesMCP.disconnect_device("bench")
      NervesMCP.connect_device("bench")
      NervesMCP.remove_device("attic")

      NervesMCP.load_config(other_config)
      NervesMCP.config()

  `config/1` returns the config as it is after all of that, ready to be stored
  and given to `start_server/2` or `load_config/2` another time.

  These functions take the id of the server first, and leave it out for the
  server `:default`. One server is enough for many devices. More than one is
  of use to keep groups of devices apart, each on its own port.

  ## Devices that cannot be reached

  A device whose link cannot be opened, or is lost, is tried again after a
  second, then two, then four, and so on up to once an hour, until the device
  has sent something. `connect_device/2` tries right away and starts the delays
  over. `devices/1` shows where each link stands.

  ## Application config

  A server `:default` is started with the application when `:devices` is
  configured, which is also what `mix nerves_mcp` starts from:

      config :nerves_mcp, :devices, %{
        "bench" => %{"type" => "uart", "port" => "/dev/ttyUSB0", "speed" => 115_200},
        "kitchen" => %{"type" => "ssh", "host" => "nerves.local", "user" => "root"}
      }

      config :nerves_mcp, :port, 13000

  The server only accepts connections from this machine. To listen on every
  interface, on a network you trust:

      config :nerves_mcp, :ip, :any

  Nothing the devices print is written to disk unless you ask for it. To have
  a file per device in a directory:

      config :nerves_mcp, :log_dir, "nerves_mcp_logs"

  The files hold whatever passed over the consoles, which can include secrets.

  ## Interactive console

  `NervesMCP.console("bench")` opens an interactive console to a device.
  Type `#quit` to leave it, or `#history` to see buffered output.

  Device output is kept in a circular buffer per device, whether a console is
  attached or not. `NervesMCP.history("bench")` prints it.
  """

  alias NervesMCP.Config
  alias NervesMCP.Connection
  alias NervesMCP.Devices
  alias NervesMCP.Instance

  @default_port 13_000
  @port_span 100

  @type id() :: term()
  @type server() :: %{id: id(), port: :inet.port_number(), url: String.t()}
  @type device_status() :: %{
          id: String.t(),
          type: String.t(),
          description: String.t(),
          connect: boolean(),
          link: :connected | :retrying | :disconnected,
          retry_in_ms: non_neg_integer() | nil,
          last_error: String.t() | nil,
          mode: NervesMCP.DeviceProbe.mode(),
          detail: String.t(),
          log_file: String.t() | nil
        }

  @doc "The port the first server listens on unless told otherwise."
  @spec default_port() :: :inet.port_number()
  def default_port(), do: @default_port

  @doc """
  Starts an MCP server.

  `id` names the server and is what the other functions take to refer to it.
  Any term works. Those functions use `:default` when they are not given one.

  ## Options

    * `:config` - the devices to start with, see `NervesMCP.Config`. Defaults
      to none.
    * `:port` - the HTTP port to listen on. Either one port, or an enumerable of
      ports to try in order, of which the first free one is used. Defaults to
      #{@default_port}..#{@default_port + @port_span - 1}. To keep a server on
      the port it had last time, put that port first.
    * `:ip` - the address to listen on, as Bandit's `:ip` option. Defaults to
      `:loopback`, which accepts local clients only. Anyone who can reach the
      port can run code on the devices, so only pass `:any` on a trusted
      network.
    * `:config_tools` - whether MCP clients may change which devices there are,
      with the `load_config`, `add_device` and `remove_device` tools. Defaults
      to `true`. With `false` only this module changes the config.
    * `:on_output` - a function that is called with a device id and each piece
      of output that device sends, as a binary. Pieces arrive as they come off
      the wire, so they do not line up with lines. The function runs in the
      device's connection process and holds up the device while it does, so
      keep it quick. Not set by default.
    * `:log_dir` - a directory to keep a file per device in, to which all of
      its output is appended. `devices/1` gives the path of each as
      `:log_file`. Not set by default.

  Returns `{:error, :already_started}` if a server with this id is running,
  `{:error, :no_free_port}` if none of the ports could be used,
  `{:error, {:invalid_config, message}}` if the config cannot be used and
  `{:error, {:invalid_option, message}}` if another option cannot be used.
  """
  @spec start_server(id(), keyword()) :: {:ok, server()} | {:error, term()}
  def start_server(id \\ :default, opts) do
    ip = Keyword.get(opts, :ip, :loopback)

    ports =
      case Keyword.get(opts, :port, @default_port..(@default_port + @port_span - 1)) do
        port when is_integer(port) -> [port]
        ports -> ports
      end

    with nil <- server(id),
         {:ok, config} <- Devices.check(Keyword.get(opts, :config, Config.new())),
         {:ok, outputs} <- outputs(opts) do
      settings =
        [id: id, config: config, ip: ip, config_tools: Keyword.get(opts, :config_tools, true)] ++
          outputs ++ Keyword.take(opts, [:retry, :transport])

      start_on_first_free(settings, Enum.to_list(ports))
    else
      %{} -> {:error, :already_started}
      {:error, {:invalid_option, _message}} = error -> error
      {:error, message} -> {:error, {:invalid_config, message}}
    end
  end

  defp outputs(opts) do
    with {:ok, callback} <- callback_output(opts[:on_output]),
         {:ok, log} <- log_output(opts[:log_dir]) do
      {:ok, callback ++ log}
    end
  end

  defp callback_output(nil), do: {:ok, []}
  defp callback_output(fun) when is_function(fun, 2), do: {:ok, [on_output: fun]}

  defp callback_output(_other),
    do: {:error, {:invalid_option, ":on_output must be a function that takes two arguments"}}

  defp log_output(nil), do: {:ok, []}

  defp log_output(dir) when is_binary(dir) do
    dir = Path.expand(dir)

    case File.mkdir_p(dir) do
      :ok ->
        {:ok, [log_dir: dir]}

      {:error, reason} ->
        {:error,
         {:invalid_option, "cannot use log directory #{dir}: #{:file.format_error(reason)}"}}
    end
  end

  defp log_output(_other), do: {:error, {:invalid_option, ":log_dir must be a path"}}

  defp start_on_first_free(_settings, []), do: {:error, :no_free_port}

  defp start_on_first_free(settings, [port | rest]) do
    case try_port(settings, port) do
      :taken -> start_on_first_free(settings, rest)
      result -> result
    end
  end

  defp try_port(settings, port) do
    id = Keyword.fetch!(settings, :id)
    spec = {Instance, [port: port] ++ settings}

    with true <- port_free?(port, Keyword.take(settings, [:ip])),
         {:ok, _pid} <- DynamicSupervisor.start_child(NervesMCP.InstanceSupervisor, spec) do
      {:ok, server(id)}
    else
      false -> :taken
      {:error, {:already_started, _pid}} -> {:error, :already_started}
      # Something else may have taken the port between the check and the bind.
      {:error, reason} -> if address_in_use?(reason), do: :taken, else: {:error, reason}
    end
  end

  defp address_in_use?(:eaddrinuse), do: true

  defp address_in_use?(reason) when is_tuple(reason),
    do: reason |> Tuple.to_list() |> Enum.any?(&address_in_use?/1)

  defp address_in_use?(_reason), do: false

  defp port_free?(port, ip) do
    case :gen_tcp.listen(port, ip) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        true

      {:error, :eaddrinuse} ->
        only_closing?(port, ip[:ip])

      {:error, _reason} ->
        false
    end
  end

  # A server that just stopped leaves its last connections closing, which holds
  # the port against a plain listen but not against Bandit's, with `reuseaddr`.
  # Checking with `reuseaddr` won't do: on macOS it also shares a port that
  # another program listens on at every address. Listening on every address
  # ourselves, there is no single address to ask.
  defp only_closing?(_port, ip) when ip in [:any, {0, 0, 0, 0}, {0, 0, 0, 0, 0, 0, 0, 0}],
    do: false

  defp only_closing?(port, :loopback), do: only_closing?(port, {127, 0, 0, 1})

  defp only_closing?(port, ip) do
    case :gen_tcp.connect(ip, port, [], 1_000) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        false

      {:error, reason} ->
        reason == :econnrefused
    end
  end

  @doc "Stops a server and closes the links to its devices."
  @spec stop_server(id()) :: :ok | {:error, :not_found}
  def stop_server(id \\ :default) do
    case Instance.lookup(id, :instance) do
      {:ok, pid, _info} -> DynamicSupervisor.terminate_child(NervesMCP.InstanceSupervisor, pid)
      :error -> {:error, :not_found}
    end
  end

  @doc "Describes a running server, or returns `nil` if there is none with this id."
  @spec server(id()) :: server() | nil
  def server(id \\ :default) do
    case Instance.lookup(id, :instance) do
      {:ok, _pid, info} -> describe(Map.put(info, :id, id))
      :error -> nil
    end
  end

  @doc "Describes every running server."
  @spec servers() :: [server()]
  def servers(), do: Enum.map(Instance.all(), &describe/1)

  defp describe(info),
    do: %{id: info.id, port: info.port, url: "http://localhost:#{info.port}/mcp"}

  @doc """
  Makes the devices of a server those of `config`.

  The config replaces the one the server had. Devices that are not in it are
  removed, new ones are added, and a device that is the same in both keeps its
  link and whatever is going on over it. Nothing changes when the config cannot
  be used.

  Returns the config as it is then, with string keys and defaults filled in.
  """
  @spec load_config(id(), map()) :: {:ok, Config.t()} | {:error, String.t()}
  def load_config(server \\ :default, config), do: Devices.load(server, config)

  @doc """
  The config of a server as it is now, in the form `load_config/2` takes.

  It has every device that was loaded or added and not removed, and
  `"connect"` says for each whether it is connected or was disconnected.
  It also has the passwords it was given.
  """
  @spec config(id()) :: {:ok, Config.t()} | {:error, String.t()}
  def config(server \\ :default), do: Devices.config(server)

  @doc """
  Adds a device to a server and opens the link to it.

  `device_id` is any string that no other device of the server has, and
  `device` is a device as in `NervesMCP.Config`:

      NervesMCP.add_device("kitchen", %{"type" => "ssh", "host" => "nerves.local"})

  Fails when the server already has a device with this id.
  """
  @spec add_device(id(), String.t() | atom(), map()) :: :ok | {:error, String.t()}
  def add_device(server \\ :default, device_id, device),
    do: Devices.add(server, device_id, device)

  @doc "Closes the link to a device and takes it out of the server's config."
  @spec remove_device(id(), String.t()) :: :ok | {:error, String.t()}
  def remove_device(server \\ :default, device_id), do: Devices.remove(server, device_id)

  @doc """
  Opens the link to a device.

  A device that was disconnected is connected again. One whose link could not
  be opened is tried now, instead of when its next try is due.
  """
  @spec connect_device(id(), String.t()) :: :ok | {:error, String.t()}
  def connect_device(server \\ :default, device_id), do: Devices.connect(server, device_id)

  @doc """
  Closes the link to a device and keeps it closed.

  The device stays in the config, with `"connect"` set to `false`. This frees
  a serial port for something else to use, for instance.
  """
  @spec disconnect_device(id(), String.t()) :: :ok | {:error, String.t()}
  def disconnect_device(server \\ :default, device_id),
    do: Devices.disconnect(server, device_id)

  @doc """
  Where each device of a server stands, in order of id.

  `:link` is `:connected`, `:retrying` with the time until the next try in
  `:retry_in_ms`, or `:disconnected`. `:mode` is what was detected on the
  device, see `NervesMCP.DeviceProbe`.
  """
  @spec devices(id()) :: {:ok, [device_status()]} | {:error, String.t()}
  def devices(server \\ :default), do: Devices.list(server)

  @doc """
  Opens an interactive console to a device.

  Displays all incoming data from the device and allows you to send
  commands directly. Type `#quit` to exit the console and return to IEx.

  With `nil` for the device, or `console/0`, the one device of the server is
  used when it has just one.
  """
  @spec console() :: :ok | {:error, String.t()}
  def console(), do: console(:default, nil)

  @doc """
  Opens an interactive console to a device, see `console/0`.
  """
  @spec console(id(), String.t() | nil) :: :ok | {:error, String.t()}
  def console(server \\ :default, device_id)

  def console(server, device_id) do
    with {:ok, device_id} <- pick(server, device_id) do
      id = {server, device_id}

      receiver =
        spawn_link(fn ->
          monitor_and_attach(id)
          receive_loop(id)
        end)

      IO.puts("Connected to the console of #{device_id}. Commands: #quit, #history")
      IO.puts("---")

      try do
        input_loop(id)
      after
        send(receiver, :stop)
        detach(id)
      end

      IO.puts("---")
      IO.puts("Console closed.")
      :ok
    end
  end

  @doc """
  Prints the buffered output history of a device.

  Device output is stored in a circular buffer. Use this to view what you
  might have missed. With `nil` for the device, or `history/0`, the one device
  of the server is used when it has just one.
  """
  @spec history() :: :ok | {:error, String.t()}
  def history(), do: history(:default, nil)

  @doc """
  Prints the buffered output history of a device, see `history/0`.
  """
  @spec history(id(), String.t() | nil) :: :ok | {:error, String.t()}
  def history(server \\ :default, device_id)

  def history(server, device_id) do
    with {:ok, device_id} <- pick(server, device_id) do
      IO.puts(NervesMCP.History.get({server, device_id}))
      :ok
    end
  end

  defp pick(server, nil) do
    with {:ok, %{"devices" => devices}} <- Devices.config(server) do
      case Map.keys(devices) do
        [device_id] -> {:ok, device_id}
        [] -> {:error, "there are no devices"}
        ids -> {:error, "say which device: #{ids |> Enum.sort() |> Enum.join(", ")}"}
      end
    end
  end

  defp pick(server, device_id), do: Devices.fetch(server, device_id)

  defp detach({server, device_id}) do
    Connection.detach_console(server, device_id)
  catch
    # The device was removed while the console was open.
    :exit, _reason -> :ok
  end

  defp monitor_and_attach(id) do
    pid = wait_for_process(id)
    Process.monitor(pid)
    {server, device_id} = id
    Connection.attach_console(server, device_id, self())
  end

  defp wait_for_process(id) do
    {server, device_id} = id

    case Connection.whereis(server, device_id) do
      nil ->
        Process.sleep(200)
        wait_for_process(id)

      pid ->
        pid
    end
  end

  defp receive_loop(id, buffer \\ <<>>) do
    receive do
      {:console_data, data} ->
        combined = buffer <> data
        {complete, incomplete} = split_utf8(combined)

        if byte_size(complete) > 0 do
          IO.write(complete)
        end

        receive_loop(id, incomplete)

      {:DOWN, _ref, :process, _pid, _reason} ->
        IO.puts("\r\n--- Connection lost, reconnecting... ---")
        monitor_and_attach(id)
        IO.puts("--- Reconnected ---")
        receive_loop(id)

      :stop ->
        if byte_size(buffer) > 0 do
          IO.write(buffer)
        end

        :ok
    end
  end

  # Holds back a character that has only partly arrived.
  defp split_utf8(binary) do
    case :unicode.characters_to_binary(binary) do
      {:incomplete, complete, rest} -> {complete, rest}
      {:error, _valid, _rest} -> {binary, <<>>}
      complete -> {complete, <<>>}
    end
  end

  defp input_loop(id) do
    case IO.gets("") do
      :eof ->
        :ok

      {:error, _reason} ->
        :ok

      input when is_binary(input) ->
        trimmed = String.trim_trailing(input, "\n")

        case trimmed do
          "#quit" ->
            :ok

          "#history" ->
            IO.puts("--- History ---")
            IO.puts(NervesMCP.History.get(id))
            IO.puts("--- End History ---")
            input_loop(id)

          _ ->
            {server, device_id} = id
            Connection.send_raw(server, device_id, input)
            input_loop(id)
        end
    end
  end
end
