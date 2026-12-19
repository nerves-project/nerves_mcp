# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.FakeTransport do
  @moduledoc false

  # A device link that reports to a test process: the one named in the config,
  # or the one that called `own/0` when the config is that of a real device.
  # A function under `:open` in the config decides how opening the link goes.

  @behaviour NervesMCP.Connection.Transport

  @spec own() :: :ok
  def own(), do: :persistent_term.put(__MODULE__, self())

  @impl NervesMCP.Connection.Transport
  def open(config) do
    test = Keyword.get_lazy(config, :test, fn -> :persistent_term.get(__MODULE__) end)
    send(test, {:opened, self()})

    case Keyword.get(config, :open) do
      nil -> {:ok, test}
      open -> with :ok <- open.(), do: {:ok, test}
    end
  end

  @impl NervesMCP.Connection.Transport
  def write(test, data) do
    send(test, {:written, IO.iodata_to_binary(data)})
    :ok
  end

  @impl NervesMCP.Connection.Transport
  def close(test) do
    send(test, :closed)
    :ok
  end

  @impl NervesMCP.Connection.Transport
  def handle_message(_test, {:device, data}), do: {:data, data}
  def handle_message(_test, {:device_lost, reason}), do: {:closed, reason}
  def handle_message(_test, _message), do: :ignore

  @impl NervesMCP.Connection.Transport
  def frame(text), do: text <> "\n"
end
