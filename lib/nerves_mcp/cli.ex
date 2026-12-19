# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.CLI do
  @moduledoc """
  Command line arguments for NervesMCP.

  One server is started, for the devices that are named on the command line,
  listed in a `--config` file and configured in `config/config.exs`, all
  together. Where the same device id comes up more than once, the command
  line wins over the file and the file over `config.exs`. A server without any
  devices is fine too: MCP clients can add them.

  **Devices on the command line** are known by what you typed for them:

      nerves_mcp /dev/ttyUSB0
      nerves_mcp nerves.local
      nerves_mcp /dev/ttyUSB0 nerves-1.local nerves-2.local

  A name that starts with `/` is a serial port and anything else an SSH host.
  `--serial` and `--ssh` say which it is.

  **A config file** is JSON, see `NervesMCP.Config`:

      nerves_mcp --config devices.json

  Options:

      --config FILE        Devices to start with, as JSON
      --port PORT          MCP server port (default: 13000)
      --ip ADDRESS         Address to listen on (default: loopback), or "any"
      --log-dir DIR        Keep a file per device in DIR with all it prints
      --no-config-tools    Do not let MCP clients add, remove or load devices
      --speed BAUD         Baud rate of the serial ports named (default: 115200)
      --user USER          User for the SSH hosts named (default: root)
      --ssh-port PORT      Port of the SSH hosts named (default: 22)
      --pass PASSWORD      Password for the SSH hosts named (needs sshpass)
  """

  alias NervesMCP.Config

  @switches [
    serial: :keep,
    ssh: :keep,
    config: :string,
    port: :integer,
    ip: :string,
    speed: :integer,
    user: :string,
    ssh_port: :integer,
    pass: :string,
    log_dir: :string,
    config_tools: :boolean,
    help: :boolean
  ]

  @usage """
  Usage: nerves_mcp [device-or-host ...] [options]

  Examples:
    nerves_mcp /dev/ttyUSB0                   # A serial port
    nerves_mcp /dev/ttyUSB0 --speed 9600      # A serial port at another baud rate
    nerves_mcp nerves.local                   # An SSH host
    nerves_mcp nerves.local --user root       # An SSH host with a user
    nerves_mcp /dev/ttyUSB0 a.local b.local   # Several devices on one server
    nerves_mcp --serial /dev/ttyACM0          # Explicit serial
    nerves_mcp --ssh 192.168.1.100            # Explicit SSH
    nerves_mcp --config devices.json          # Devices from a JSON file
    nerves_mcp                                # No devices, for MCP clients to add

  Options:
    --config FILE      Devices to start with, as JSON:
                       {"devices": {"bench": {"type": "uart", "port": "/dev/ttyUSB0"}}}
    --port PORT        MCP server port (default: 13000)
    --ip ADDRESS       Address to listen on, or "any" (default: loopback only)
    --log-dir DIR      Keep a file per device in DIR with all it prints (default: not kept)
    --no-config-tools  Do not let MCP clients add, remove or load devices
    --speed BAUD       Baud rate of the serial ports named (default: 115200)
    --user USER        User for the SSH hosts named (default: root)
    --ssh-port PORT    Port of the SSH hosts named (default: 22)
    --pass PASSWORD    Password for the SSH hosts named (requires sshpass; not for high-security use)

  A device named here is known by its name, such as "nerves.local". Devices can
  also be configured in config/config.exs.
  """

  @spec repl() :: :ok
  def repl() do
    case IO.gets("> ") do
      :eof ->
        :ok

      {:error, _reason} ->
        :ok

      input when is_binary(input) ->
        input
        |> String.trim()
        |> String.split(~r/\s+/, parts: 2)
        |> handle_command()

        repl()
    end
  end

  defp handle_command(["console"]), do: report(NervesMCP.console())
  defp handle_command(["console", device]), do: report(NervesMCP.console(device))
  defp handle_command(["history"]), do: report(NervesMCP.history())
  defp handle_command(["history", device]), do: report(NervesMCP.history(device))
  defp handle_command(["devices"]), do: print_devices()
  defp handle_command(["exit"]), do: System.halt(0)
  defp handle_command([""]), do: :ok

  defp handle_command(["help"]),
    do: IO.puts("Commands: devices, console [device], history [device], exit, help")

  defp handle_command(other),
    do: IO.puts("Unknown command: #{Enum.join(other, " ")}. Type 'help' for commands.")

  defp report(:ok), do: :ok
  defp report({:error, message}), do: IO.puts(message)

  defp print_devices() do
    case NervesMCP.devices() do
      {:ok, []} ->
        IO.puts("No devices.")

      {:ok, devices} ->
        for device <- devices do
          IO.puts("  #{device.id}: #{device.description}, #{device.link}, #{device.mode}")
        end

      {:error, message} ->
        IO.puts(message)
    end
  end

  @doc """
  Starts the default server from command line arguments, halting with a
  message when they cannot be used.
  """
  @spec run([String.t()]) :: :ok
  def run(args) do
    config = [
      devices: Application.get_env(:nerves_mcp, :devices, %{}),
      port: Application.get_env(:nerves_mcp, :port, NervesMCP.default_port()),
      ip: Application.get_env(:nerves_mcp, :ip, :loopback),
      log_dir: Application.get_env(:nerves_mcp, :log_dir)
    ]

    with {:ok, settings} <- parse(args, config),
         {:ok, server} <- start(settings) do
      IO.puts("NervesMCP started at #{server.url}")
      print_devices()
      if settings[:log_dir], do: IO.puts("Device output is logged in #{settings[:log_dir]}")
      maybe_print_claude_hint(server.url)
    else
      :help ->
        IO.puts(@usage)
        System.halt(0)

      {:error, message} ->
        IO.puts(:stderr, message)
        System.halt(1)
    end
  end

  @doc """
  Works out the server settings from command line arguments and the settings
  already configured, which the arguments override.

  The `:config` of the result is checked and normalized.
  """
  @spec parse([String.t()], keyword()) :: {:ok, keyword()} | {:error, String.t()} | :help
  def parse(args, config) do
    {opts, positional, invalid} = OptionParser.parse(args, strict: @switches, aliases: aliases())

    with :ok <- check_invalid(invalid),
         :ok <- check_help(opts),
         {:ok, ip} <- parse_ip(opts[:ip], config[:ip]),
         {:ok, configured} <- normalize(config[:devices] || %{}, "config.exs"),
         {:ok, file} <- read_file(opts[:config]),
         {:ok, named} <- normalize(named(opts, positional), "the command line") do
      {:ok,
       [
         config: %{"devices" => configured |> Map.merge(file) |> Map.merge(named)},
         port: Keyword.get(opts, :port, config[:port]),
         ip: ip,
         log_dir: Keyword.get(opts, :log_dir, config[:log_dir]),
         config_tools: Keyword.get(opts, :config_tools, true)
       ]}
    end
  end

  defp aliases(), do: [p: :port, s: :speed, u: :user, h: :help]

  defp check_invalid([]), do: :ok

  defp check_invalid(invalid) do
    flags = Enum.map_join(invalid, ", ", fn {flag, _value} -> flag end)
    {:error, "Unknown or malformed option: #{flags}\n\n#{@usage}"}
  end

  defp check_help(opts), do: if(opts[:help], do: :help, else: :ok)

  defp parse_ip(nil, configured), do: {:ok, configured}
  defp parse_ip("any", _configured), do: {:ok, :any}
  defp parse_ip("loopback", _configured), do: {:ok, :loopback}

  defp parse_ip(address, _configured) do
    case :inet.parse_address(String.to_charlist(address)) do
      {:ok, ip} -> {:ok, ip}
      {:error, _reason} -> {:error, "Not an IP address: #{address}"}
    end
  end

  defp normalize(devices, source) do
    case Config.normalize(%{"devices" => devices}) do
      {:ok, %{"devices" => devices}} -> {:ok, devices}
      {:error, message} -> {:error, "Cannot use the devices of #{source}: #{message}"}
    end
  end

  defp read_file(nil), do: {:ok, %{}}

  defp read_file(path) do
    with {:ok, json} <- File.read(path),
         {:ok, config} <- JSON.decode(json),
         {:ok, %{"devices" => devices}} <- Config.normalize(config) do
      {:ok, devices}
    else
      {:error, reason} when is_atom(reason) ->
        {:error, "Cannot read #{path}: #{:file.format_error(reason)}"}

      {:error, message} when is_binary(message) ->
        {:error, "Cannot use #{path}: #{message}"}

      {:error, _json_error} ->
        {:error, "Cannot use #{path}: it is not JSON"}
    end
  end

  defp named(opts, positional) do
    serial = for target <- Keyword.get_values(opts, :serial), do: {target, serial(target, opts)}
    ssh = for target <- Keyword.get_values(opts, :ssh), do: {target, ssh(target, opts)}

    guessed =
      for target <- positional do
        if String.starts_with?(target, "/"),
          do: {target, serial(target, opts)},
          else: {target, ssh(target, opts)}
      end

    Map.new(serial ++ ssh ++ guessed)
  end

  defp serial(port, opts),
    do: put_given(%{"type" => "uart", "port" => port}, [{"speed", opts[:speed]}])

  defp ssh(host, opts) do
    put_given(%{"type" => "ssh", "host" => host}, [
      {"user", opts[:user]},
      {"port", opts[:ssh_port]},
      {"pass", opts[:pass]}
    ])
  end

  defp put_given(device, values) do
    Enum.reduce(values, device, fn
      {_key, nil}, device -> device
      {key, value}, device -> Map.put(device, key, value)
    end)
  end

  defp start(settings) do
    # Devices in config.exs have already started the default server.
    NervesMCP.stop_server(:default)

    case NervesMCP.start_server(:default, settings) do
      {:ok, server} ->
        {:ok, server}

      {:error, {:invalid_config, message}} ->
        {:error, "Cannot start: #{message}"}

      {:error, {:invalid_option, message}} ->
        {:error, "Cannot start: #{message}"}

      {:error, reason} ->
        {:error, "Could not start NervesMCP on port #{settings[:port]}: #{inspect(reason)}"}
    end
  end

  defp maybe_print_claude_hint(url) do
    if System.find_executable("claude") do
      IO.puts("""

      Claude Code detected. Add this MCP server with:
        claude mcp add --transport http nerves #{url}
      """)
    end
  end
end
