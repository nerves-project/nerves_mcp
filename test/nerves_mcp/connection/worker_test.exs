# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Connection.WorkerTest do
  use ExUnit.Case, async: true

  alias NervesMCP.Connection

  @moduletag capture_log: true

  # The worker is known by a server and a device, here this module and the test.
  @server __MODULE__

  setup context do
    id = context.test
    start_supervised!({NervesMCP.History, id: {@server, id}})

    worker =
      start_supervised!(
        {Connection.Worker,
         id: {@server, id},
         type: :uart,
         transport: NervesMCP.FakeTransport,
         config: [test: self()]}
      )

    assert_receive {:opened, ^worker}
    %{id: id, worker: worker}
  end

  defp request(fun), do: Task.async(fun)

  defp sent_marker() do
    assert_receive {:written, payload}
    [_all, marker] = Regex.run(~r/([0-9A-F]{16})_START/, payload)
    marker
  end

  defp answer(worker, marker, text, ending \\ "END") do
    send(worker, {:device, "#{marker}_START\n#{text}\n#{marker}_#{ending}\n"})
  end

  test "answers a request with what the device printed", %{id: id, worker: worker} do
    task = request(fn -> Connection.eval(@server, id, "1 + 1") end)
    answer(worker, sent_marker(), "2")

    assert Task.await(task) == {:ok, "2"}
  end

  test "reports failed evaluation as an error", %{id: id, worker: worker} do
    task = request(fn -> Connection.eval(@server, id, "raise :boom") end)
    answer(worker, sent_marker(), "** (ArgumentError) boom", "FAIL")

    assert Task.await(task) == {:error, "** (ArgumentError) boom"}
  end

  test "puts an answer together from pieces", %{id: id, worker: worker} do
    task = request(fn -> Connection.eval(@server, id, "1 + 1") end)
    marker = sent_marker()

    for piece <- ["#{marker}_ST", "ART\n4", "2\n#{marker}_E", "ND\n"] do
      send(worker, {:device, piece})
    end

    assert Task.await(task) == {:ok, "42"}
  end

  test "hands device output to every output function, even after one fails", %{id: id} do
    test = self()
    id = {id, :outputs}
    start_supervised!({NervesMCP.History, id: {@server, id}}, id: :outputs_history)

    worker =
      start_supervised!(
        {Connection.Worker,
         id: {@server, id},
         type: :uart,
         transport: NervesMCP.FakeTransport,
         config: [test: test],
         outputs: [fn _data -> raise "boom" end, &send(test, {:output, &1})]},
        id: :outputs_worker
      )

    assert_receive {:opened, ^worker}

    send(worker, {:device, "booting"})
    assert_receive {:output, "booting"}

    task = request(fn -> Connection.eval(@server, id, "1 + 1") end)
    answer(worker, sent_marker(), "2")
    assert Task.await(task) == {:ok, "2"}
    assert_receive {:output, answered}
    assert answered =~ "_START\n2\n"
  end

  test "runs requests one at a time, in order", %{id: id, worker: worker} do
    first = request(fn -> Connection.eval(@server, id, ":first") end)
    first_marker = sent_marker()

    second = request(fn -> Connection.eval(@server, id, ":second") end)
    refute_receive {:written, _payload}, 50

    answer(worker, first_marker, ":first")
    answer(worker, sent_marker(), ":second")

    assert Task.await(first) == {:ok, ":first"}
    assert Task.await(second) == {:ok, ":second"}
  end

  test "times out a request and carries on with the next", %{id: id, worker: worker} do
    assert {:error, "Timeout" <> _} = Connection.eval(@server, id, "slow", 10)
    _stale = sent_marker()

    task = request(fn -> Connection.eval(@server, id, ":next") end)
    answer(worker, sent_marker(), ":next")

    assert Task.await(task) == {:ok, ":next"}
  end

  test "ignores a late answer to a request that timed out", %{id: id, worker: worker} do
    assert {:error, "Timeout" <> _} = Connection.eval(@server, id, "slow", 10)
    stale = sent_marker()

    task = request(fn -> Connection.eval(@server, id, ":next") end)
    marker = sent_marker()
    answer(worker, stale, ":late")
    answer(worker, marker, ":next")

    assert Task.await(task) == {:ok, ":next"}
  end

  test "answers everything waiting when the link is lost, then reopens", context do
    %{id: id, worker: worker} = context
    first = request(fn -> Connection.eval(@server, id, ":first") end)
    _marker = sent_marker()
    # Sent from this process so it is sure to be queued before the link goes.
    second = :gen_server.send_request(worker, {:eval, ":second", 15_000})

    send(worker, {:device_lost, :unplugged})

    assert {:error, "Device connection lost" <> _} = Task.await(first)

    assert {:reply, {:error, "Device connection lost" <> _}} =
             :gen_server.receive_response(second, 1_000)

    assert_receive :closed
    assert {:error, "Device not connected" <> _} = Connection.eval(@server, id, "1")

    send(worker, :reconnect)
    assert_receive {:opened, ^worker}
  end

  test "probe tells an answering device from a silent or noisy one", %{id: id, worker: worker} do
    task = request(fn -> Connection.probe(@server, id) end)
    answer(worker, sent_marker(), ~s|"uuid-1"|)
    assert Task.await(task) == {:ok, ~s|"uuid-1"|}

    task = request(fn -> Connection.probe(@server, id) end)
    answer(worker, sent_marker(), "** (UndefinedFunctionError)", "FAIL")
    assert Task.await(task) == {:eval_error, "** (UndefinedFunctionError)"}

    assert Connection.probe(@server, id, 10) == :down
    _marker = sent_marker()

    task = request(fn -> Connection.probe(@server, id, 50) end)
    _marker = sent_marker()
    send(worker, {:device, "login: "})
    assert Task.await(task) == :noise
  end

  test "probe stays out of the way of a request in flight", %{id: id, worker: worker} do
    task = request(fn -> Connection.eval(@server, id, "1 + 1") end)
    marker = sent_marker()

    assert Connection.probe(@server, id) == :busy

    answer(worker, marker, "2")
    assert Task.await(task) == {:ok, "2"}
  end

  test "probe stays out of a line being typed at the console", %{id: id, worker: worker} do
    Connection.send_raw(@server, id, "IO.puts(")
    assert_receive {:written, "IO.puts("}
    assert Connection.probe(@server, id) == :busy

    Connection.send_raw(@server, id, "1)\r")
    assert_receive {:written, "1)\r"}
    assert Connection.probe(@server, id) == :busy

    :ok = Connection.attach_console(@server, id)
    :ok = Connection.detach_console(@server, id)
    task = request(fn -> Connection.probe(@server, id) end)
    answer(worker, sent_marker(), ~s|"uuid-1"|)
    assert Task.await(task) == {:ok, ~s|"uuid-1"|}
  end

  test "firmware_uuid/2 only accepts a UUID", %{id: id, worker: worker} do
    task = request(fn -> Connection.firmware_uuid(@server, id) end)
    answer(worker, sent_marker(), ~s|"1234-abcd"|)
    assert Task.await(task) == {:ok, "1234-abcd"}

    task = request(fn -> Connection.firmware_uuid(@server, id) end)
    answer(worker, sent_marker(), "nil")
    assert {:error, "device has no firmware UUID" <> _} = Task.await(task)
  end

  test "passes device output on to an attached console", %{id: id, worker: worker} do
    :ok = Connection.attach_console(@server, id)
    send(worker, {:device, "hello"})
    assert_receive {:console_data, "hello"}

    :ok = Connection.detach_console(@server, id)
    send(worker, {:device, "again"})
    refute_receive {:console_data, _data}, 50
    assert NervesMCP.History.get({@server, id}) == "helloagain"
  end

  test "keeps a request and what trails it off the console", %{id: id, worker: worker} do
    :ok = Connection.attach_console(@server, id)
    task = request(fn -> Connection.eval(@server, id, "1 + 1") end)
    answer(worker, sent_marker(), "2")
    assert Task.await(task) == {:ok, "2"}

    send(worker, {:device, ":ok\niex(2)> "})
    refute_receive {:console_data, _data}, 50

    Process.send_after(worker, {:device, "later"}, 200)
    assert_receive {:console_data, "later"}, 1_000
  end

  describe "a link that cannot be opened" do
    defp failing_worker(context, opts) do
      test = self()
      id = {context.test, :failing}
      open = Keyword.get(opts, :open, fn -> {:error, :enoent} end)
      start_supervised!({NervesMCP.History, id: {@server, id}}, id: :failing_history)

      worker =
        start_supervised!(
          {Connection.Worker,
           [
             id: {@server, id},
             type: :uart,
             transport: NervesMCP.FakeTransport,
             config: [test: test, open: open]
           ] ++ Keyword.delete(opts, :open)},
          id: :failing_worker
        )

      {id, worker}
    end

    test "is tried again after a delay that doubles, up to once an hour" do
      delays = Stream.iterate(1_000, &Connection.Worker.backoff/1)

      assert Enum.take(delays, 5) == [1_000, 2_000, 4_000, 8_000, 16_000]
      assert Enum.at(delays, 11) == 2_048_000
      assert Enum.at(delays, 12) == 3_600_000
      assert Enum.at(delays, 40) == 3_600_000
    end

    test "waits longer before each try, up to the longest wait", context do
      {id, worker} = failing_worker(context, retry: [initial: 20, max: 70])

      times =
        for _try <- 1..5 do
          assert_receive {:opened, ^worker}, 1_000
          System.monotonic_time(:millisecond)
        end

      [first, second, third, fourth] =
        times |> Enum.chunk_every(2, 1, :discard) |> Enum.map(fn [a, b] -> b - a end)

      assert first >= 20
      assert second >= 40
      assert third >= 70
      assert fourth >= 70
      assert fourth < 140

      assert %{state: :retrying, retry_in_ms: wait, last_error: ":enoent"} =
               Connection.link(@server, id)

      assert wait <= 70

      assert {:error, "Device not connected (next try in 1s)"} =
               Connection.eval(@server, id, "1")
    end

    test "is tried at once when it is connected, and the waits start over", context do
      {id, worker} = failing_worker(context, retry: [initial: 60_000, max: 3_600_000])
      assert_receive {:opened, ^worker}

      assert %{retry_in_ms: wait} = Connection.link(@server, id)
      assert wait > 50_000

      assert GenServer.call(worker, :connect) == :ok
      assert_receive {:opened, ^worker}
      assert %{state: :retrying, retry_in_ms: wait} = Connection.link(@server, id)
      assert wait > 50_000 and wait <= 60_000
    end

    test "is tried at once when something waits for the device", context do
      {id, worker} = failing_worker(context, retry: [initial: 60_000, max: 3_600_000])
      assert_receive {:opened, ^worker}

      assert {:error, "reconnect failed"} = Connection.reconnect(@server, id)
      assert_receive {:opened, ^worker}
    end

    test "starts with short waits again once the device has sent something", context do
      {:ok, fail?} = Agent.start_link(fn -> true end)
      open = fn -> if Agent.get(fail?, & &1), do: {:error, :enoent}, else: :ok end
      {id, worker} = failing_worker(context, open: open, retry: [initial: 10, max: 3_600_000])

      for _try <- 1..4, do: assert_receive({:opened, ^worker}, 1_000)
      Agent.update(fail?, fn _fail? -> false end)
      assert_receive {:opened, ^worker}, 1_000
      assert %{state: :connected} = Connection.link(@server, id)

      send(worker, {:device, "hello"})
      Agent.update(fail?, fn _fail? -> true end)
      send(worker, {:device_lost, :unplugged})
      assert_receive :closed
      assert_receive {:opened, ^worker}, 1_000
      assert %{state: :retrying, retry_in_ms: wait} = Connection.link(@server, id)
      assert wait <= 20
    end
  end

  describe "a link that is disconnected" do
    test "is closed, answers what was waiting, and stays closed", %{id: id, worker: worker} do
      task = request(fn -> Connection.eval(@server, id, ":waiting") end)
      _marker = sent_marker()

      assert GenServer.call(worker, :disconnect) == :ok
      assert_receive :closed
      assert {:error, "Device was disconnected"} = Task.await(task)

      assert Connection.link(@server, id) == %{
               state: :disconnected,
               retry_in_ms: nil,
               last_error: nil
             }

      assert {:error, "Device is disconnected" <> _} = Connection.eval(@server, id, "1")
      assert Connection.probe(@server, id) == :disconnected
      assert {:error, _message} = Connection.reconnect(@server, id)

      send(worker, :reconnect)
      refute_receive {:opened, ^worker}, 50
    end

    test "is opened again when it is connected", %{id: id, worker: worker} do
      assert GenServer.call(worker, :disconnect) == :ok
      assert GenServer.call(worker, :connect) == :ok
      assert_receive {:opened, ^worker}
      assert %{state: :connected} = Connection.link(@server, id)

      assert GenServer.call(worker, :connect) == :ok
      refute_receive {:opened, ^worker}, 50
    end

    test "is not opened to begin with when the device is not to connect", context do
      test = self()
      id = {context.test, :closed}
      start_supervised!({NervesMCP.History, id: {@server, id}}, id: :closed_history)

      worker =
        start_supervised!(
          {Connection.Worker,
           id: {@server, id},
           type: :uart,
           transport: NervesMCP.FakeTransport,
           config: [test: test],
           connect: false},
          id: :closed_worker
        )

      refute_receive {:opened, ^worker}, 50
      assert %{state: :disconnected} = Connection.link(@server, id)
    end
  end
end
