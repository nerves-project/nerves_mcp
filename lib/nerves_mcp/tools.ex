# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Tools do
  @moduledoc false

  alias NervesMCP.Connection
  alias NervesMCP.DeviceProbe
  alias NervesMCP.Devices
  alias NervesMCP.Instance

  @doc "The `device` property every tool that works on a device takes."
  @spec device_property() :: map()
  def device_property() do
    %{type: :string, description: "Id of the device to use, one of those `list_devices` gives"}
  end

  @doc "Turns a connection result into a tool response."
  @spec respond(Connection.result() | :ok) :: map()
  def respond(:ok), do: text("ok")
  def respond({:ok, text}), do: text(text)
  def respond({:error, reason}), do: EMCP.Tool.error(reason)

  @spec text(String.t()) :: map()
  def text(text), do: EMCP.Tool.response([%{"type" => "text", "text" => text}])

  @doc """
  Runs `fun` with the server the request came in on and the device it names,
  or answers that there is no such device.
  """
  @spec with_device(map(), (term(), String.t() -> map())) :: map()
  def with_device(args, fun) do
    server = Instance.current()

    case Devices.fetch(server, args["device"]) do
      {:ok, device} ->
        DeviceProbe.touch(Instance.device(server, device))
        fun.(server, device)

      {:error, message} ->
        EMCP.Tool.error(message)
    end
  end

  @doc """
  As `with_device/2`, for a tool that needs the device to run Elixir
  (`:elixir`) or to not run it (`:shell`).

  What was last detected can be out of date, so a device that seems to be of
  the wrong kind is probed again before the tool is refused.
  """
  @spec with_device(map(), :elixir | :shell, (term(), String.t() -> map())) :: map()
  def with_device(args, wanted, fun) do
    with_device(args, fn server, device ->
      id = Instance.device(server, device)

      with true <- wrong?(DeviceProbe.mode(id), wanted),
           {mode, _detail} = DeviceProbe.refresh(id),
           true <- wrong?(mode, wanted) do
        EMCP.Tool.error(refusal(device, wanted))
      else
        false -> fun.(server, device)
      end
    end)
  end

  defp wrong?(:shell, :elixir), do: true
  defp wrong?(mode, :shell) when mode in [:nerves, :elixir], do: true
  defp wrong?(_mode, _wanted), do: false

  defp refusal(device, :elixir) do
    "Device #{inspect(device)} answers but does not run Elixir. Use device_shell_eval " <>
      "for shell commands, or is_device_up to wait for it if it is still starting."
  end

  defp refusal(device, :shell) do
    "Device #{inspect(device)} runs Elixir, not a shell. Use device_eval."
  end
end
