# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Tools.IsDeviceUp do
  @moduledoc false

  @behaviour EMCP.Tool

  alias NervesMCP.Connection
  alias NervesMCP.Tools

  @impl EMCP.Tool
  def name(), do: "is_device_up"

  @impl EMCP.Tool
  def description(),
    do: "Wait for a Nerves device to be up and answering, and report its firmware UUID"

  @impl EMCP.Tool
  def input_schema() do
    %{
      type: :object,
      properties: %{
        device: Tools.device_property(),
        timeout: %{
          type: :integer,
          description: "Total timeout in milliseconds to keep retrying (default: 60000)"
        }
      },
      required: [:device]
    }
  end

  @impl EMCP.Tool
  def call(_conn, args) do
    Tools.with_device(args, fn server, device ->
      case Connection.await_firmware_uuid(server, device, args["timeout"] || 60_000) do
        {:ok, uuid} -> Tools.text("Device is up. Firmware UUID: #{uuid}")
        {:error, reason} -> EMCP.Tool.error(reason)
      end
    end)
  end
end
