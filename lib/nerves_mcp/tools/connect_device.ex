# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Tools.ConnectDevice do
  @moduledoc false

  @behaviour EMCP.Tool

  alias NervesMCP.Devices
  alias NervesMCP.Tools

  @impl EMCP.Tool
  def name(), do: "connect_device"

  @impl EMCP.Tool
  def description(),
    do:
      "Open the link to a device, now. Use it for a device that was disconnected, or to not wait for the next try of one that could not be reached"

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
      Tools.respond(Devices.connect(server, device))
    end)
  end
end
