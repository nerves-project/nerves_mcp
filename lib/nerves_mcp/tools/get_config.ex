# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Tools.GetConfig do
  @moduledoc false

  @behaviour EMCP.Tool

  alias NervesMCP.Config
  alias NervesMCP.Devices
  alias NervesMCP.Instance
  alias NervesMCP.Tools

  @impl EMCP.Tool
  def name(), do: "get_config"

  @impl EMCP.Tool
  def description(),
    do:
      "Return the config as JSON, with every device as it is now, in the form load_config takes. " <>
        "Passwords are left out"

  @impl EMCP.Tool
  def input_schema(), do: %{type: :object, properties: %{}, required: []}

  @impl EMCP.Tool
  def call(_conn, _args) do
    case Devices.config(Instance.current()) do
      {:ok, config} -> Tools.text(JSON.encode!(Config.redact(config)))
      {:error, message} -> EMCP.Tool.error(message)
    end
  end
end
