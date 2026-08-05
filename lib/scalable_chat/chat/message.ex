defmodule ScalableChat.Chat.Message do
  @moduledoc """
  A single chat message.

  A plain struct rather than an Ecto schema, because this demo has no database.
  A message exists only as a PubSub payload and inside each node's
  `ScalableChat.Chat.History` cache.

  `origin_node` has no functional purpose. It records which node accepted the
  message so the UI can prove that a message rendered in a browser talking to
  node2 was actually published by node1.
  """

  @enforce_keys [:id, :room_id, :username, :body, :origin_node, :sent_at]
  defstruct [:id, :room_id, :username, :body, :origin_node, :sent_at]

  @type t :: %__MODULE__{
          id: String.t(),
          room_id: String.t(),
          username: String.t(),
          body: String.t(),
          origin_node: node(),
          sent_at: DateTime.t()
        }

  @doc """
  Builds a message.

  The id is random rather than a counter: ids are minted concurrently on every
  node, so there is no cluster-wide sequence to draw from without introducing a
  coordination point. 12 random bytes is plenty to keep LiveView stream DOM ids
  unique, and it means message creation needs no network round trip.
  """
  @spec new(String.t(), String.t(), String.t()) :: t()
  def new(room_id, username, body) do
    %__MODULE__{
      id: Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false),
      room_id: room_id,
      username: username,
      body: body,
      origin_node: node(),
      sent_at: DateTime.utc_now()
    }
  end
end
