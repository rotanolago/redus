defmodule Redus.RateLimit do
  use GenServer

  @window 60_000
  @limit 10

  def start_link(_), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)
  def allow?(action, ip), do: GenServer.call(__MODULE__, {action, ip})

  @impl true
  def init(state) do
    Process.send_after(self(), :cleanup, @window)
    {:ok, state}
  end

  @impl true
  def handle_call(key, _from, state) do
    now = System.monotonic_time(:millisecond)
    {count, expiry} = Map.get(state, key, {0, now + @window})
    {count, expiry} = if expiry <= now, do: {0, now + @window}, else: {count, expiry}

    if count < @limit do
      {:reply, true, Map.put(state, key, {count + 1, expiry})}
    else
      {:reply, false, state}
    end
  end

  @impl true
  def handle_info(:cleanup, state) do
    now = System.monotonic_time(:millisecond)
    Process.send_after(self(), :cleanup, @window)
    {:noreply, Map.reject(state, fn {_key, {_count, expiry}} -> expiry <= now end)}
  end
end
