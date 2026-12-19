# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Tools.LoadConfig do
  @moduledoc false

  @behaviour EMCP.Tool

  alias NervesMCP.Config
  alias NervesMCP.Devices
  alias NervesMCP.Instance
  alias NervesMCP.Tools

  @impl EMCP.Tool
  def name(), do: "load_config"

  @impl EMCP.Tool
  def description(),
    do:
      "Replace the whole config. Devices that are not in the new config are removed, " <>
        "new ones are added, and those that are the same in both keep their link. " <>
        "Returns the config as it is then. Use add_device to add to what is there"

  @impl EMCP.Tool
  def input_schema() do
    %{
      type: :object,
      properties: %{config: Tools.DeviceSchema.config()},
      required: [:config]
    }
  end

  @impl EMCP.Tool
  def call(_conn, args) do
    case Devices.load(Instance.current(), args["config"]) do
      {:ok, config} -> Tools.text(JSON.encode!(Config.redact(config)))
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end
