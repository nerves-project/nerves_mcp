# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0

defmodule NervesMCP.Connection do
  @moduledoc """
  Talks to a device of a running server, whichever transport it uses.

  Every function takes the id of the server, as given to
  `NervesMCP.start_server/2`, and the id of the device, as it is in the
  server's config.

  Requests to one device run one at a time. A request made while another is in
  flight waits its turn, and its timeout starts counting when it is sent to the
  device.
  """

  alias NervesMCP.Connection.Protocol
  alias NervesMCP.Connection.SSH
  alias NervesMCP.Instance

  @type server() :: term()
  @type device() :: String.t()
  @type link() :: %{
          state: :connected | :retrying | :disconnected,
          retry_in_ms: non_neg_integer() | nil,
          last_error: String.t() | nil
        }
  @type result() :: {:ok, String.t()} | {:error, String.t()}

  @poll_timeout 5_000
  @poll_pause 2_000

  @doc """
  Evaluates Elixir code on the device and returns the inspected result.

  Code that raises, throws or exits gives `{:error, formatted_exception}`.
  """
  @spec eval(server(), device(), String.t(), timeout()) :: result()
  def eval(server, device, code, timeout \\ 15_000),
    do: request(server, device, {:eval, code, timeout})

  @doc "Evaluates Elixir code on the device, capturing what it prints as well."
  @spec eval_output(server(), device(), String.t(), timeout()) :: result()
  def eval_output(server, device, code, timeout \\ 15_000),
    do: request(server, device, {:eval_output, code, timeout})

  @doc "Runs a shell command on a device that offers a shell rather than IEx."
  @spec shell_eval(server(), device(), String.t(), timeout()) :: result()
  def shell_eval(server, device, command, timeout \\ 15_000),
    do: request(server, device, {:shell_eval, command, timeout})

  @doc "Runs a shell command, capturing stdout, stderr and the exit code."
  @spec shell_eval_output(server(), device(), String.t(), timeout()) :: result()
  def shell_eval_output(server, device, command, timeout \\ 15_000),
    do: request(server, device, {:shell_eval_output, command, timeout})

  @doc """
  Reads the UUID of the firmware the device is running.

  Fails when the device does not answer, does not run Nerves, or has no UUID.
  """
  @spec firmware_uuid(server(), device(), timeout()) :: result()
  def firmware_uuid(server, device, timeout \\ @poll_timeout) do
    with {:ok, value} <- eval(server, device, Protocol.firmware_uuid_code(), timeout) do
      parse_uuid(value)
    end
  end

  @doc """
  Waits for the device to answer with a firmware UUID, for up to `timeout` ms.

  Useful after a reboot or a firmware update. An SSH connection is re-established
  between attempts, since a session to a rebooted device can hang for a while,
  and a link that is waiting to be tried again is tried right away.
  """
  @spec await_firmware_uuid(server(), device(), non_neg_integer()) :: result()
  def await_firmware_uuid(server, device, timeout \\ 60_000) do
    poll_firmware_uuid({server, device}, now() + timeout, "no attempt was made")
  end

  defp poll_firmware_uuid({server, device} = id, deadline, last_error) do
    remaining = deadline - now()

    if remaining <= 0 do
      {:error, "Timed out waiting for the device to come up (#{last_error})"}
    else
      case firmware_uuid(server, device, min(@poll_timeout, remaining)) do
        {:ok, uuid} ->
          {:ok, uuid}

        {:error, reason} ->
          reconnect(server, device)
          Process.sleep(min(@poll_pause, max(0, deadline - now())))
          poll_firmware_uuid(id, deadline, reason)
      end
    end
  end

  @doc false
  @spec parse_uuid(String.t()) :: result()
  def parse_uuid(value) do
    case Regex.run(~r/^"([^"\s]+)"$/, String.trim(value)) do
      [_quoted, uuid] -> {:ok, uuid}
      nil -> {:error, "device has no firmware UUID, it answered: #{String.trim(value)}"}
    end
  end

  @doc """
  Probes what is on the other end. Returns:

    * `{:ok, result}` - Elixir ran and gave this for the firmware UUID
    * `{:eval_error, message}` - Elixir ran, but reading the UUID failed
    * `:noise` - bytes came back but no Elixir result
    * `:down` - not connected, or nothing came back
    * `:busy` - other requests are in flight
    * `:disconnected` - the device was disconnected, and stays so until it is
      connected
  """
  @spec probe(server(), device(), timeout()) ::
          {:ok, String.t()} | {:eval_error, String.t()} | :noise | :down | :busy | :disconnected
  def probe(server, device, timeout \\ 4_000) do
    GenServer.call(via(server, device), {:probe, timeout}, timeout + 1000)
  catch
    :exit, _reason -> :down
  end

  @doc """
  Makes sure the link is tried now.

  An SSH link is dropped and opened again. A serial link is left alone if it is
  open, and opened if it was waiting to be tried again. Nothing happens to a
  device that was disconnected, see `NervesMCP.connect_device/2`.
  """
  @spec reconnect(server(), device()) :: :ok | {:error, String.t()}
  def reconnect(server, device) do
    message = if type(server, device) == :ssh, do: :reconnect, else: :retry_now
    GenServer.call(via(server, device), message, 10_000)
  catch
    :exit, _reason -> :ok
  end

  @doc """
  Where the link to a device stands.

  `:connected` means the link is open, which for SSH is as soon as `ssh` runs.
  `:retrying` means it could not be opened or was lost, with the time until
  the next try in `:retry_in_ms`. `:disconnected` means it is kept closed.
  """
  @spec link(server(), device()) :: link()
  def link(server, device) do
    GenServer.call(via(server, device), :status, 5_000)
  catch
    :exit, _reason -> %{state: :retrying, retry_in_ms: nil, last_error: "link is not running"}
  end

  @doc "Sends everything the device prints outside of requests to `pid` as `{:console_data, binary}`."
  @spec attach_console(server(), device(), pid()) :: :ok
  def attach_console(server, device, pid \\ self()) do
    GenServer.call(via(server, device), {:attach_console, pid})
  end

  @spec detach_console(server(), device()) :: :ok
  def detach_console(server, device) do
    GenServer.call(via(server, device), :detach_console)
  end

  @doc "Writes bytes to the device as they are."
  @spec send_raw(server(), device(), iodata()) :: :ok
  def send_raw(server, device, data) do
    GenServer.cast(via(server, device), {:send_raw, data})
  end

  @doc "The connection process for a device, if it is running."
  @spec whereis(server(), device()) :: pid() | nil
  def whereis(server, device) do
    case Instance.lookup(Instance.device(server, device), :connection) do
      {:ok, pid, _type} -> pid
      :error -> nil
    end
  end

  @doc "The transport a device uses: `:ssh`, `:uart`, or `nil` when there is no such device."
  @spec type(server(), device()) :: :ssh | :uart | nil
  def type(server, device) do
    case Instance.lookup(Instance.device(server, device), :connection) do
      {:ok, _pid, type} -> type
      :error -> nil
    end
  end

  @doc false
  # Checks that this machine has the programs a connection needs.
  @spec validate(keyword()) :: :ok | {:error, String.t()}
  def validate(connection) do
    case Keyword.fetch!(connection, :type) do
      :ssh -> SSH.validate(connection)
      :uart -> :ok
    end
  end

  defp via(server, device), do: Instance.via(Instance.device(server, device), :connection)

  # The connection always answers, by its own timer at the latest.
  defp request(server, device, message) do
    GenServer.call(via(server, device), message, :infinity)
  catch
    :exit, {:noproc, _call} ->
      {:error, "Device connection not available (there is no such device)"}

    :exit, reason ->
      {:error, "Device connection error: #{inspect(reason)}"}
  end

  defp now(), do: System.monotonic_time(:millisecond)
end
