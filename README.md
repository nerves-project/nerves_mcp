<!--
  SPDX-FileCopyrightText: 2026 Lars Wikman
  SPDX-License-Identifier: CC-BY-4.0
-->

# NervesMCP

[![Hex version](https://img.shields.io/hexpm/v/nerves_mcp.svg "Hex version")](https://hex.pm/packages/nerves_mcp)
[![API docs](https://img.shields.io/hexpm/v/nerves_mcp.svg?label=hexdocs "API docs")](https://nerves-mcp.hexdocs.pm/NervesMCP.html)
[![Nerves compatibility](https://compatibility.nerves-project.org/badge/nerves_mcp.svg)](https://compatibility.nerves-project.org/packages/nerves_mcp)
[![CI](https://github.com/nerves-project/nerves_mcp/actions/workflows/ci.yml/badge.svg)](https://github.com/nerves-project/nerves_mcp/actions/workflows/ci.yml)
[![REUSE status](https://api.reuse.software/badge/github.com/nerves-project/nerves_mcp)](https://api.reuse.software/info/github.com/nerves-project/nerves_mcp)

An MCP (Model Context Protocol) server for interacting with Nerves devices. Enables AI assistants to evaluate Elixir code on embedded devices connected via UART or SSH. One server works with any number of devices, which can be added, removed, connected and disconnected while it runs.

## Installation

Add to your dependencies:

```elixir
def deps do
  [
    # For library use, such as in tooling remove runtime: false
    {:nerves_mcp, "~> 0.1", only: :dev, targets: :host, runtime: false}
  ]
end
```

## Usage

NervesMCP is run as a Mix task. Name the devices to work with, give it a config file, or start it with nothing and let the MCP client add devices.

### Mix task

```bash
# Serial, auto-detected from leading /
mix nerves_mcp /dev/ttyUSB0
mix nerves_mcp /dev/ttyUSB0 --speed 9600

# SSH, anything that isn't a serial path is treated as a hostname
mix nerves_mcp nerves.local
mix nerves_mcp nerves.local --user root --ssh-port 2222

# Several devices on one server
mix nerves_mcp /dev/ttyUSB0 nerves-1.local nerves-2.local

# Devices from a config file
mix nerves_mcp --config devices.json

# No devices yet
mix nerves_mcp
```

A device named on the command line is known by what you typed for it, such as `nerves.local` or `/dev/ttyUSB0`. That is its device id, which the MCP tools take to say which device is meant.

### The config

Which devices a server works with is said by its config. It is a map with string keys, so it reads from and writes to JSON as it is:

```json
{
  "devices": {
    "bench": {"type": "uart", "port": "/dev/ttyUSB0", "speed": 115200},
    "kitchen": {"type": "ssh", "host": "nerves-1234.local", "user": "root", "port": 22},
    "attic": {"type": "ssh", "host": "192.168.1.40", "connect": false}
  }
}
```

The keys under `devices` are the device ids. An id is any string, and no two devices of a server have the same one.

| Key        | For    | Description                                    | Default   |
|------------|--------|------------------------------------------------|-----------|
| `type`     | both   | `ssh` or `uart`                                | required  |
| `connect`  | both   | Whether to open the link to the device         | `true`    |
| `host`     | `ssh`  | Hostname or address                            | required  |
| `user`     | `ssh`  | SSH username                                   | `root`    |
| `port`     | `ssh`  | SSH port                                       | `22`      |
| `pass`     | `ssh`  | SSH password (needs `sshpass`)                 |           |
| `port`     | `uart` | Serial port, such as `/dev/ttyUSB0`            | required  |
| `speed`    | `uart` | Serial baud rate                               | `115200`  |

Other keys are refused. From Elixir the keys can be atoms, as can the type. They are turned into strings:

```elixir
%{devices: %{bench: %{type: :uart, port: "/dev/ttyUSB0"}}}
```

### Use as a library

An application starts a server with a config, or without one, and changes its devices as it goes:

```elixir
{:ok, server} =
  NervesMCP.start_server(:default,
    config: %{
      "devices" => %{
        "kitchen" => %{"type" => "ssh", "host" => "nerves-1234.local"}
      }
    }
  )

server.url
#=> "http://localhost:13000/mcp"

NervesMCP.add_device("bench", %{"type" => "uart", "port" => "/dev/ttyUSB0"})
NervesMCP.disconnect_device("bench")
NervesMCP.connect_device("bench")
NervesMCP.remove_device("kitchen")

# Replace all of it. Devices that are the same in both keep their link.
NervesMCP.load_config(config)

# The config as it is now, to store and load another time
{:ok, config} = NervesMCP.config()

# Where each device stands
{:ok, devices} = NervesMCP.devices()
```

Adding a device under an id that is taken fails. `disconnect_device/2` closes the link and keeps the device in the config with `"connect"` set to `false`, which frees a serial port for something else to use.

These functions work on the server `:default`, and take the id of another server as their first argument. One server is enough for many devices. Start more, each with an id of its own, to keep groups of devices apart. Ports are handed out from 13000 upwards, skipping any that are taken. To keep a server on the port it had last time, remember `server.port` and put it first:

```elixir
NervesMCP.start_server(id, config: config, port: [saved_port | Enum.to_list(13000..13099)])
```

To collect what goes on with the devices, pass a function as `:on_output`. It is called with a device id and everything that device prints, including what the MCP tools cause, in pieces as they arrive:

```elixir
NervesMCP.start_server(:default,
  config: config,
  on_output: fn device_id, data -> MyApp.DeviceLog.append(device_id, data) end
)
```

The function runs in the device's connection process, so keep it quick. `:log_dir` takes a directory and appends the same output to a file per device in it.

With `config_tools: false` MCP clients cannot change which devices there are, only your code can.

`NervesMCP.Connection` evaluates code on a device directly, e.g. `NervesMCP.Connection.eval(:default, "bench", "1 + 1")`.

### Devices that cannot be reached

A device does not have to be there when it is added. A link that cannot be opened, or is lost, is tried again after a second, then two, then four, and so on, up to once an hour. The waits start over when the device has sent something. `connect_device` tries right away, as does waiting for a device with `is_device_up`, and `list_devices` says when the next try is.

### Options

| Flag                | Description                                        | Default   |
|---------------------|----------------------------------------------------|-----------|
| `--config`          | JSON file with the devices to start with           |           |
| `--port`            | MCP server HTTP port                               | `13000`   |
| `--ip`              | Address to listen on, or `any`                     | loopback  |
| `--log-dir`         | Keep a file per device here with all it prints     | not kept  |
| `--no-config-tools` | Do not let MCP clients add, remove or load devices |           |
| `--speed`           | Baud rate of the serial ports named                | `115200`  |
| `--user`            | Username for the SSH hosts named                   | `root`    |
| `--ssh-port`        | Port of the SSH hosts named                        | `22`      |
| `--pass`            | Password for the SSH hosts named (needs `sshpass`) |           |
| `--serial`          | A serial port, whatever its name looks like        |           |
| `--ssh`             | An SSH host, whatever its name looks like          |           |

Short aliases: `-p` (port), `-s` (speed), `-u` (user).

Changes made while the server runs are not written back to the `--config` file. Ask for the config with the `get_config` tool or `NervesMCP.config/1` to keep it.

### Configuration file

Devices can also be defined in `config/config.exs`, by id. Devices from a `--config` file and the command line are added to them, and replace those with the same id.

```elixir
config :nerves_mcp, :port, 13000

config :nerves_mcp, :devices, %{
  "bench" => %{"type" => "uart", "port" => "/dev/ttyUSB0", "speed" => 115_200},
  "kitchen" => %{"type" => "ssh", "host" => "nerves.local", "user" => "root", "port" => 22}
}
```

Device output is not written to disk unless you ask for it, with `--log-dir` or in config. The files hold everything that passed over the consoles, which can include secrets.

```elixir
config :nerves_mcp, :log_dir, "nerves_mcp_logs"
```

With config in place, you can start without any arguments:

```bash
mix nerves_mcp
```

### Auto-detection

If an argument starts with `/` for typically `/dev/tty`, `/dev/cu.`, or `/dev/serial`, it is treated as a serial device. Otherwise it is treated as an SSH host. Use `--serial` or `--ssh` to be explicit:

```bash
mix nerves_mcp --serial /dev/ttyACM0
mix nerves_mcp --ssh 192.168.1.100
```

### Connecting to the MCP server

Once running, the MCP server is available at:

```
http://localhost:13000/mcp
```

For Claude Code:

```bash
claude mcp add --transport http nerves http://localhost:13000/mcp
```

For Codex:

```bash
codex mcp add nerves --url http://localhost:13000/mcp
```

For OpenCode:

```bash
opencode mcp add nerves --url http://localhost:13000/mcp
```

### Security

Whoever can reach the MCP port can run code on the devices, and there is no authentication. The server therefore only listens on the loopback interface unless you pass `--ip`, set `config :nerves_mcp, :ip`, or give `:ip` to `NervesMCP.start_server/2`. Only do that on a network you trust. Requests from web pages are refused unless the page is served from the same machine.

Whoever can reach the MCP port can also add devices. An added SSH device is reached as the user that runs the server, with that user's keys, so this gives a shell on any host those keys open. Start the server with `--no-config-tools`, or `config_tools: false`, to offer the devices of the config and no others.

The `get_config` and `load_config` tools leave passwords out of what they return. `NervesMCP.config/1` does not.

SSH connections do not check the device's host key, since some Nerves devices get a new one when reflashed.

This is intended as a development tool. If you deploy this you are deploying RCE as a service.

## MCP Tools

Every tool that works on a device takes the id of the device as `device`. `list_devices` gives the ids.

The tools are the same whatever the devices are. What is on the other end of each link is probed while the device is idle: a Nerves device takes all of the Elixir tools, a device that runs Elixir without Nerves takes `device_eval` and `device_eval_output`, and a device that answers without running Elixir takes `device_shell_eval` and `device_shell_eval_output`. A tool called on a device it cannot work on says which to use instead. Requests to one device run one at a time, in the order they arrive, and devices do not wait for each other.

### list_devices

Lists the devices by id, with how each is reached, whether its link is open and what was detected on it.

### device_status

Reports the state of the link to a device, what was detected on it and which tools that leads to. Pass `refresh` to probe again right away.

### is_device_up

Waits for the device to answer with a firmware UUID, for instance after a reboot.

### is_device_updated_to

Waits for the device to come up, then checks that it runs the firmware with the expected UUID.

### device_eval

Evaluates Elixir code on the device and returns the expression's return value.

### device_eval_output

Evaluates Elixir code and captures IO output (what the code prints via `IO.puts`, `IO.write`, etc.) in addition to the return value.

### grep_ring_logger

Filters the device's `RingLogger` buffer by a substring or regex pattern. Optional `tail` returns only the last N matches.

### grep_dmesg

Filters the device's `dmesg` (kernel ring buffer) by a substring or regex pattern. Optional `tail` returns only the last N matches.

### device_shell_eval

Runs a shell command and returns its output. For a device that answers but does not run Elixir.

### device_shell_eval_output

Runs a shell command and returns stdout, stderr and the exit code.

### connect_device

Opens the link to a device now, whether it was disconnected or is waiting for its next try.

### disconnect_device

Closes the link to a device and keeps it closed. The device stays in the config.

### get_config

Returns the config as JSON, with every device as it is now, in the form `load_config` takes.

### add_device

Adds a device under an `id` that is not in use, from a `device` as in the config, and opens the link to it. Not offered with `--no-config-tools`.

### remove_device

Closes the link to a device and takes it out of the config. Not offered with `--no-config-tools`.

### load_config

Replaces the whole config with `config`. Devices that are not in it are removed, new ones are added, and those that are the same in both keep their link. Not offered with `--no-config-tools`.

## Interactive Console & Serial proxying

From IEx or the mix task, you can open an interactive console to a device. This also means you can still use your serial console
while offering it to the LLM:

```elixir
iex> console("bench")
Connected to the console of bench. Commands: #quit, #history
---
```

This lets you interact directly with the device's IEx shell. With one device, `console()` is enough. Commands:

- `#quit` - Exit the console and return to local IEx
- `#history` - Display buffered output history

The mix task takes `devices`, `console [device]` and `history [device]` at its prompt.

## Output History

Device output is stored in a circular buffer per device, even when no console is attached. This includes output from MCP tool calls.

```elixir
iex> history("bench")
```

Or use `#history` while in the console.

## License

Apache-2.0
