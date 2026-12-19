# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Tools.ListDevices do
  @moduledoc false

  @behaviour EMCP.Tool

  alias NervesMCP.Devices
  alias NervesMCP.Instance
  alias NervesMCP.Tools

  @impl EMCP.Tool
  def name(), do: "list_devices"

  @impl EMCP.Tool
  def description(),
    do:
      "List the devices by id, with how each is reached, whether its link is open " <>
        "and what was detected on it. The other tools take one of these ids as `device`"

  @impl EMCP.Tool
  def input_schema(), do: %{type: :object, properties: %{}, required: []}

  @impl EMCP.Tool
  def call(_conn, _args) do
    case Devices.list(Instance.current()) do
      {:ok, []} -> Tools.text("There are no devices. Add one with add_device or load_config.")
      {:ok, devices} -> Tools.text(Enum.map_join(devices, "\n", &line/1))
      {:error, message} -> EMCP.Tool.error(message)
    end
  end

  defp line(device) do
    "#{JSON.encode!(device.id)}: #{device.description}, link #{link(device)}, " <>
      "detected #{device.mode} (#{device.detail})"
  end

  @doc "A link's state in words."
  @spec link(map()) :: String.t()
  def link(%{link: :retrying} = device) do
    next =
      case device.retry_in_ms do
        nil -> "soon"
        ms when ms < 60_000 -> "in #{div(ms + 999, 1000)}s"
        ms -> "in #{div(ms + 59_999, 60_000)}min"
      end

    error = if device.last_error, do: ", last error: #{device.last_error}", else: ""
    "not open (next try #{next}, or now with connect_device#{error})"
  end

  def link(%{link: :disconnected}), do: "disconnected (connect_device opens it)"
  def link(%{link: :connected}), do: "open"
end
