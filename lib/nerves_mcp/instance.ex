# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Instance do
  @moduledoc false

  # One MCP server: its HTTP listener, the devices it works with and the
  # process that keeps track of them. Every process is registered under the
  # server id, so any number of servers can run side by side.
  #
  # A device is known by `{server id, device id}`, see `device/2`. Its
  # processes are registered under that, each with a role of its own.

  use Supervisor

  @registry NervesMCP.Registry
  @current :nerves_mcp_instance

  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts) do
    id = Keyword.fetch!(opts, :id)

    info = %{
      port: Keyword.fetch!(opts, :port),
      config_tools: Keyword.get(opts, :config_tools, true)
    }

    Supervisor.start_link(__MODULE__, opts, name: via(id, :instance, info))
  end

  @impl Supervisor
  def init(opts) do
    id = Keyword.fetch!(opts, :id)

    bandit =
      [plug: {NervesMCP.Router, id}, port: Keyword.fetch!(opts, :port)] ++
        Keyword.take(opts, [:ip])

    children = [
      {Bandit, bandit},
      {DynamicSupervisor, name: via(id, :device_supervisor), strategy: :one_for_one},
      {NervesMCP.Devices,
       [server: id] ++ Keyword.take(opts, [:config, :on_output, :log_dir, :retry, :transport])}
    ]

    # Whatever follows a process that went down is built on what it knew.
    Supervisor.init(children, strategy: :rest_for_one)
  end

  @doc "What a device's processes are registered under."
  @spec device(term(), String.t()) :: {term(), String.t()}
  def device(server, device), do: {server, device}

  @spec via(term(), atom()) :: {:via, Registry, term()}
  def via(id, role), do: {:via, Registry, {@registry, {id, role}}}
  @spec via(term(), atom(), term()) :: {:via, Registry, term()}
  def via(id, role, value), do: {:via, Registry, {@registry, {id, role}, value}}

  # The registry forgets a process shortly after it is gone, not right away.
  @spec lookup(term(), atom()) :: {:ok, pid(), term()} | :error
  def lookup(id, role) do
    with [{pid, value}] <- Registry.lookup(@registry, {id, role}),
         true <- Process.alive?(pid) do
      {:ok, pid, value}
    else
      _none -> :error
    end
  end

  @spec all() :: [map()]
  def all() do
    @registry
    |> Registry.select([{{{:"$1", :instance}, :"$2", :"$3"}, [], [{{:"$1", :"$2", :"$3"}}]}])
    |> Enum.filter(fn {_id, pid, _info} -> Process.alive?(pid) end)
    |> Enum.map(fn {id, _pid, info} -> Map.put(info, :id, id) end)
  end

  # The MCP transport asks for the server definition without saying which
  # listener the request arrived on, so the router records it for the request.
  @spec put_current(term()) :: term()
  def put_current(id), do: Process.put(@current, id)
  @spec current() :: term()
  def current(), do: Process.get(@current, :default)
end
