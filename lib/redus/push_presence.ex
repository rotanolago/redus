defmodule Redus.PushPresence do
  use GenServer

  @ttl 60_000
  @table __MODULE__

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  def update(session_id, tab, sequence, visible) do
    GenServer.call(__MODULE__, {:update, {session_id, tab}, sequence, visible})
  end

  def visible?(session_id) do
    :ets.select_count(@table, [
      {{{session_id, :_}, :_, true, :"$1"}, [{:>, :"$1", now()}], [true]}
    ]) > 0
  end

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :protected, read_concurrency: true])
    Process.send_after(self(), :expire, @ttl)
    {:ok, nil}
  end

  @impl true
  def handle_call({:update, key, sequence, visible}, _, state) do
    case :ets.lookup(@table, key) do
      [{^key, previous, _, _}] when previous >= sequence -> :ok
      _ -> :ets.insert(@table, {key, sequence, visible, now() + @ttl})
    end

    {:reply, :ok, state}
  end

  @impl true
  def handle_info(:expire, state) do
    :ets.select_delete(@table, [{{:_, :_, :_, :"$1"}, [{:"=<", :"$1", now()}], [true]}])
    Process.send_after(self(), :expire, @ttl)
    {:noreply, state}
  end

  defp now, do: System.monotonic_time(:millisecond)
end
