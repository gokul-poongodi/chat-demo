defmodule ScalableChatWeb.ChatLiveTest do
  use ScalableChatWeb.ConnCase

  import Phoenix.LiveViewTest

  alias ScalableChat.Chat.Rooms

  defp signed_in(conn, username) do
    Plug.Test.init_test_session(conn, %{"username" => username})
  end

  describe "access control" do
    test "an anonymous visitor is sent to sign in", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/chat/general")
    end

    test "a signed-in user can open a public room", %{conn: conn} do
      {:ok, _view, html} = conn |> signed_in("alice") |> live(~p"/chat/general")

      assert html =~ "#general"
      assert html =~ "alice"
    end

    test "a user can open their own DM", %{conn: conn} do
      room = Rooms.dm_id("alice", "bob")
      {:ok, _view, html} = conn |> signed_in("alice") |> live(~p"/chat/#{room}")

      assert html =~ "@bob"
      assert html =~ "direct message"
    end

    test "a user cannot open someone else's DM", %{conn: conn} do
      room = Rooms.dm_id("bob", "eve")

      assert {:error, {:live_redirect, %{to: "/chat/general"}}} =
               conn |> signed_in("alice") |> live(~p"/chat/#{room}")
    end
  end

  describe "sending messages" do
    test "a sent message is rendered back", %{conn: conn} do
      {:ok, view, _html} = conn |> signed_in("alice") |> live(~p"/chat/general")

      view |> form("#composer", %{"body" => "hello from the test"}) |> render_submit()

      # Note the sender does not render optimistically: it displays the message
      # only when the PubSub broadcast comes back to it, on the same code path
      # every other subscriber uses. So the submit response itself is empty of
      # the message and we have to wait for the round trip.
      assert eventually(fn -> render(view) =~ "hello from the test" end)
      assert render(view) =~ "alice"
    end

    test "an empty message is ignored", %{conn: conn} do
      {:ok, view, _html} = conn |> signed_in("alice") |> live(~p"/chat/general")

      html = view |> form("#composer", %{"body" => "   "}) |> render_submit()

      refute html =~ "text-error"
    end

    test "an oversized message reports an error", %{conn: conn} do
      {:ok, view, _html} = conn |> signed_in("alice") |> live(~p"/chat/general")

      html =
        view
        |> form("#composer", %{"body" => String.duplicate("x", 2_001)})
        |> render_submit()

      assert html =~ "too long"
    end
  end

  describe "multiple sessions" do
    test "two independent sessions both receive a message", %{conn: conn} do
      room = "general"

      # Two separate LiveView processes, exactly as two browser tabs would be.
      {:ok, alice, _} = build_conn() |> signed_in("alice") |> live(~p"/chat/#{room}")
      {:ok, bob, _} = build_conn() |> signed_in("bob") |> live(~p"/chat/#{room}")
      {:ok, alice_tab2, _} = conn |> signed_in("alice") |> live(~p"/chat/#{room}")

      body = "broadcast-#{System.unique_integer([:positive])}"
      alice |> form("#composer", %{"body" => body}) |> render_submit()

      # The sender, the other user, and alice's *other* session all see it -
      # via one PubSub broadcast, with no per-session bookkeeping.
      assert render(alice) =~ body
      assert render(bob) =~ body
      assert render(alice_tab2) =~ body
    end

    test "a message in one room does not leak into another", %{conn: conn} do
      {:ok, in_general, _} = build_conn() |> signed_in("alice") |> live(~p"/chat/general")
      {:ok, in_random, _} = conn |> signed_in("bob") |> live(~p"/chat/random")

      body = "isolated-#{System.unique_integer([:positive])}"
      in_general |> form("#composer", %{"body" => body}) |> render_submit()

      assert render(in_general) =~ body
      refute render(in_random) =~ body
    end

    test "a DM is not visible to a third party", %{conn: conn} do
      dm = Rooms.dm_id("alice", "bob")

      {:ok, alice, _} = build_conn() |> signed_in("alice") |> live(~p"/chat/#{dm}")
      {:ok, eve, _} = conn |> signed_in("eve") |> live(~p"/chat/general")

      body = "secret-#{System.unique_integer([:positive])}"
      alice |> form("#composer", %{"body" => body}) |> render_submit()

      assert render(alice) =~ body
      refute render(eve) =~ body
    end
  end

  describe "presence" do
    test "another user's session shows up in the online list", %{conn: conn} do
      {:ok, _bob, _} = build_conn() |> signed_in("bob") |> live(~p"/chat/general")
      {:ok, alice, _} = conn |> signed_in("alice") |> live(~p"/chat/general")

      # Presence replicates asynchronously, so poll rather than assume.
      assert eventually(fn -> render(alice) =~ "bob" end)
    end

    test "a second session for the same user is counted", %{conn: conn} do
      user = "alice"
      {:ok, _tab1, _} = build_conn() |> signed_in(user) |> live(~p"/chat/general")
      {:ok, view, _} = conn |> signed_in(user) |> live(~p"/chat/general")

      # "×2" is the session badge: one presence key, two metas.
      assert eventually(fn -> render(view) =~ "×2" end)
    end
  end

  describe "typing indicators" do
    test "another session sees the indicator, the sender does not", %{conn: conn} do
      {:ok, alice, _} = build_conn() |> signed_in("alice") |> live(~p"/chat/general")
      {:ok, bob, _} = conn |> signed_in("bob") |> live(~p"/chat/general")

      alice |> form("#composer", %{"body" => "typ"}) |> render_change()

      assert eventually(fn -> render(bob) =~ "alice is typing" end)
      refute render(alice) =~ "is typing"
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
