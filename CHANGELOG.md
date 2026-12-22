<!--
  SPDX-FileCopyrightText: None
  SPDX-License-Identifier: CC0-1.0
-->

# Changelog

## Unreleased

One server now works with any number of devices. This changes most of how the
library and its MCP tools are used.

### Breaking changes

* A server is started with a config map of devices by id rather than one
  `:connection`: `NervesMCP.start_server(id, config: %{"devices" => %{...}})`.
  See `NervesMCP.Config`. A server can be started without any devices.
* Every MCP tool that works on a device takes the id of the device as `device`.
* The MCP tools are the same whatever the devices run, rather than following
  what was detected on the one device. A tool that is called on a device it
  cannot work on says which to use instead.
* The functions of `NervesMCP.Connection` take a server id and a device id.
  `NervesMCP.console/2` and `NervesMCP.history/2` do too.
* `:on_output` is called with the device id and the output.
* `:log_file` and `--log-file` are replaced by `:log_dir` and `--log-dir`, a
  directory that gets a file per device.
* `config :nerves_mcp, :connection` is replaced by `config :nerves_mcp,
  :devices`, a map of devices by id.
* `mix nerves_mcp` knows a device named on the command line by that name.
  Options such as `--speed` no longer change a configured device.
* `NervesMCP.start_server/2` returns `{:error, {:invalid_config, message}}`
  where it returned `{:error, {:invalid_connection, message}}`.
* The server map from `NervesMCP.start_server/2`, `server/1` and `servers/0` no
  longer has `:connection`. Use `NervesMCP.config/1` or `devices/1`.

### Added

* `NervesMCP.load_config/2`, `config/1`, `add_device/3`, `remove_device/2`,
  `connect_device/2`, `disconnect_device/2` and `devices/1`.
* The MCP tools `list_devices`, `get_config`, `load_config`, `add_device`,
  `remove_device`, `connect_device` and `disconnect_device`.
* `mix nerves_mcp` takes several devices, a `--config` JSON file, or nothing.
* The `mix nerves_mcp` prompt has a `devices` command, and its `console` and
  `history` commands take a device.
* `mix nerves_mcp --help` prints the usage.
* `:config_tools` and `--no-config-tools`, to keep MCP clients from changing
  which devices there are.

### Changed

* A device that cannot be reached is tried again with a delay that doubles up
  to once an hour, where it was up to every 30 seconds. Connecting the device
  or waiting for it with `is_device_up` tries right away.
* An SSH host or user that `ssh` would read as an option is refused.

### Fixed

* A server that is started again soon after it stopped gets the same port. A
  client that had been connected made the port look taken for a while. This
  does not yet cover servers that listen on every address, with `ip: :any`.
* `NervesMCP.server/1` and `servers/0` no longer return a server for a moment
  after `stop_server/1` has stopped it.

## v0.1.0

Initial version.

Includes support for starting an MCP server against a Nerves device over either
SSH or a serial console. It will expose a variety of tools. Primarily running
code on the device and watching for a device returning from an update.

The library can be used both via a mix task or as a library for tools that want
to start a Nerves MCP server.
