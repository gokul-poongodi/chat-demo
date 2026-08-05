defmodule ScalableChat.Chat.RoomsTest do
  use ExUnit.Case, async: true

  alias ScalableChat.Chat.Rooms

  describe "cast_username/1" do
    test "normalizes case and surrounding whitespace" do
      assert Rooms.cast_username("  Alice  ") == {:ok, "alice"}
    end

    test "accepts letters, digits and underscores" do
      assert Rooms.cast_username("alice_99") == {:ok, "alice_99"}
    end

    test "rejects anything that would break a room id or URL" do
      # `-` is the DM separator, so it must not appear in a username.
      for bad <- ["", "   ", "alice-bob", "alice bob", "alice!", "a/b", nil] do
        assert Rooms.cast_username(bad) == :error, "expected #{inspect(bad)} to be rejected"
      end
    end

    test "rejects usernames longer than 20 characters" do
      assert Rooms.cast_username(String.duplicate("a", 20)) == {:ok, String.duplicate("a", 20)}
      assert Rooms.cast_username(String.duplicate("a", 21)) == :error
    end
  end

  describe "dm_id/2" do
    test "is stable regardless of argument order" do
      # This is what lets two users independently derive the same topic with no
      # coordination between them.
      assert Rooms.dm_id("alice", "bob") == Rooms.dm_id("bob", "alice")
    end

    test "produces a URL-safe id" do
      assert Rooms.dm_id("bob", "alice") == "dm-alice-bob"
    end

    test "round-trips through dm_members/1 and dm_peer/2" do
      id = Rooms.dm_id("alice", "bob")

      assert Rooms.dm?(id)
      assert Rooms.dm_members(id) == ["alice", "bob"]
      assert Rooms.dm_peer(id, "alice") == "bob"
      assert Rooms.dm_peer(id, "bob") == "alice"
    end

    test "public room ids are not mistaken for DMs" do
      refute Rooms.dm?("general")
      assert Rooms.dm_members("general") == []
    end
  end

  describe "authorized?/2" do
    test "public rooms are open to anyone" do
      assert Rooms.authorized?("general", "eve")
    end

    test "a DM is open only to its two members" do
      id = Rooms.dm_id("alice", "bob")

      assert Rooms.authorized?(id, "alice")
      assert Rooms.authorized?(id, "bob")
      # Without this, guessing a URL would subscribe you to someone else's topic.
      refute Rooms.authorized?(id, "eve")
    end

    test "unknown rooms are closed" do
      refute Rooms.authorized?("not-a-room", "alice")
      refute Rooms.authorized?("", "alice")
    end
  end

  describe "label/2" do
    test "prefixes public rooms with # and DMs with the other person's name" do
      assert Rooms.label("general", "alice") == "#general"
      assert Rooms.label(Rooms.dm_id("alice", "bob"), "alice") == "@bob"
      assert Rooms.label(Rooms.dm_id("alice", "bob"), "bob") == "@alice"
    end
  end
end
