# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Tools.DeviceStatus do
  @moduledoc false

  @behaviour EMCP.Tool

  alias NervesMCP.Connection
  alias NervesMCP.DeviceProbe
  alias NervesMCP.Instance
  alias NervesMCP.Tools

  @impl EMCP.Tool
  def name(), do: "device_status"

  @impl EMCP.Tool
  def description(),
    do:
      "Report the state of the link to a device and what was detected on it " <>
        "(nerves/elixir/shell/down), which decides the tools that work on it"

  @impl EMCP.Tool
  def input_schema() do
    %{
      type: :object,
      properties: %{
        device: Tools.device_property(),
        refresh: %{
          type: :boolean,
          description:
            "Probe the device now instead of using the last cached result (default: false)"
        }
      },
      required: [:device]
    }
  end

  @impl EMCP.Tool
  def call(_conn, args) do
    Tools.with_device(args, fn server, device ->
      id = Instance.device(server, device)
      if args["refresh"], do: DeviceProbe.refresh(id)

      status = DeviceProbe.status(id)
      link = Connection.link(server, device)
      link = Map.put(link, :link, link.state)

      text = """
      Link: #{Tools.ListDevices.link(link)}
      Detected mode: #{status.mode}
      Detail: #{status.detail}
      Tools that work: #{usable(status.mode)}
      Idle: #{format_ms(status.idle_ms)}
      Last probe: #{last_probe(status.last_probe_ms_ago)}
      """

      Tools.text(String.trim_trailing(text))
    end)
  end

  defp usable(:nerves),
    do: "device_eval, device_eval_output, grep_ring_logger, grep_dmesg"

  defp usable(:elixir), do: "device_eval, device_eval_output"
  defp usable(:shell), do: "device_shell_eval, device_shell_eval_output"
  defp usable(_mode), do: "is_device_up and is_device_updated_to, to wait for it"

  defp format_ms(nil), do: "unknown"
  defp format_ms(ms), do: "#{div(ms, 1000)}s"

  defp last_probe(nil), do: "never"
  defp last_probe(ms), do: "#{div(ms, 1000)}s ago"
end
