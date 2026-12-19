# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Device do
  @moduledoc false

  # Everything that runs for one device of a server: its link, its output
  # history and the probe that works out what is on the other end.

  use Supervisor

  alias NervesMCP.Config
  alias NervesMCP.Instance

  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts,
      name: Instance.via(Keyword.fetch!(opts, :id), :device)
    )
  end

  @impl Supervisor
  def init(opts) do
    id = Keyword.fetch!(opts, :id)
    device = Keyword.fetch!(opts, :device)
    connection = Config.connection(device)
    type = Keyword.fetch!(connection, :type)

    children = [
      {NervesMCP.History, id: id},
      {NervesMCP.Connection.Worker,
       [
         id: id,
         config: connection,
         type: type,
         transport: Keyword.get(opts, :transport, transport(type)),
         connect: device["connect"],
         outputs: Keyword.get(opts, :outputs, [])
       ] ++ Keyword.take(opts, [:retry])},
      {NervesMCP.DeviceProbe, id: id}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  defp transport(:uart), do: NervesMCP.Connection.UART
  defp transport(:ssh), do: NervesMCP.Connection.SSH
end
