# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Config do
  @moduledoc """
  The config map that says which devices a server works with.

  A config is plain data with string keys, so it can be read from and written
  to JSON as it is:

      %{
        "devices" => %{
          "bench" => %{"type" => "uart", "port" => "/dev/ttyUSB0", "speed" => 115200},
          "kitchen" => %{"type" => "ssh", "host" => "nerves-1234.local"}
        }
      }

  The keys under `"devices"` are the device ids. An id is any string that is
  not empty, and it is what every MCP tool and library function takes to say
  which device is meant. Ids are unique within a server.

  Atom keys are accepted wherever string keys are and turned into strings, as
  is an atom for `"type"`, so this is the same config:

      %{devices: %{bench: %{type: :uart, port: "/dev/ttyUSB0", speed: 115_200}}}

  A map that has a key both as an atom and as a string is refused.

  ## Devices

  Every device has a `"type"`, and may have `"connect"`. With `"connect"` set to
  `false` the device is known but its link is left closed until it is connected,
  see `NervesMCP.connect_device/2`. It defaults to `true`.

  A device of type `"ssh"` has:

    * `"host"` (required) - the hostname or address
    * `"user"` - defaults to `"root"`
    * `"port"` - defaults to `22`
    * `"pass"` - a password, which needs the `sshpass` program. Without one the
      keys of the user running the server are used.

  A device of type `"uart"` has:

    * `"port"` (required) - the serial port, such as `"/dev/ttyUSB0"`
    * `"speed"` - the baud rate, defaults to `115200`

  Any other key is refused, so a misspelt one does not go unnoticed.
  `normalize/1` fills in the defaults, and a normalized config is what
  `NervesMCP.config/1` returns.
  """

  @type t() :: %{String.t() => %{String.t() => device()}}
  @type device() :: %{String.t() => String.t() | integer() | boolean()}

  @common ["type", "connect"]
  @keys %{"ssh" => ["host", "user", "port", "pass"], "uart" => ["port", "speed"]}

  # What ends up on the ssh command line must not be read as an option.
  @host ~r/\A[A-Za-z0-9_\[][A-Za-z0-9._:%\[\]-]*\z/
  @user ~r/\A[A-Za-z0-9_.][A-Za-z0-9_.-]*\z/

  @doc "An empty config."
  @spec new() :: t()
  def new(), do: %{"devices" => %{}}

  @doc """
  Checks a config and returns it with string keys and defaults filled in.
  """
  @spec normalize(map()) :: {:ok, t()} | {:error, String.t()}
  def normalize(config) do
    with {:ok, config} <- stringify_keys(config, "the config"),
         :ok <- known_keys(config, ["devices"], "the config"),
         {:ok, devices} <- stringify_keys(Map.get(config, "devices", %{}), ~s("devices")),
         {:ok, devices} <- normalize_devices(devices) do
      {:ok, %{"devices" => devices}}
    end
  end

  defp normalize_devices(devices) do
    Enum.reduce_while(devices, {:ok, %{}}, fn {id, device}, {:ok, acc} ->
      with {:ok, id} <- normalize_id(id),
           {:ok, device} <- normalize_device(id, device) do
        {:cont, {:ok, Map.put(acc, id, device)}}
      else
        {:error, _message} = error -> {:halt, error}
      end
    end)
  end

  @doc "Checks a device id, turning an atom into a string."
  @spec normalize_id(term()) :: {:ok, String.t()} | {:error, String.t()}
  def normalize_id(id) when is_atom(id) and id not in [nil, true, false],
    do: normalize_id(Atom.to_string(id))

  def normalize_id(id) when is_binary(id) do
    if id != "" and String.valid?(id) do
      {:ok, id}
    else
      {:error, "a device id must be a string that is not empty, got: #{inspect(id)}"}
    end
  end

  def normalize_id(id), do: {:error, "a device id must be a string, got: #{inspect(id)}"}

  @doc """
  Checks one device and returns it with string keys and defaults filled in.

  `id` is only used to say which device an error is about.
  """
  @spec normalize_device(String.t(), map()) :: {:ok, device()} | {:error, String.t()}
  def normalize_device(id, device) do
    what = "device #{inspect(id)}"

    with {:ok, device} <- stringify_keys(device, what),
         {:ok, type} <- type(device, what),
         :ok <- known_keys(device, @common ++ @keys[type], "#{type} #{what}"),
         {:ok, fields} <- fields(type, device, what),
         {:ok, connect} <- boolean(device, "connect", true, what) do
      {:ok, Map.merge(fields, %{"type" => type, "connect" => connect})}
    end
  end

  defp type(device, what) do
    case device["type"] do
      type when type in ["ssh", :ssh] -> {:ok, "ssh"}
      type when type in ["uart", :uart] -> {:ok, "uart"}
      nil -> {:error, ~s(#{what} needs a "type", either "ssh" or "uart")}
      other -> {:error, ~s(#{what} has "type" #{inspect(other)}, it must be "ssh" or "uart")}
    end
  end

  defp fields("ssh", device, what) do
    with {:ok, host} <- string(device, "host", :required, what),
         :ok <- matches(host, @host, "host", what),
         {:ok, user} <- string(device, "user", "root", what),
         :ok <- matches(user, @user, "user", what),
         {:ok, port} <- integer(device, "port", 22, 1..65_535, what),
         {:ok, pass} <- string(device, "pass", nil, what) do
      fields = %{"host" => host, "user" => user, "port" => port}
      {:ok, if(pass, do: Map.put(fields, "pass", pass), else: fields)}
    end
  end

  defp fields("uart", device, what) do
    with {:ok, port} <- string(device, "port", :required, what),
         {:ok, speed} <- integer(device, "speed", 115_200, 1..100_000_000, what) do
      {:ok, %{"port" => port, "speed" => speed}}
    end
  end

  defp string(device, key, default, what) do
    case Map.get(device, key) do
      nil when default == :required -> {:error, ~s(#{what} needs a "#{key}")}
      nil -> {:ok, default}
      value when is_binary(value) and value != "" -> {:ok, value}
      other -> {:error, ~s(#{what} has "#{key}" #{inspect(other)}, it must be a string)}
    end
  end

  defp integer(device, key, default, range, what) do
    case Map.get(device, key) do
      nil ->
        {:ok, default}

      value when is_integer(value) ->
        if value in range do
          {:ok, value}
        else
          {:error, ~s(#{what} has "#{key}" #{value}, which is out of range)}
        end

      other ->
        {:error, ~s(#{what} has "#{key}" #{inspect(other)}, it must be a whole number)}
    end
  end

  defp boolean(device, key, default, what) do
    case Map.get(device, key) do
      nil -> {:ok, default}
      value when is_boolean(value) -> {:ok, value}
      other -> {:error, ~s(#{what} has "#{key}" #{inspect(other)}, it must be true or false)}
    end
  end

  defp matches(value, pattern, key, what) do
    if Regex.match?(pattern, value) do
      :ok
    else
      {:error, ~s(#{what} has "#{key}" #{inspect(value)}, which is not a usable #{key} name)}
    end
  end

  defp known_keys(map, known, what) do
    case Map.keys(map) -- known do
      [] ->
        :ok

      unknown ->
        {:error,
         "#{what} has unknown #{plural(unknown, "key")} #{quoted(unknown)}, " <>
           "it can have #{quoted(known)}"}
    end
  end

  defp plural([_one], word), do: word
  defp plural(_many, word), do: word <> "s"

  defp quoted(strings), do: strings |> Enum.sort() |> Enum.map_join(", ", &inspect/1)

  defp stringify_keys(map, what) when is_map(map) and not is_struct(map) do
    Enum.reduce_while(map, {:ok, %{}}, fn {key, value}, {:ok, acc} ->
      with {:ok, key} <- key(key, what),
           :ok <- unseen(acc, key, what) do
        {:cont, {:ok, Map.put(acc, key, value)}}
      else
        {:error, _message} = error -> {:halt, error}
      end
    end)
  end

  defp stringify_keys(other, what), do: {:error, "#{what} must be a map, got: #{inspect(other)}"}

  defp key(key, _what) when is_binary(key), do: {:ok, key}

  defp key(key, _what) when is_atom(key) and key not in [nil, true, false],
    do: {:ok, Atom.to_string(key)}

  defp key(key, what),
    do: {:error, "#{what} has the key #{inspect(key)}, keys must be strings or atoms"}

  defp unseen(acc, key, what) do
    if Map.has_key?(acc, key) do
      {:error, "#{what} has #{inspect(key)} twice, as an atom and as a string"}
    else
      :ok
    end
  end

  @doc """
  The config without anything secret in it, which is the passwords.

  What comes back is still a config, but its SSH devices fall back to keys.
  """
  @spec redact(t()) :: t()
  def redact(%{"devices" => devices}) do
    %{"devices" => Map.new(devices, fn {id, device} -> {id, Map.delete(device, "pass")} end)}
  end

  @doc "A short description of how a normalized device is reached."
  @spec describe(device()) :: String.t()
  def describe(%{"type" => "ssh"} = device),
    do: "ssh #{device["user"]}@#{device["host"]}:#{device["port"]}"

  def describe(%{"type" => "uart"} = device),
    do: "serial #{device["port"]} @ #{device["speed"]}"

  @doc false
  # A normalized device in the shape the transports take.
  @spec connection(device()) :: keyword()
  def connection(%{"type" => "ssh"} = device) do
    connection = [type: :ssh, host: device["host"], user: device["user"], port: device["port"]]
    if device["pass"], do: connection ++ [pass: device["pass"]], else: connection
  end

  def connection(%{"type" => "uart"} = device),
    do: [type: :uart, port: device["port"], speed: device["speed"]]
end
