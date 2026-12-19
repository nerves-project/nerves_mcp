# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Tools.RemoveDevice do
  @moduledoc false

  @behaviour EMCP.Tool

  alias NervesMCP.Devices
  alias NervesMCP.Instance
  alias NervesMCP.Tools

  @impl EMCP.Tool
  def name(), do: "remove_device"

  @impl EMCP.Tool
  def description(),
    do: "Close the link to a device and take it out of the config"

  @impl EMCP.Tool
  def input_schema() do
    %{
      type: :object,
      properties: %{
        device: Tools.device_property()
      },
      required: [:device]
    }
  end

  @impl EMCP.Tool
  def call(_conn, args) do
    Tools.respond(Devices.remove(Instance.current(), args["device"]))
  end
end
