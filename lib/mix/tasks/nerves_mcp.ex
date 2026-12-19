# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule Mix.Tasks.NervesMcp do
  @shortdoc "Start a NervesMCP server for one or more devices"

  @moduledoc """
  Starts a NervesMCP server for Nerves devices.

  ## Examples

      mix nerves_mcp /dev/ttyUSB0
      mix nerves_mcp nerves.local --user root
      mix nerves_mcp /dev/ttyUSB0 nerves-1.local nerves-2.local
      mix nerves_mcp --serial /dev/ttyACM0 --speed 9600
      mix nerves_mcp --config devices.json --port 4000
      mix nerves_mcp

  See `NervesMCP.CLI` for all options.
  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.config")
    {:ok, _apps} = Application.ensure_all_started(:nerves_mcp)
    NervesMCP.CLI.run(args)
    NervesMCP.CLI.repl()
  end
end
