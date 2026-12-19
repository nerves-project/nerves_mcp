# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.CLITest do
  use ExUnit.Case, async: true

  alias NervesMCP.CLI

  @config [devices: %{}, port: 13_000, ip: :loopback]

  defp parse(args, config \\ @config), do: CLI.parse(String.split(args), config)

  defp devices(settings), do: settings[:config]["devices"]

  test "a serial device path means a serial connection, known by the path" do
    assert {:ok, settings} = parse("/dev/ttyUSB0 --speed 9600")

    assert devices(settings) == %{
             "/dev/ttyUSB0" => %{
               "type" => "uart",
               "port" => "/dev/ttyUSB0",
               "speed" => 9600,
               "connect" => true
             }
           }

    assert settings[:port] == 13_000
    assert settings[:ip] == :loopback
    assert settings[:config_tools] == true
  end

  test "any absolute path means a serial connection" do
    assert {:ok, settings} = parse("/tmp/pty-device")
    assert %{"type" => "uart", "port" => "/tmp/pty-device"} = devices(settings)["/tmp/pty-device"]
  end

  test "anything else means an SSH host, known by its name" do
    assert {:ok, settings} = parse("nerves.local --user me --ssh-port 2222 --port 4000")

    assert devices(settings) == %{
             "nerves.local" => %{
               "type" => "ssh",
               "host" => "nerves.local",
               "user" => "me",
               "port" => 2222,
               "connect" => true
             }
           }

    assert settings[:port] == 4000
  end

  test "several devices can be named" do
    assert {:ok, settings} = parse("/dev/ttyUSB0 a.local b.local --user me --speed 9600")

    assert %{
             "/dev/ttyUSB0" => %{"type" => "uart", "speed" => 9600},
             "a.local" => %{"type" => "ssh", "user" => "me"},
             "b.local" => %{"type" => "ssh", "user" => "me"}
           } = devices(settings)
  end

  test "the transport can be forced" do
    assert {:ok, settings} = parse("--serial nerves.local --serial other")

    assert %{"nerves.local" => %{"type" => "uart"}, "other" => %{"type" => "uart"}} =
             devices(settings)

    assert {:ok, settings} = parse("--ssh nerves-1.local")
    assert %{"nerves-1.local" => %{"type" => "ssh"}} = devices(settings)
  end

  test "no devices is fine" do
    assert {:ok, settings} = parse("")
    assert settings[:config] == %{"devices" => %{}}
  end

  @tag :tmp_dir
  test "devices come from a JSON file", %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "devices.json")
    File.write!(path, ~s({"devices": {"bench": {"type": "uart", "port": "/dev/ttyUSB0"}}}))

    assert {:ok, settings} = parse("--config #{path}")
    assert %{"bench" => %{"type" => "uart", "speed" => 115_200}} = devices(settings)
  end

  @tag :tmp_dir
  test "the command line wins over the file, and the file over what is configured", context do
    path = Path.join(context.tmp_dir, "devices.json")

    File.write!(path, ~s({"devices": {
      "a.local": {"type": "ssh", "host": "a.local", "user": "file"},
      "b.local": {"type": "ssh", "host": "b.local", "user": "file"}
    }}))

    configured = %{
      "b.local" => %{type: :ssh, host: "b.local", user: "configured"},
      "c.local" => %{type: :ssh, host: "c.local", user: "configured"}
    }

    assert {:ok, settings} =
             parse(
               "a.local --user me --config #{path}",
               Keyword.put(@config, :devices, configured)
             )

    assert %{
             "a.local" => %{"user" => "me"},
             "b.local" => %{"user" => "file"},
             "c.local" => %{"user" => "configured"}
           } = devices(settings)
  end

  @tag :tmp_dir
  test "a file that cannot be used is reported", %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "devices.json")

    assert {:error, "Cannot read" <> _} = parse("--config #{path}")

    File.write!(path, "devices:")
    assert {:error, "Cannot use " <> message} = parse("--config #{path}")
    assert message =~ "not JSON"

    File.write!(path, ~s({"devices": {"bench": {"type": "uart"}}}))
    assert {:error, "Cannot use " <> message} = parse("--config #{path}")
    assert message =~ ~s(needs a "port")
  end

  test "a device that cannot be used is reported" do
    assert {:error, "Cannot use the devices of the command line" <> _} = parse("--ssh a;b")

    assert {:error, "Cannot use the devices of config.exs" <> _} =
             parse("", Keyword.put(@config, :devices, %{"a" => %{}}))
  end

  test "the listen address can be widened" do
    assert {:ok, settings} = parse("nerves.local --ip any")
    assert settings[:ip] == :any

    assert {:ok, settings} = parse("nerves.local --ip 192.168.1.5")
    assert settings[:ip] == {192, 168, 1, 5}

    assert {:error, "Not an IP address" <> _} = parse("nerves.local --ip nope")
  end

  test "device output is only logged when asked" do
    assert {:ok, settings} = parse("nerves.local")
    assert settings[:log_dir] == nil

    assert {:ok, settings} = parse("nerves.local", Keyword.put(@config, :log_dir, "a"))
    assert settings[:log_dir] == "a"

    assert {:ok, settings} = parse("nerves.local --log-dir b")
    assert settings[:log_dir] == "b"
  end

  test "the tools that change the config can be left out" do
    assert {:ok, settings} = parse("nerves.local --no-config-tools")
    assert settings[:config_tools] == false
  end

  test "unknown options are refused" do
    assert {:error, "Unknown or malformed option: --sped" <> _} = parse("nerves.local --sped 1")
    assert {:error, "Unknown or malformed option: --port" <> _} = parse("nerves.local --port x")
  end

  test "help is given when asked for" do
    assert parse("--help") == :help
  end
end
