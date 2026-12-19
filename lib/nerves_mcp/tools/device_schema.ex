# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Tools.DeviceSchema do
  @moduledoc false

  # "port" is a number for one type and a path for the other, which the
  # validation of tool arguments has no way to say, so it is left to
  # `NervesMCP.Config` to check.

  @doc "The schema of one device in a config, see `NervesMCP.Config`."
  @spec device() :: map()
  def device() do
    %{
      type: :object,
      description:
        ~s|How to reach a device. Over SSH: {"type": "ssh", "host": "nerves.local"}, | <>
          ~s|where "port" is the port number if it is not 22. Over a serial port: | <>
          ~s|{"type": "uart", "port": "/dev/ttyUSB0"}, where "port" is the path of the port.|,
      properties: %{
        type: %{type: :string, description: ~s|"ssh" or "uart"|},
        host: %{type: :string, description: "ssh: hostname or address"},
        user: %{type: :string, description: "ssh: user name (default: root)"},
        pass: %{type: :string, description: "ssh: password, when keys are not used"},
        speed: %{type: :integer, description: "uart: baud rate (default: 115200)"},
        connect: %{
          type: :boolean,
          description: "Whether to open the link (default: true)"
        }
      },
      required: [:type]
    }
  end

  @doc "The schema of a whole config."
  @spec config() :: map()
  def config() do
    %{
      type: :object,
      description:
        ~s|The config: {"devices": {"<device id>": <device>, ...}}. A device id is any string.|,
      properties: %{
        devices: %{
          type: :object,
          description: "The devices by id",
          additionalProperties: device()
        }
      },
      required: [:devices]
    }
  end
end
