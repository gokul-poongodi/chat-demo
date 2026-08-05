defmodule ScalableChatWeb.PageControllerTest do
  use ScalableChatWeb.ConnCase

  test "GET / shows the sign-in form", %{conn: conn} do
    conn = get(conn, ~p"/")
    html = html_response(conn, 200)

    assert html =~ "Scalable Chat"
    assert html =~ "Join chat"
  end

  test "GET / skips sign-in when the browser already has a username", %{conn: conn} do
    conn =
      conn
      |> Plug.Test.init_test_session(%{"username" => "alice"})
      |> get(~p"/")

    assert redirected_to(conn) == ~p"/chat/general"
  end

  test "POST /session accepts a valid username and lands in the default room", %{conn: conn} do
    conn = post(conn, ~p"/session", %{"username" => "Alice"})

    assert redirected_to(conn) == ~p"/chat/general"
    # Normalized on the way in, so room ids stay predictable.
    assert get_session(conn, :username) == "alice"
  end

  test "POST /session rejects a username that would break room ids", %{conn: conn} do
    conn = post(conn, ~p"/session", %{"username" => "alice-bob"})

    assert redirected_to(conn) == ~p"/"
    assert get_session(conn, :username) == nil
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "1-20 characters"
  end

  test "DELETE /session signs the user out", %{conn: conn} do
    conn =
      conn
      |> Plug.Test.init_test_session(%{"username" => "alice"})
      |> delete(~p"/session")

    assert redirected_to(conn) == ~p"/"

    # The session is only dropped as the response is sent, so reading it off
    # this conn still shows the old value. Recycling into a fresh request is
    # what actually proves the browser lost its identity.
    conn = conn |> recycle() |> get(~p"/")
    assert html_response(conn, 200) =~ "Join chat"
  end
end
