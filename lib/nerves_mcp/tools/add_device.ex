# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Tools.AddDevice do
  @moduledoc false

  @behaviour EMCP.Tool

  alias NervesMCP.Devices
  alias NervesMCP.Instance
  alias NervesMCP.Tools

  @impl EMCP.Tool
  def name(), do: "add_device"

  @impl EMCP.Tool
  def description(),
    do:
      "Add a device to the config under an id that is not in use, and open the link to it. " <>
        "A device that cannot be reached is tried again, less and less often, up to once an hour"

  @impl EMCP.Tool
  def input_schema() do
    %{
      type: :object,
      properties: %{
        id: %{
          type: :string,
          description: "The id to know the device by. Any string that no other device has"
        },
        device: Tools.DeviceSchema.device()
      },
      required: [:id, :device]
    }
  end

  @impl EMCP.Tool
  def call(_conn, args) do
    Tools.respond(Devices.add(Instance.current(), args["id"], args["device"]))
  end
end
