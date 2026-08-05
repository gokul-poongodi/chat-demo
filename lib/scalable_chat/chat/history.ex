defmodule ScalableChat.Chat.History do
  @moduledoc """
  Per-node cache of recent messages, held in ETS.

  ## Why this exists

  A freshly mounted LiveView has to render the last few messages of a room, but
  this demo has no database. So every node runs one of these, subscribed to the
  cluster-wide `chat:history` topic. Because `ScalableChat.Chat.publish/3`
  broadcasts there, every node observes every message, and all the caches
  converge on the same content without ever talking to each other directly.

  It is a nice illustration of a general pattern: a replicated read model, fed
  by the same broadcast that drives the UI.

  ## What this deliberately is not

  It is not persistence, and it should not be mistaken for it:

    * a node that joins the cluster late starts with an empty cache - there is no
      backfill, so it only sees messages sent from that moment on, and
    * restarting the whole cluster loses everything.

  That trade is taken on purpose, to keep the project runnable with no external
  dependencies. Swapping in a real store is a two-place change - `list/1` and
  the write in `handle_info/2` - and that is exactly the seam where a production
  app would put Postgres, Cassandra, or Redis streams.

  ## Concurrency note

  Reads run in the calling process via `:ets.lookup/2` against a `:protected`
  table, so rendering history never waits behind this GenServer's mailbox. The
  GenServer exists only to own the table and to serialize writes.
  """

  use GenServer

  alias ScalableChat.Chat
  alias ScalableChat.Chat.Message

  @table __MODULE__
  @limit 50

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Recent messages for a room, oldest first, capped at #{@limit}.

  Safe to call from any process, including before the cache has seen anything.
  """
  @spec list(String.t()) :: [Message.t()]
  def list(room_id) do
    case :ets.lookup(@table, room_id) do
      [{^room_id, newest_first}] -> Enum.reverse(newest_first)
      [] -> []
    end
  catch
    # The table only exists once this process has started. Returning [] keeps a
    # very early render from crashing rather than just showing no backlog.
    :error, :badarg -> []
  end

  @impl true
  def init(_opts) do
    # :protected - any process may read, only the owner may write.
    :ets.new(@table, [:named_table, :protected, :set, read_concurrency: true])
    :ok = Chat.subscribe_history()
    {:ok, %{}}
  end

  @impl true
  def handle_info({:new_message, %Message{} = message}, state) do
    existing =
      case :ets.lookup(@table, message.room_id) do
        [{_room_id, newest_first}] -> newest_first
        [] -> []
      end

    # Stored newest-first so prepending is O(1); `list/1` reverses for display.
    :ets.insert(@table, {message.room_id, Enum.take([message | existing], @limit)})

    {:noreply, state}
  end

  @impl true
  def handle_info(_other, state), do: {:noreply, state}
end
