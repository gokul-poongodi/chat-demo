defmodule ScalableChat.Chat.Rooms do
  @moduledoc """
  Room identity and authorization.

  There is no room process and no room table. A room is just a string id that
  maps to a PubSub topic. That is why rooms cost nothing to create and why
  direct messages need no extra machinery at all: `dm_id/2` derives a stable id
  from two usernames, so both participants independently compute the *same*
  topic without any coordination, lookup or shared state.

  Usernames are restricted to lowercase alphanumerics and underscores. That is
  not fussiness - it guarantees `-` is a safe separator inside DM ids and keeps
  room ids usable as plain URL path segments.
  """

  @public [
    %{id: "general", name: "general"},
    %{id: "random", name: "random"},
    %{id: "elixir", name: "elixir"}
  ]

  @username_format ~r/^[a-z0-9_]{1,20}$/
  @dm_prefix "dm-"

  @doc "The fixed set of public rooms."
  def public, do: @public

  @doc "Whether `id` is one of the public rooms."
  def public?(id), do: Enum.any?(@public, &(&1.id == id))

  @doc "The default room a signed-in user lands in."
  def default_room, do: "general"

  @doc """
  Normalizes and validates a username.

  Returns `{:ok, username}` or `:error`. Accepts `nil` so callers can pass a
  possibly-absent session value straight in.
  """
  @spec cast_username(term()) :: {:ok, String.t()} | :error
  def cast_username(raw) do
    name = raw |> to_string() |> String.trim() |> String.downcase()

    if Regex.match?(@username_format, name), do: {:ok, name}, else: :error
  end

  @doc """
  The DM room id for two users, stable regardless of who opens it.

  Sorting is the whole trick: alice opening a DM with bob and bob opening one
  with alice both compute `"dm-alice-bob"`, so they land on the same topic
  without asking any server which room to use.
  """
  @spec dm_id(String.t(), String.t()) :: String.t()
  def dm_id(a, b), do: @dm_prefix <> Enum.join(Enum.sort([a, b]), "-")

  def dm?(@dm_prefix <> _rest), do: true
  def dm?(_), do: false

  @doc "The two usernames in a DM room id."
  def dm_members(@dm_prefix <> rest), do: String.split(rest, "-", parts: 2)
  def dm_members(_), do: []

  @doc "The other participant in a DM, from `me`'s point of view."
  def dm_peer(room_id, me) do
    case dm_members(room_id) do
      [^me, peer] -> peer
      [peer, ^me] -> peer
      _ -> nil
    end
  end

  @doc """
  Whether `username` may enter `room_id`.

  Public rooms are open to everyone; a DM is only open to its two members.
  Without this check, anyone could type another pair's DM id into the URL and
  subscribe to their topic.
  """
  @spec authorized?(String.t(), String.t()) :: boolean()
  def authorized?(room_id, username) do
    cond do
      public?(room_id) -> true
      dm?(room_id) -> username in dm_members(room_id)
      true -> false
    end
  end

  @doc "Human label for a room, relative to the viewing user."
  def label(room_id, me) do
    cond do
      public?(room_id) -> "#" <> room_id
      dm?(room_id) -> "@" <> (dm_peer(room_id, me) || "unknown")
      true -> room_id
    end
  end
end
