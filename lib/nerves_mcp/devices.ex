# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Devices do
  @moduledoc false

  # Keeps a server's config and makes the running devices match it. Every
  # change to the set of devices goes through here, one at a time, which is
  # what keeps device ids unique.

  use GenServer

  alias NervesMCP.Config
  alias NervesMCP.Connection
  alias NervesMCP.Device
  alias NervesMCP.DeviceProbe
  alias NervesMCP.Instance

  require Logger

  @timeout 30_000

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    server = Keyword.fetch!(opts, :server)
    GenServer.start_link(__MODULE__, opts, name: Instance.via(server, :devices))
  end

  @doc "Makes the devices of a server those of `config`, and returns the config as it is then."
  @spec load(term(), map()) :: {:ok, Config.t()} | {:error, String.t()}
  def load(server, config), do: call(server, {:load, config})

  @spec add(term(), term(), map()) :: :ok | {:error, String.t()}
  def add(server, id, device), do: call(server, {:add, id, device})

  @spec remove(term(), term()) :: :ok | {:error, String.t()}
  def remove(server, id), do: call(server, {:remove, id})

  @spec connect(term(), term()) :: :ok | {:error, String.t()}
  def connect(server, id), do: call(server, {:switch, id, true})

  @spec disconnect(term(), term()) :: :ok | {:error, String.t()}
  def disconnect(server, id), do: call(server, {:switch, id, false})

  @spec config(term()) :: {:ok, Config.t()} | {:error, String.t()}
  def config(server) do
    with {:ok, snapshot} <- call(server, :snapshot), do: {:ok, %{"devices" => snapshot.devices}}
  end

  @doc "Says whether a server has a device, with a message that helps when it does not."
  @spec fetch(term(), term()) :: {:ok, String.t()} | {:error, String.t()}
  def fetch(server, id) when is_binary(id) do
    with :error <- Instance.lookup(Instance.device(server, id), :device),
         {:ok, %{"devices" => devices}} <- config(server) do
      if Map.has_key?(devices, id), do: {:ok, id}, else: {:error, unknown(id, devices)}
    else
      {:ok, _pid, _value} -> {:ok, id}
      {:error, _message} = error -> error
    end
  end

  def fetch(_server, id), do: {:error, "a device id must be a string, got: #{inspect(id)}"}

  @doc "Where each device stands: how it is reached, its link and what was detected on it."
  @spec list(term()) :: {:ok, [NervesMCP.device_status()]} | {:error, String.t()}
  def list(server) do
    with {:ok, snapshot} <- call(server, :snapshot) do
      {:ok,
       for {id, device} <- Enum.sort(snapshot.devices) do
         status(server, id, device, snapshot.log_dir)
       end}
    end
  end

  # Asked from the caller's process, so a slow device holds nothing else up.
  defp status(server, id, device, log_dir) do
    link = Connection.link(server, id)
    probe = DeviceProbe.status(Instance.device(server, id))

    %{
      id: id,
      type: device["type"],
      description: Config.describe(device),
      connect: device["connect"],
      link: link.state,
      retry_in_ms: link.retry_in_ms,
      last_error: link.last_error,
      mode: probe.mode,
      detail: probe.detail,
      log_file: log_file(log_dir, id)
    }
  end

  @doc "Checks a config, and that this machine has what its devices need."
  @spec check(map()) :: {:ok, Config.t()} | {:error, String.t()}
  def check(config) do
    with {:ok, %{"devices" => devices} = config} <- Config.normalize(config),
         :ok <- usable(Enum.sort(devices)) do
      {:ok, config}
    end
  end

  defp usable([]), do: :ok

  defp usable([{id, device} | rest]) do
    case Connection.validate(Config.connection(device)) do
      :ok -> usable(rest)
      {:error, message} -> {:error, "device #{inspect(id)} cannot work: #{message}"}
    end
  end

  defp call(server, message) do
    GenServer.call(Instance.via(server, :devices), message, @timeout)
  catch
    :exit, {:noproc, _call} -> {:error, "there is no NervesMCP server #{inspect(server)}"}
  end

  defp unknown(id, devices) when map_size(devices) == 0,
    do: "there is no device #{inspect(id)}, and no other device either"

  defp unknown(id, devices) do
    known = devices |> Map.keys() |> Enum.sort() |> Enum.map_join(", ", &inspect/1)
    "there is no device #{inspect(id)}, the devices are: #{known}"
  end

  @impl GenServer
  def init(opts) do
    state = %{
      server: Keyword.fetch!(opts, :server),
      devices: %{},
      on_output: Keyword.get(opts, :on_output),
      log_dir: Keyword.get(opts, :log_dir),
      # Set by tests only.
      extra: Keyword.take(opts, [:retry, :transport])
    }

    # When this process is started again, the devices of the one before it are
    # still running, and what it knew of them is gone.
    for {_id, pid, _type, _modules} <- DynamicSupervisor.which_children(supervisor(state)) do
      DynamicSupervisor.terminate_child(supervisor(state), pid)
    end

    case check(Keyword.get(opts, :config, Config.new())) do
      {:ok, %{"devices" => devices}} ->
        {state, failures} = replace(state, devices)
        Enum.each(failures, &Logger.error("NervesMCP #{inspect(state.server)}: #{&1}"))
        {:ok, state}

      {:error, message} ->
        {:stop, {:invalid_config, message}}
    end
  end

  @impl GenServer
  def handle_call(:snapshot, _from, state) do
    {:reply, {:ok, Map.take(state, [:devices, :log_dir])}, state}
  end

  def handle_call({:load, config}, _from, state) do
    case check(config) do
      {:ok, %{"devices" => devices}} ->
        case replace(state, devices) do
          {state, []} -> {:reply, {:ok, %{"devices" => state.devices}}, state}
          {state, failures} -> {:reply, {:error, Enum.join(failures, "; ")}, state}
        end

      {:error, _message} = error ->
        {:reply, error, state}
    end
  end

  def handle_call({:add, id, device}, _from, state) do
    with {:ok, id} <- Config.normalize_id(id),
         :ok <- free(state, id),
         {:ok, %{"devices" => %{^id => device}}} <- check(%{"devices" => %{id => device}}),
         :ok <- start(state, id, device) do
      {:reply, :ok, put_in(state.devices[id], device)}
    else
      {:error, _message} = error -> {:reply, error, state}
    end
  end

  def handle_call({:remove, id}, _from, state) do
    case known(state, id) do
      {:ok, id} ->
        stop(state, id)
        {:reply, :ok, %{state | devices: Map.delete(state.devices, id)}}

      {:error, _message} = error ->
        {:reply, error, state}
    end
  end

  def handle_call({:switch, id, connect?}, _from, state) do
    with {:ok, id} <- known(state, id),
         device = Map.put(state.devices[id], "connect", connect?),
         :ok <- switch(state, id, device) do
      {:reply, :ok, put_in(state.devices[id], device)}
    else
      {:error, _message} = error -> {:reply, error, state}
    end
  end

  defp free(state, id) do
    if Map.has_key?(state.devices, id) do
      {:error, "there already is a device #{inspect(id)}, ids must be unique"}
    else
      :ok
    end
  end

  defp known(state, id) do
    with {:ok, id} <- Config.normalize_id(id) do
      if Map.has_key?(state.devices, id),
        do: {:ok, id},
        else: {:error, unknown(id, state.devices)}
    end
  end

  # Devices that are to stay as they are keep their link, and with it whatever
  # is going on over it.
  defp replace(state, wanted) do
    {kept, dropped} =
      Map.split_with(state.devices, fn {id, device} -> same_link?(device, wanted[id]) end)

    for id <- Map.keys(dropped), do: stop(state, id)

    wanted
    |> Enum.sort()
    |> Enum.reduce({%{state | devices: %{}}, []}, fn {id, device}, {state, failures} ->
      case bring_up(state, id, device, kept[id]) do
        :ok -> {put_in(state.devices[id], device), failures}
        {:error, message} -> {state, failures ++ [message]}
      end
    end)
  end

  defp same_link?(_device, nil), do: false

  defp same_link?(device, wanted),
    do: Map.delete(device, "connect") == Map.delete(wanted, "connect")

  defp bring_up(state, id, device, nil), do: start(state, id, device)

  defp bring_up(state, id, device, running) do
    if running["connect"] == device["connect"], do: :ok, else: switch(state, id, device)
  end

  defp start(state, id, device) do
    spec =
      {Device,
       [id: Instance.device(state.server, id), device: device, outputs: outputs(state, id)] ++
         state.extra}

    case DynamicSupervisor.start_child(supervisor(state), spec) do
      {:ok, _pid} ->
        :ok

      {:error, reason} ->
        {:error, "device #{inspect(id)} could not be started: #{inspect(reason)}"}
    end
  end

  defp stop(state, id) do
    with {:ok, pid, _value} <- Instance.lookup(Instance.device(state.server, id), :device) do
      DynamicSupervisor.terminate_child(supervisor(state), pid)
    end

    :ok
  end

  defp switch(state, id, device) do
    message = if device["connect"], do: :connect, else: :disconnect

    GenServer.call(
      Instance.via(Instance.device(state.server, id), :connection),
      message,
      @timeout
    )
  catch
    # The link is not there to be told, so it is started over as it should be.
    :exit, _reason ->
      stop(state, id)
      start(state, id, device)
  end

  defp supervisor(state), do: Instance.via(state.server, :device_supervisor)

  defp outputs(state, id) do
    callback =
      case state.on_output do
        nil -> []
        fun -> [&fun.(id, &1)]
      end

    case log_file(state.log_dir, id) do
      nil -> callback
      path -> callback ++ [&File.write!(path, &1, [:append])]
    end
  end

  # Any string can be an id, so it is encoded to make a file name of it.
  defp log_file(nil, _id), do: nil
  defp log_file(dir, id), do: Path.join(dir, URI.encode_www_form(id) <> ".log")
end
