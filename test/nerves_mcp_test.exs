# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCPTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias NervesMCP.Connection
  alias NervesMCP.FakeTransport

  @moduletag capture_log: true

  # Away from the default range so a real server on this machine can't interfere.
  @ports 23_400..23_409

  # A serial port that does not exist: the device is there and keeps retrying.
  defp uart(name), do: %{"type" => "uart", "port" => "/dev/nerves-mcp-test-#{name}"}

  defp config(names), do: %{"devices" => Map.new(names, &{&1, uart(&1)})}

  defp start(id, opts \\ []) do
    opts = Keyword.merge([port: @ports, ip: :loopback], opts)
    on_exit(fn -> NervesMCP.stop_server(id) end)
    NervesMCP.start_server(id, opts)
  end

  # A server whose devices are links to this test process.
  defp start_fake(id, names, opts \\ []) do
    FakeTransport.own()
    start(id, Keyword.merge([config: config(names), transport: FakeTransport], opts))
  end

  defp bandit_pid(id) do
    {:ok, instance, _info} = NervesMCP.Instance.lookup(id, :instance)

    Enum.find_value(Supervisor.which_children(instance), fn
      {{Bandit, _ref}, pid, _type, _modules} -> pid
      _other -> nil
    end)
  end

  defp listening?(port) do
    case :gen_tcp.connect(~c"localhost", port, [], 1_000) do
      {:ok, socket} -> :gen_tcp.close(socket) == :ok
      {:error, _reason} -> false
    end
  end

  defp rpc(id, method, params) do
    body = JSON.encode!(%{jsonrpc: "2.0", id: 1, method: method, params: params})

    conn(:post, "/mcp", body)
    |> put_req_header("content-type", "application/json")
    |> put_req_header("mcp-session-id", "test")
    |> NervesMCP.Router.call(NervesMCP.Router.init(id))
    |> Map.fetch!(:resp_body)
    |> JSON.decode!()
  end

  defp tool(id, name, arguments \\ %{}) do
    case rpc(id, "tools/call", %{name: name, arguments: arguments}) do
      %{"result" => %{"content" => [%{"text" => text}], "isError" => true}} -> {:error, text}
      %{"result" => %{"content" => [%{"text" => text}]}} -> {:ok, text}
      %{"error" => %{"message" => message}} -> {:invalid, message}
    end
  end

  defp tool_names(id) do
    %{"result" => %{"tools" => tools}} = rpc(id, "tools/list", %{})
    tools |> Enum.map(& &1["name"]) |> Enum.sort()
  end

  defp link(server, device), do: Connection.link(server, device).state

  # Answers the request a device was sent, as the device would.
  defp answer(text) do
    assert_receive {:written, payload}, 1_000
    [_all, marker] = Regex.run(~r/([0-9A-F]{16})_START/, payload)
    send(worker(payload), {:device, "#{marker}_START\n#{text}\n#{marker}_END\n"})
    payload
  end

  # The fake links all report here, so the worker a request came from is found
  # by asking each which request it is waiting on.
  defp worker(payload) do
    [_all, marker] = Regex.run(~r/([0-9A-F]{16})_START/, payload)

    NervesMCP.Registry
    |> Registry.select([{{{:_, :connection}, :"$1", :_}, [], [:"$1"]}])
    |> Enum.find(&match?(%{current: %{marker: ^marker}}, :sys.get_state(&1)))
  end

  describe "start_server/2" do
    test "hands out ports in order, one per server" do
      assert {:ok, %{id: "a", port: 23_400, url: "http://localhost:23400/mcp"}} = start("a")
      assert {:ok, %{id: "b", port: 23_401}} = start("b")

      assert listening?(23_400)
      assert listening?(23_401)
    end

    test "skips a port something else is listening on" do
      {:ok, socket} = :gen_tcp.listen(23_400, ip: :loopback)
      on_exit(fn -> :gen_tcp.close(socket) end)

      assert {:ok, %{port: 23_401}} = start("a")
    end

    test "prefers the first port it is given" do
      assert {:ok, %{port: 23_405}} = start("a", port: [23_405 | Enum.to_list(@ports)])
    end

    test "comes back on the same port after a restart" do
      {:ok, _other} = start("other")
      {:ok, %{port: port}} = start("a")

      assert NervesMCP.stop_server("a") == :ok
      refute listening?(port)

      assert {:ok, %{port: ^port}} = start("a", port: [port | Enum.to_list(@ports)])
    end

    test "refuses a second server with the same id" do
      {:ok, _server} = start("a")

      assert start("a") == {:error, :already_started}
    end

    test "comes back on the same port when a client was connected" do
      # Not one of @ports, as it stays held for a while.
      port = 23_410
      {:ok, _server} = start("a", port: port)
      {:ok, client} = :gen_tcp.connect(~c"localhost", port, [:binary, active: false])
      :ok = :gen_tcp.send(client, "GET / HTTP/1.1\r\nhost: localhost\r\n\r\n")
      {:ok, _response} = :gen_tcp.recv(client, 0, 1_000)

      :ok = NervesMCP.stop_server("a")
      :gen_tcp.close(client)

      # The closed connection still holds the port for a listen of its own.
      assert :gen_tcp.listen(port, ip: :loopback) == {:error, :eaddrinuse}
      assert {:ok, %{port: ^port}} = start("a", port: [port | Enum.to_list(@ports)])
    end

    test "skips a port something else is listening on at every address" do
      {:ok, socket} = :gen_tcp.listen(23_400, ip: :any, reuseaddr: true)
      on_exit(fn -> :gen_tcp.close(socket) end)

      assert {:ok, %{port: 23_401}} = start("a")
    end

    test "a stopped server is gone right away" do
      for _ <- 1..50 do
        assert {:ok, _server} = start("a")
        assert :ok = NervesMCP.stop_server("a")
        assert NervesMCP.server("a") == nil
        refute Enum.any?(NervesMCP.servers(), &(&1.id == "a"))
      end
    end

    test "reports when no port is free" do
      {:ok, _server} = start("a", port: 23_400)

      assert start("b", port: 23_400) == {:error, :no_free_port}
    end

    test "starts without devices, and with those of a config" do
      assert {:ok, _server} = start("a")
      assert NervesMCP.config("a") == {:ok, %{"devices" => %{}}}
      assert NervesMCP.devices("a") == {:ok, []}

      assert {:ok, _server} =
               start("b", config: %{devices: %{one: uart("one"), two: uart("two")}})

      assert {:ok, %{"devices" => %{"one" => %{"type" => "uart"}, "two" => _two}}} =
               NervesMCP.config("b")
    end

    test "refuses a config that cannot be used, without trying every port" do
      assert {:error, {:invalid_config, _}} = start("a", config: %{"devices" => %{"x" => %{}}})
      assert {:error, {:invalid_config, _}} = start("a", config: %{"devices" => []})
      assert {:error, {:invalid_config, _}} = start("a", config: %{"device" => %{}})
      assert NervesMCP.server("a") == nil
    end

    test "refuses a password when there is no sshpass to pass it with" do
      device = %{"type" => "ssh", "host" => "127.0.0.1", "pass" => "s", "connect" => false}
      config = %{"devices" => %{"x" => device}}

      if System.find_executable("sshpass") do
        assert {:ok, _server} = start("a", config: config)
      else
        assert {:error, {:invalid_config, message}} = start("a", config: config)
        assert message =~ "sshpass"
      end
    end

    @tag :tmp_dir
    test "refuses output options that cannot work", %{tmp_dir: tmp_dir} do
      file = Path.join(tmp_dir, "file")
      File.write!(file, "")

      assert {:error, {:invalid_option, ":on_output" <> _}} = start("a", on_output: :nope)

      assert {:error, {:invalid_option, ":on_output" <> _}} =
               start("a", on_output: fn _data -> :ok end)

      assert {:error, {:invalid_option, "cannot use log directory" <> _}} =
               start("a", log_dir: file)
    end

    test "listens on loopback unless told otherwise" do
      on_exit(fn -> NervesMCP.stop_server("a") end)

      assert {:ok, %{port: port}} = NervesMCP.start_server("a", port: @ports)

      assert {:ok, {{127, 0, 0, 1}, ^port}} =
               ThousandIsland.listener_info(bandit_pid("a"))
    end
  end

  describe "running servers" do
    test "are listed and looked up by id" do
      {:ok, a} = start("a")
      {:ok, b} = start("b")

      assert NervesMCP.server("a") == a
      assert NervesMCP.server("missing") == nil
      assert Enum.sort_by(NervesMCP.servers(), & &1.id) == [a, b]
    end

    test "stopping one leaves the others running" do
      {:ok, a} = start("a", config: config(["one"]))
      {:ok, b} = start("b", config: config(["one"]))

      assert NervesMCP.stop_server("a") == :ok

      refute listening?(a.port)
      assert listening?(b.port)
      assert NervesMCP.servers() == [b]
      assert NervesMCP.stop_server("a") == {:error, :not_found}
      assert Connection.whereis("a", "one") == nil
      assert is_pid(Connection.whereis("b", "one"))
    end

    test "each has devices of its own, which may share ids" do
      {:ok, _a} = start("a", config: config(["one", "two"]))
      {:ok, _b} = start("b", config: config(["one"]))

      NervesMCP.History.push({"a", "one"}, "from a")

      assert NervesMCP.History.get({"a", "one"}) == "from a"
      assert NervesMCP.History.get({"b", "one"}) == ""
      assert NervesMCP.History.get({"a", "two"}) == ""

      assert :ok = NervesMCP.remove_device("a", "one")
      assert {:ok, %{"devices" => %{"one" => _one}}} = NervesMCP.config("b")
    end

    test "are told apart from one that is not running" do
      assert {:error, "there is no NervesMCP server" <> _} = NervesMCP.config("missing")
      assert {:error, "there is no NervesMCP server" <> _} = NervesMCP.devices("missing")

      assert {:error, "there is no NervesMCP server" <> _} =
               NervesMCP.add_device("missing", "a", uart("a"))

      assert {:error, "there is no NervesMCP server" <> _} = NervesMCP.load_config("missing", %{})
    end
  end

  describe "devices" do
    test "are added under an id that must be free" do
      {:ok, _server} = start("a")

      assert NervesMCP.add_device("a", "bench", uart("bench")) == :ok

      assert NervesMCP.add_device("a", :attic, %{type: :ssh, host: "attic.local", connect: false}) ==
               :ok

      assert {:error, ~s(there already is a device "bench") <> _} =
               NervesMCP.add_device("a", "bench", uart("other"))

      assert {:error, ~s(there already is a device "attic") <> _} =
               NervesMCP.add_device("a", "attic", uart("other"))

      assert {:error, ~s(device "x" needs a "type") <> _} = NervesMCP.add_device("a", "x", %{})
      assert {:error, "a device id must be" <> _} = NervesMCP.add_device("a", "", uart("x"))

      assert NervesMCP.config("a") ==
               {:ok,
                %{
                  "devices" => %{
                    "bench" => %{
                      "type" => "uart",
                      "port" => "/dev/nerves-mcp-test-bench",
                      "speed" => 115_200,
                      "connect" => true
                    },
                    "attic" => %{
                      "type" => "ssh",
                      "host" => "attic.local",
                      "user" => "root",
                      "port" => 22,
                      "connect" => false
                    }
                  }
                }}
    end

    test "are removed, which frees the id" do
      {:ok, _server} = start("a", config: config(["one", "two"]))
      pid = Connection.whereis("a", "one")

      assert NervesMCP.remove_device("a", "one") == :ok
      refute Process.alive?(pid)
      assert Connection.whereis("a", "one") == nil
      assert {:ok, %{"devices" => devices}} = NervesMCP.config("a")
      assert Map.keys(devices) == ["two"]

      assert {:error, ~s(there is no device "one", the devices are: "two")} =
               NervesMCP.remove_device("a", "one")

      assert NervesMCP.add_device("a", "one", uart("one")) == :ok
    end

    test "are disconnected and connected, which the config says" do
      {:ok, _server} = start_fake("a", ["one", "two"])
      assert_receive {:opened, _one}
      assert_receive {:opened, _two}
      assert link("a", "one") == :connected

      assert NervesMCP.disconnect_device("a", "one") == :ok
      assert_receive :closed
      assert link("a", "one") == :disconnected
      assert link("a", "two") == :connected
      assert {:error, "Device is disconnected" <> _} = Connection.eval("a", "one", "1")

      assert {:ok,
              %{"devices" => %{"one" => %{"connect" => false}, "two" => %{"connect" => true}}}} =
               NervesMCP.config("a")

      assert NervesMCP.connect_device("a", "one") == :ok
      assert_receive {:opened, _one}
      assert link("a", "one") == :connected
      assert {:ok, %{"devices" => %{"one" => %{"connect" => true}}}} = NervesMCP.config("a")

      assert {:error, ~s(there is no device "three") <> _} =
               NervesMCP.connect_device("a", "three")

      assert {:error, ~s(there is no device "three") <> _} =
               NervesMCP.disconnect_device("a", "three")
    end

    test "that are not to connect are left alone until they are connected" do
      {:ok, _server} =
        start_fake("a", [],
          config: %{"devices" => %{"one" => Map.put(uart("one"), "connect", false)}}
        )

      refute_receive {:opened, _one}, 50
      assert link("a", "one") == :disconnected

      assert NervesMCP.connect_device("a", "one") == :ok
      assert_receive {:opened, _one}
    end

    test "that cannot be reached are tried again, and say when" do
      {:ok, _server} = start("a", config: config(["one"]))

      assert {:ok, [%{id: "one", link: :retrying, retry_in_ms: wait, last_error: error}]} =
               NervesMCP.devices("a")

      assert wait <= 1_000
      assert error =~ "enoent"
      assert {:error, "Device not connected" <> _} = Connection.eval("a", "one", "1 + 1")
    end

    test "are listed in order of id with where each stands" do
      {:ok, _server} = start_fake("a", ["b", "a"])

      assert {:ok, [%{id: "a"} = a, %{id: "b"}]} = NervesMCP.devices("a")

      assert %{
               type: "uart",
               description: "serial /dev/nerves-mcp-test-a @ 115200",
               connect: true,
               link: :connected,
               retry_in_ms: nil,
               last_error: nil,
               mode: mode,
               log_file: nil
             } = a

      assert mode in [:unknown, :down]
    end

    test "a device that is not there is reported instead of crashing" do
      {:ok, _server} = start("a")

      assert {:error, "Device connection not available" <> _} =
               Connection.eval("a", "missing", "1 + 1")

      assert {:error, "Device connection not available" <> _} =
               Connection.eval("missing", "a", "1 + 1")

      assert Connection.probe("a", "missing") == :down
      assert Connection.type("a", "missing") == nil
    end
  end

  describe "load_config/2" do
    test "replaces the devices, and gives the config as it is then" do
      {:ok, _server} = start("a", config: config(["one", "two"]))

      assert {:ok, config} =
               NervesMCP.load_config("a", %{devices: %{two: uart("two"), three: uart("three")}})

      assert config |> Map.fetch!("devices") |> Map.keys() |> Enum.sort() == ["three", "two"]
      assert NervesMCP.config("a") == {:ok, config}

      assert Connection.whereis("a", "one") == nil
      assert is_pid(Connection.whereis("a", "three"))
    end

    test "leaves a device that did not change alone, and starts one that did over" do
      {:ok, _server} = start("a", config: config(["same", "changed", "switched"]))
      same = Connection.whereis("a", "same")
      changed = Connection.whereis("a", "changed")
      switched = Connection.whereis("a", "switched")

      assert {:ok, _config} =
               NervesMCP.load_config("a", %{
                 "devices" => %{
                   "same" => uart("same"),
                   "changed" => Map.put(uart("changed"), "speed", 9600),
                   "switched" => Map.put(uart("switched"), "connect", false)
                 }
               })

      assert Connection.whereis("a", "same") == same
      assert Connection.whereis("a", "switched") == switched
      assert link("a", "switched") == :disconnected

      refute Process.alive?(changed)
      assert is_pid(Connection.whereis("a", "changed"))
    end

    test "changes nothing when the config cannot be used" do
      {:ok, _server} = start("a", config: config(["one"]))
      one = Connection.whereis("a", "one")

      assert {:error, ~s(device "two" needs a "type") <> _} =
               NervesMCP.load_config("a", %{"devices" => %{"two" => %{}}})

      assert {:error, _message} =
               NervesMCP.load_config("a", %{"devices" => %{"a" => uart("a"), a: uart("a")}})

      assert NervesMCP.config("a") == start_config(["one"])
      assert Connection.whereis("a", "one") == one
    end

    test "what config/1 gives can be loaded into another server" do
      {:ok, _a} = start("a", config: config(["one", "two"]))
      {:ok, _b} = start("b")
      :ok = NervesMCP.disconnect_device("a", "two")
      {:ok, config} = NervesMCP.config("a")

      assert NervesMCP.load_config("b", config |> JSON.encode!() |> JSON.decode!()) ==
               {:ok, config}

      assert link("b", "two") == :disconnected
    end
  end

  defp start_config(names), do: NervesMCP.Config.normalize(config(names))

  describe "output" do
    test "of each device goes to the function with its id" do
      test = self()
      {:ok, _server} = start_fake("a", ["one", "two"], on_output: &send(test, {:output, &1, &2}))

      send(Connection.whereis("a", "two"), {:device, "hello"})

      assert_receive {:output, "two", "hello"}
      assert NervesMCP.History.get({"a", "two"}) == "hello"
      assert NervesMCP.History.get({"a", "one"}) == ""
    end

    @tag :tmp_dir
    test "of each device goes to a file of its own in the log directory", %{tmp_dir: tmp_dir} do
      dir = Path.join(tmp_dir, "logs")
      {:ok, _server} = start_fake("a", ["one"], log_dir: dir)
      :ok = NervesMCP.add_device("a", "../two two", uart("two"))

      send(Connection.whereis("a", "one"), {:device, "from one"})
      send(Connection.whereis("a", "../two two"), {:device, "from two"})

      assert {:ok, [%{id: "../two two", log_file: two}, %{id: "one", log_file: one}]} =
               NervesMCP.devices("a")

      # Reading the state makes sure the output was handled.
      :sys.get_state(Connection.whereis("a", "one"))
      :sys.get_state(Connection.whereis("a", "../two two"))

      assert Path.dirname(one) == dir
      assert Path.dirname(two) == dir
      assert File.read!(one) == "from one"
      assert File.read!(two) == "from two"
    end
  end

  describe "MCP" do
    test "a server answers on its own port for its own devices" do
      {:ok, _a} = start("a", config: config(["one"]))
      {:ok, _b} = start("b", config: config(["two"]))

      assert %{"result" => %{"serverInfo" => %{"name" => "nerves-mcp"}}} =
               rpc("a", "initialize", %{
                 protocolVersion: "2025-03-26",
                 capabilities: %{},
                 clientInfo: %{name: "test", version: "1"}
               })

      assert {:ok, a} = tool("a", "list_devices")
      assert a =~ ~s("one": serial /dev/nerves-mcp-test-one @ 115200, link not open)
      refute a =~ "two"

      assert {:ok, b} = tool("b", "list_devices")
      assert b =~ ~s("two")
      refute b =~ "one"
    end

    test "offers the same tools whatever the devices are" do
      {:ok, _a} = start("a")

      assert tool_names("a") == [
               "add_device",
               "connect_device",
               "device_eval",
               "device_eval_output",
               "device_shell_eval",
               "device_shell_eval_output",
               "device_status",
               "disconnect_device",
               "get_config",
               "grep_dmesg",
               "grep_ring_logger",
               "is_device_up",
               "is_device_updated_to",
               "list_devices",
               "load_config",
               "remove_device"
             ]

      assert {:ok, "There are no devices" <> _} = tool("a", "list_devices")
    end

    test "leaves the tools that change the devices out when told to" do
      {:ok, _a} = start("a", config: config(["one"]), config_tools: false)

      names = tool_names("a")
      refute "add_device" in names
      refute "remove_device" in names
      refute "load_config" in names
      assert "get_config" in names
      assert "connect_device" in names

      assert {:invalid, "Tool not found" <> _} = tool("a", "remove_device", %{device: "one"})
      assert {:ok, %{"devices" => %{"one" => _one}}} = NervesMCP.config("a")
    end

    test "every tool that works on a device needs to be told which" do
      {:ok, _a} = start("a", config: config(["one"]))

      for {name, arguments} <- [
            {"device_status", %{}},
            {"device_eval", %{code: "1"}},
            {"device_eval_output", %{code: "1"}},
            {"device_shell_eval", %{command: "ls"}},
            {"device_shell_eval_output", %{command: "ls"}},
            {"grep_dmesg", %{pattern: "a"}},
            {"grep_ring_logger", %{pattern: "a"}},
            {"is_device_up", %{}},
            {"is_device_updated_to", %{expected_uuid: "a"}},
            {"connect_device", %{}},
            {"disconnect_device", %{}},
            {"remove_device", %{}}
          ] do
        assert {:invalid, "device is required"} = tool("a", name, arguments)

        assert {:error, ~s(there is no device "two", the devices are: "one")} =
                 tool("a", name, Map.put(arguments, :device, "two"))
      end
    end

    test "evaluates on the device that was named" do
      {:ok, _a} = start_fake("a", ["one", "two"])

      call = Task.async(fn -> tool("a", "device_eval", %{device: "two", code: "1 + 1"}) end)
      payload = answer("2")

      assert Task.await(call) == {:ok, "2"}
      assert payload =~ "1 + 1"
      assert NervesMCP.History.get({"a", "two"}) =~ "_START\n2\n"
      assert NervesMCP.History.get({"a", "one"}) == ""
    end

    test "says what to use on a device that does not run what a tool needs" do
      {:ok, _a} = start_fake("a", ["one"])
      id = {"a", "one"}

      # A probe that gets something back that is no answer finds a shell.
      refresh = Task.async(fn -> NervesMCP.DeviceProbe.refresh(id, 100) end)
      assert_receive {:written, _probe}
      send(Connection.whereis("a", "one"), {:device, "login: "})
      assert {:shell, _detail} = Task.await(refresh)
      assert NervesMCP.DeviceProbe.mode(id) == :shell

      # It is probed again before the tool is refused.
      call = Task.async(fn -> tool("a", "device_eval", %{device: "one", code: "1"}) end)
      assert_receive {:written, _probe}
      send(Connection.whereis("a", "one"), {:device, "login: "})

      assert {:error, ~s(Device "one" answers but does not run Elixir) <> _} =
               Task.await(call, 10_000)

      # And is used when the probe finds that it has changed.
      call = Task.async(fn -> tool("a", "device_eval", %{device: "one", code: "1 + 1"}) end)
      answer(~s("uuid-1"))
      answer("2")
      assert Task.await(call) == {:ok, "2"}

      call = Task.async(fn -> tool("a", "device_shell_eval", %{device: "one", command: "ls"}) end)
      answer(~s("uuid-1"))
      assert {:error, ~s(Device "one" runs Elixir) <> _} = Task.await(call)
    end

    test "reports the link and what was detected on a device" do
      {:ok, _a} = start("a", config: config(["one"]))

      assert {:ok, text} = tool("a", "device_status", %{device: "one", refresh: true})
      assert text =~ "Link: not open (next try in 1s, or now with connect_device"
      assert text =~ "Detected mode: down"
    end

    test "adds, disconnects, connects and removes devices" do
      {:ok, _a} = start_fake("a", [])

      assert tool("a", "add_device", %{id: "bench", device: uart("bench")}) == {:ok, "ok"}
      assert_receive {:opened, _bench}

      assert {:error, ~s(there already is a device "bench") <> _} =
               tool("a", "add_device", %{id: "bench", device: uart("bench")})

      assert {:error, ~s(device "x" has "type" "pigeon") <> _} =
               tool("a", "add_device", %{id: "x", device: %{type: "pigeon"}})

      assert tool("a", "disconnect_device", %{device: "bench"}) == {:ok, "ok"}
      assert_receive :closed
      assert {:ok, text} = tool("a", "list_devices")
      assert text =~ ~s("bench": serial /dev/nerves-mcp-test-bench @ 115200, link disconnected)

      assert tool("a", "connect_device", %{device: "bench"}) == {:ok, "ok"}
      assert_receive {:opened, _bench}

      assert tool("a", "remove_device", %{device: "bench"}) == {:ok, "ok"}
      assert NervesMCP.devices("a") == {:ok, []}
    end

    test "loads a config and gives it back, without the passwords" do
      {:ok, _a} = start("a", config: config(["old"]))

      loaded = %{
        devices: %{
          bench: uart("bench"),
          attic: %{type: "ssh", host: "attic.local", pass: "secret", connect: false}
        }
      }

      result = tool("a", "load_config", %{config: loaded})

      if System.find_executable("sshpass") do
        assert {:ok, json} = result
        refute json =~ "secret"

        assert {:ok, ^json} = tool("a", "get_config")

        assert %{"devices" => %{"attic" => attic, "bench" => _bench} = devices} =
                 JSON.decode!(json)

        assert map_size(devices) == 2

        assert attic == %{
                 "type" => "ssh",
                 "host" => "attic.local",
                 "user" => "root",
                 "port" => 22,
                 "connect" => false
               }

        # The library gives all of it, to be stored and loaded again.
        assert {:ok, %{"devices" => %{"attic" => %{"pass" => "secret"}}}} = NervesMCP.config("a")
      else
        assert {:error, message} = result
        assert message =~ "sshpass"
        assert NervesMCP.config("a") == start_config(["old"])
      end

      assert {:error, ~s(device "x" needs a "type") <> _} =
               tool("a", "load_config", %{config: %{devices: %{x: %{}}}})

      assert {:invalid, "config.devices is required"} = tool("a", "load_config", %{config: %{}})
    end
  end
end
