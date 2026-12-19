# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

import Config

# MCP server port (CLI --port overrides this)
# config :nerves_mcp, :port, 13000

# Address to listen on (CLI --ip overrides this). Loopback only by default.
# config :nerves_mcp, :ip, :any

# Keep a file per device in a directory, with everything the device prints
# (CLI --log-dir overrides this)
# config :nerves_mcp, :log_dir, "nerves_mcp_logs"

# The devices to start with, by id. Devices named on the command line and in a
# --config file are added to these.
# config :nerves_mcp, :devices, %{
#   "bench" => %{"type" => "uart", "port" => "/dev/ttyUSB0", "speed" => 115_200},
#   "kitchen" => %{"type" => "ssh", "host" => "nerves.local", "user" => "root", "port" => 22}
# }

config :bun, :version, "1.4.4"
