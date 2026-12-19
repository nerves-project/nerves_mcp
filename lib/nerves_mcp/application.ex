# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Application do
  @moduledoc false

  use Application

  alias EMCP.SessionStore

  require Logger

  @impl true
  def start(_type, _args) do
    # The host application may use emcp too, and have made the table already.
    if :ets.whereis(SessionStore.ETS) == :undefined, do: SessionStore.ETS.init()

    children = [
      {Registry, keys: :unique, name: NervesMCP.Registry},
      {DynamicSupervisor, name: NervesMCP.InstanceSupervisor, strategy: :one_for_one}
    ]

    opts = [strategy: :one_for_one, name: NervesMCP.Supervisor]

    with {:ok, pid} <- Supervisor.start_link(children, opts) do
      start_configured_server()
      {:ok, pid}
    end
  end

  # Devices in config.exs start the default server; otherwise servers are
  # started by `NervesMCP.start_server/2` or the CLI.
  defp start_configured_server() do
    case Application.get_env(:nerves_mcp, :devices) do
      nil ->
        :ok

      devices ->
        opts = [
          config: %{"devices" => devices},
          port: Application.get_env(:nerves_mcp, :port, NervesMCP.default_port()),
          ip: Application.get_env(:nerves_mcp, :ip, :loopback),
          log_dir: Application.get_env(:nerves_mcp, :log_dir)
        ]

        with {:error, reason} <- NervesMCP.start_server(:default, opts) do
          Logger.error("NervesMCP could not start the configured server: #{inspect(reason)}")
        end
    end
  end
end
