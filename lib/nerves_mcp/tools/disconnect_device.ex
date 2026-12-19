# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Tools.DisconnectDevice do
  @moduledoc false

  @behaviour EMCP.Tool

  alias NervesMCP.Devices
  alias NervesMCP.Tools

  @impl EMCP.Tool
  def name(), do: "disconnect_device"

  @impl EMCP.Tool
  def description(),
    do:
      "Close the link to a device and keep it closed, for instance to let something else use its serial port. The device stays in the config, and connect_device opens the link again"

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
    Tools.with_device(args, fn server, device ->
      Tools.respond(Devices.disconnect(server, device))
    end)
  end
end
