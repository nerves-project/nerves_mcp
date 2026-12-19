# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Tools.ShellEvalOutput do
  @moduledoc false

  @behaviour EMCP.Tool

  alias NervesMCP.Connection
  alias NervesMCP.Tools

  @impl EMCP.Tool
  def name(), do: "device_shell_eval_output"

  @impl EMCP.Tool
  def description(),
    do:
      "Run a shell command on a device that does not run Elixir and return stdout, stderr and the exit code"

  @impl EMCP.Tool
  def input_schema() do
    %{
      type: :object,
      properties: %{
        device: Tools.device_property(),
        command: %{type: :string, description: "Shell command to run on the device"},
        timeout: %{type: :integer, description: "Timeout in milliseconds (default: 15000)"}
      },
      required: [:device, :command]
    }
  end

  @impl EMCP.Tool
  def call(_conn, args) do
    Tools.with_device(args, :shell, fn server, device ->
      Tools.respond(
        Connection.shell_eval_output(server, device, args["command"], args["timeout"] || 15_000)
      )
    end)
  end
end
