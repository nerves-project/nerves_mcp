# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.ConfigTest do
  use ExUnit.Case, async: true

  alias NervesMCP.Config

  defp devices(devices), do: Config.normalize(%{"devices" => devices})

  test "fills in what was left out" do
    assert devices(%{
             "kitchen" => %{"type" => "ssh", "host" => "nerves.local"},
             "bench" => %{"type" => "uart", "port" => "/dev/ttyUSB0"}
           }) ==
             {:ok,
              %{
                "devices" => %{
                  "kitchen" => %{
                    "type" => "ssh",
                    "host" => "nerves.local",
                    "user" => "root",
                    "port" => 22,
                    "connect" => true
                  },
                  "bench" => %{
                    "type" => "uart",
                    "port" => "/dev/ttyUSB0",
                    "speed" => 115_200,
                    "connect" => true
                  }
                }
              }}
  end

  test "is the same after a trip through JSON" do
    {:ok, config} =
      devices(%{
        "kitchen" => %{"type" => "ssh", "host" => "nerves.local", "pass" => "secret"},
        "bench" => %{"type" => "uart", "port" => "/dev/ttyUSB0", "connect" => false}
      })

    assert config |> JSON.encode!() |> JSON.decode!() |> Config.normalize() == {:ok, config}
  end

  test "takes atoms for keys and for the type, and makes strings of them" do
    assert Config.normalize(%{
             devices: %{
               bench: %{type: :uart, port: "/dev/ttyUSB0", speed: 9600},
               kitchen: %{"type" => :ssh, host: "nerves.local", connect: false}
             }
           }) ==
             devices(%{
               "bench" => %{"type" => "uart", "port" => "/dev/ttyUSB0", "speed" => 9600},
               "kitchen" => %{"type" => "ssh", "host" => "nerves.local", "connect" => false}
             })
  end

  test "an empty config has no devices" do
    assert Config.normalize(%{}) == {:ok, Config.new()}
    assert Config.normalize(%{devices: %{}}) == {:ok, %{"devices" => %{}}}
  end

  test "refuses an id that is there as an atom and as a string" do
    device = %{"type" => "uart", "port" => "/dev/ttyUSB0"}

    assert {:error, message} = devices(%{"bench" => device, bench: device})
    assert message =~ ~s("bench" twice)

    assert {:error, message} = devices(%{"bench" => Map.put(device, :port, "/dev/ttyUSB1")})
    assert message =~ ~s("port" twice)
  end

  test "any string that is not empty is an id" do
    device = %{"type" => "uart", "port" => "/dev/ttyUSB0"}

    assert {:ok, %{"devices" => devices}} =
             devices(%{"/dev/ttyUSB0" => device, "kök 1 🍳" => device, "a b" => device})

    assert map_size(devices) == 3

    assert {:error, "a device id must be" <> _} = devices(%{"" => device})
    assert {:error, _message} = devices(%{1 => device})
  end

  test "says what is wrong with a device" do
    assert {:error, ~s(device "a" needs a "type") <> _} = devices(%{"a" => %{}})

    assert {:error, ~s(device "a" has "type" "pigeon") <> _} =
             devices(%{"a" => %{"type" => "pigeon"}})

    assert {:error, ~s(device "a" needs a "host")} = devices(%{"a" => %{"type" => "ssh"}})
    assert {:error, ~s(device "a" needs a "port")} = devices(%{"a" => %{"type" => "uart"}})
    assert {:error, ~s(device "a" must be a map) <> _} = devices(%{"a" => "nerves.local"})

    assert {:error, message} = devices(%{"a" => %{"type" => "uart", "port" => 1}})
    assert message =~ "must be a string"

    assert {:error, message} =
             devices(%{"a" => %{"type" => "ssh", "host" => "h", "port" => "22"}})

    assert message =~ "must be a whole number"

    assert {:error, message} = devices(%{"a" => %{"type" => "ssh", "host" => "h", "port" => 0}})
    assert message =~ "out of range"

    assert {:error, message} =
             devices(%{"a" => %{"type" => "ssh", "host" => "h", "connect" => 1}})

    assert message =~ "must be true or false"
  end

  test "refuses keys it does not know, and those of the other type" do
    assert {:error, message} =
             devices(%{"a" => %{"type" => "uart", "port" => "/dev/ttyUSB0", "sped" => 9600}})

    assert message =~ ~s(unknown key "sped")

    assert {:error, message} =
             devices(%{"a" => %{"type" => "uart", "port" => "/dev/ttyUSB0", "host" => "h"}})

    assert message =~ ~s(unknown key "host")

    assert {:error, message} = Config.normalize(%{"devices" => %{}, "port" => 13_000})
    assert message =~ ~s(unknown key "port")
  end

  test "refuses a host or user that ssh would take for an option" do
    for host <- ["-oProxyCommand=id", "a b", "a;b", "a\n"] do
      assert {:error, message} = devices(%{"a" => %{"type" => "ssh", "host" => host}})
      assert message =~ "not a usable host name"
    end

    for user <- ["-oProxyCommand=id", "a b", "a@b"] do
      assert {:error, message} =
               devices(%{"a" => %{"type" => "ssh", "host" => "h", "user" => user}})

      assert message =~ "not a usable user name"
    end

    for host <- ["nerves.local", "192.168.1.4", "fe80::1%eth0", "[::1]", "nerves_1"] do
      assert {:ok, _config} = devices(%{"a" => %{"type" => "ssh", "host" => host}})
    end
  end

  test "redact/1 leaves the passwords out and nothing else" do
    {:ok, config} =
      devices(%{"a" => %{"type" => "ssh", "host" => "h", "pass" => "secret", "user" => "me"}})

    redacted = Config.redact(config)

    refute inspect(redacted) =~ "secret"
    assert redacted["devices"]["a"]["user"] == "me"
    assert {:ok, _config} = Config.normalize(redacted)
  end

  test "describe/1 says how a device is reached" do
    {:ok, %{"devices" => devices}} =
      devices(%{
        "a" => %{"type" => "ssh", "host" => "nerves.local", "user" => "me"},
        "b" => %{"type" => "uart", "port" => "/dev/ttyUSB0"}
      })

    assert Config.describe(devices["a"]) == "ssh me@nerves.local:22"
    assert Config.describe(devices["b"]) == "serial /dev/ttyUSB0 @ 115200"
  end
end
