defmodule ScalableChat.Chat do
  @moduledoc """
  The chat context: topics, publishing, and subscription.

  ## How the distribution actually works

  `Phoenix.PubSub` is started with its default adapter, `Phoenix.PubSub.PG2`,
  which is built on Erlang's `:pg` process groups. `:pg` is cluster-wide, so a
  `broadcast/3` executed on node1 is delivered to subscriber processes living on
  node2 and node3 with no broker, no Redis, and no code of ours involved.

  That is worth stating plainly: **nothing in this module is aware of
  distribution.** There is no node list here, no routing, no replication logic.
  Every distributed property of this app falls out of two things - `libcluster`
  connecting the nodes, and PubSub riding on top of that connection.

  ## How multi-session works

  By exactly the same mechanism, which is the point. Every LiveView is its own
  process, and each one subscribes to the room topic it is displaying. One user
  signed in from four tabs spread across three nodes is simply four subscriber
  processes on one topic. There is no per-user fan-out, no session registry, and
  no session affinity requirement - a consequence being that a load balancer may
  route each WebSocket to any node it likes.

  ## Topics used

    * `chat:room:<room_id>` - messages and typing notifications for one room
    * `chat:history`        - every message, for each node's history cache
    * `chat:presence`       - the Phoenix.Presence topic for online users
  """

  alias ScalableChat.Chat.History
  alias ScalableChat.Chat.Message

  @pubsub ScalableChat.PubSub
  @history_topic "chat:history"
  @presence_topic "chat:presence"
  @max_body 2_000

  @doc "Topic carrying messages and typing events for one room."
  def room_topic(room_id), do: "chat:room:" <> room_id

  @doc "Topic that `Phoenix.Presence` tracks online users on."
  def presence_topic, do: @presence_topic

  def subscribe_room(room_id), do: Phoenix.PubSub.subscribe(@pubsub, room_topic(room_id))
  def unsubscribe_room(room_id), do: Phoenix.PubSub.unsubscribe(@pubsub, room_topic(room_id))
  def subscribe_history, do: Phoenix.PubSub.subscribe(@pubsub, @history_topic)
  def subscribe_presence, do: Phoenix.PubSub.subscribe(@pubsub, @presence_topic)

  @doc """
  Validates a message body, then fans it out across the entire cluster.

  There are two broadcasts, deliberately, because they have different audiences
  and different lifetimes:

    1. the **room topic** reaches the LiveViews currently displaying that room,
       wherever in the cluster they happen to be running, and
    2. the **history topic** reaches every node's `History` cache.

  The second cannot be folded into the first. A node where nobody currently has
  the room open still has to record the message, otherwise a tab opened on that
  node a moment later would show an incomplete backlog.

  Returns `{:ok, message}` or `{:error, :empty | :too_long}`.
  """
  @spec publish(String.t(), String.t(), String.t()) ::
          {:ok, Message.t()} | {:error, :empty | :too_long}
  def publish(room_id, username, body) do
    with {:ok, body} <- cast_body(body) do
      message = Message.new(room_id, username, body)

      :ok = Phoenix.PubSub.broadcast(@pubsub, room_topic(room_id), {:new_message, message})
      :ok = Phoenix.PubSub.broadcast(@pubsub, @history_topic, {:new_message, message})

      {:ok, message}
    end
  end

  @doc "Recent messages for a room, oldest first, read from this node's cache."
  @spec list_messages(String.t()) :: [Message.t()]
  def list_messages(room_id), do: History.list(room_id)

  @doc """
  Announces that `username` is typing in `room_id`.

  Uses `broadcast_from/4` so the calling process is skipped: you never see your
  own typing indicator. Note that your *other* sessions still do, which is a
  small honest demonstration that sessions really are independent subscribers
  and not a per-user aggregate.

  Typing is broadcast on the room topic but never on the history topic, so it is
  never recorded. Modelling transient signals as their own message type is what
  keeps them out of the message log.
  """
  @spec broadcast_typing(String.t(), String.t()) :: :ok
  def broadcast_typing(room_id, username) do
    Phoenix.PubSub.broadcast_from(@pubsub, self(), room_topic(room_id), {:typing, username})
  end

  defp cast_body(body) do
    case String.trim(to_string(body)) do
      "" -> {:error, :empty}
      trimmed when byte_size(trimmed) > @max_body -> {:error, :too_long}
      trimmed -> {:ok, trimmed}
    end
  end
end
