defmodule ScalableChat.ChatTest do
  @moduledoc """
  Single-node tests for the publish/subscribe contract.

  These run in one VM, which is exactly the point: the code path a subscriber
  exercises is identical whether it is local or on another node, so verifying
  the contract here plus cluster formation separately covers the behaviour.
  Genuine multi-node checks live in the probe scripts described in the README.
  """

  use ExUnit.Case, async: false

  alias ScalableChat.Chat

  setup do
    # Each test gets its own room so the shared History cache cannot leak
    # messages between tests.
    room = "test-#{System.unique_integer([:positive])}"
    Chat.subscribe_room(room)
    on_exit(fn -> Chat.unsubscribe_room(room) end)
    {:ok, room: room}
  end

  describe "publish/3" do
    test "delivers to subscribers of the room topic", %{room: room} do
      assert {:ok, message} = Chat.publish(room, "alice", "hello")

      assert_receive {:new_message, received}, 1_000
      assert received.id == message.id
      assert received.body == "hello"
      assert received.username == "alice"
      assert received.room_id == room
      assert received.origin_node == node()
    end

    test "does not deliver to subscribers of other rooms", %{room: room} do
      other = "test-other-#{System.unique_integer([:positive])}"

      assert {:ok, _} = Chat.publish(other, "alice", "not for you")

      refute_receive {:new_message, %{body: "not for you"}}, 300
      assert Chat.list_messages(room) == []
    end

    test "trims the body", %{room: room} do
      assert {:ok, message} = Chat.publish(room, "alice", "  padded  ")
      assert message.body == "padded"
    end

    test "rejects an empty or whitespace-only body", %{room: room} do
      assert Chat.publish(room, "alice", "") == {:error, :empty}
      assert Chat.publish(room, "alice", "   \n ") == {:error, :empty}
      refute_receive {:new_message, _}, 200
    end

    test "rejects an oversized body", %{room: room} do
      assert Chat.publish(room, "alice", String.duplicate("x", 2_001)) == {:error, :too_long}
      assert {:ok, _} = Chat.publish(room, "alice", String.duplicate("x", 2_000))
    end

    test "assigns distinct ids so stream inserts never collide", %{room: room} do
      {:ok, a} = Chat.publish(room, "alice", "one")
      {:ok, b} = Chat.publish(room, "alice", "two")
      refute a.id == b.id
    end
  end

  describe "history" do
    test "records published messages in order", %{room: room} do
      {:ok, _} = Chat.publish(room, "alice", "first")
      {:ok, _} = Chat.publish(room, "bob", "second")

      # History is fed through PubSub, so allow the cache to observe them.
      assert eventually(fn -> length(Chat.list_messages(room)) == 2 end)

      assert Enum.map(Chat.list_messages(room), & &1.body) == ["first", "second"]
    end

    test "returns an empty list for a room nobody has used" do
      assert Chat.list_messages("never-used-#{System.unique_integer([:positive])}") == []
    end

    test "caps retained messages", %{room: room} do
      for n <- 1..60, do: {:ok, _} = Chat.publish(room, "alice", "msg-#{n}")

      assert eventually(fn -> length(Chat.list_messages(room)) == 50 end)

      bodies = Enum.map(Chat.list_messages(room), & &1.body)
      # Oldest are dropped, newest retained, order preserved.
      assert List.first(bodies) == "msg-11"
      assert List.last(bodies) == "msg-60"
    end
  end

  describe "broadcast_typing/2" do
    test "reaches other subscribers but not the sender", %{room: room} do
      parent = self()

      # A second subscriber stands in for another session of any user.
      other =
        spawn_link(fn ->
          Chat.subscribe_room(room)
          send(parent, :ready)

          receive do
            {:typing, who} -> send(parent, {:other_saw_typing, who})
          after
            1_000 -> send(parent, :other_saw_nothing)
          end
        end)

      assert_receive :ready, 1_000

      Chat.broadcast_typing(room, "alice")

      assert_receive {:other_saw_typing, "alice"}, 1_000
      # broadcast_from/4 excludes the calling process.
      refute_receive {:typing, _}, 200

      Process.exit(other, :normal)
    end

    test "is never recorded in history", %{room: room} do
      Chat.broadcast_typing(room, "alice")
      Process.sleep(200)
      assert Chat.list_messages(room) == []
    end
  end

  defp eventually(fun, attempts \\ 50) do
    cond do
      fun.() ->
        true

      attempts == 0 ->
        false

      true ->
        Process.sleep(20)
        eventually(fun, attempts - 1)
    end
  end
end
