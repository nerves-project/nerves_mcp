# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Server do
  @moduledoc """
  The MCP side of a server: the tools it offers for the devices in its config.

  One server works with any number of devices, so every tool that touches a
  device takes the id of the device as `device`. `list_devices` gives the ids.

  The tools are the same whatever the devices run. What a device runs is
  detected by `NervesMCP.DeviceProbe`, and a tool that is called on a device
  it cannot work on says which tool to use instead:

    * a Nerves device takes `device_eval`, `device_eval_output`,
      `grep_ring_logger` and `grep_dmesg`
    * a device that runs Elixir without Nerves takes `device_eval` and
      `device_eval_output`
    * a device that answers without running Elixir takes `device_shell_eval`
      and `device_shell_eval_output`

  `load_config`, `add_device` and `remove_device` change which devices there
  are. They are left out of a server started with `config_tools: false`.
  """

  alias NervesMCP.Instance
  alias NervesMCP.Tools

  @tools [
    Tools.ListDevices,
    Tools.DeviceStatus,
    Tools.IsDeviceUp,
    Tools.IsDeviceUpdatedTo,
    Tools.DeviceEval,
    Tools.DeviceEvalOutput,
    Tools.GrepRingLogger,
    Tools.GrepDmesg,
    Tools.ShellEval,
    Tools.ShellEvalOutput,
    Tools.ConnectDevice,
    Tools.DisconnectDevice,
    Tools.GetConfig
  ]

  @config_tools [Tools.LoadConfig, Tools.AddDevice, Tools.RemoveDevice]

  @instructions """
  Tools for working with Nerves devices over serial ports and SSH.

  This server works with several devices. Call `list_devices` first: it gives
  the id of each device, and every tool that works on a device takes that id
  as `device`.

  What works on a device depends on what it runs, which `list_devices` and
  `device_status` report:

    * A Nerves device takes `device_eval`/`device_eval_output` (Elixir), plus
      `grep_ring_logger` and `grep_dmesg`.
    * A device that answers without running Elixir takes `device_shell_eval`/
      `device_shell_eval_output`, which run shell commands.
    * A device that is down takes neither until it is back.

  Use `is_device_up` / `is_device_updated_to` to wait for a device to come up
  after a reboot or firmware update.

  The devices come from a config. `get_config` returns it. Where the server
  allows it, `add_device` and `remove_device` change it one device at a time
  and `load_config` replaces it. `disconnect_device` closes the link to a
  device without removing it, and `connect_device` opens it again.
  """

  @spec server() :: struct()
  def server() do
    EMCP.Server.new(
      name: "nerves-mcp",
      version: version(),
      instructions: @instructions,
      tools: tools(Instance.current())
    )
  end

  @doc "The tools a server offers."
  @spec tools(term()) :: [module()]
  def tools(server) do
    case Instance.lookup(server, :instance) do
      {:ok, _pid, %{config_tools: false}} -> @tools
      _other -> @tools ++ @config_tools
    end
  end

  defp version(), do: to_string(Application.spec(:nerves_mcp, :vsn))
end
