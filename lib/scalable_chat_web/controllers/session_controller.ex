defmodule ScalableChatWeb.SessionController do
  @moduledoc """
  Signing in and out.

  This is a plain controller rather than a LiveView for one concrete reason: a
  LiveView runs over a WebSocket and therefore cannot set a cookie. Establishing
  identity has to happen over HTTP first; everything after that is LiveView.
  """

  use ScalableChatWeb, :controller

  alias ScalableChat.Chat.Rooms

  def create(conn, %{"username" => raw}) do
    case Rooms.cast_username(raw) do
      {:ok, username} ->
        conn
        |> put_session(:username, username)
        |> redirect(to: ~p"/chat/#{Rooms.default_room()}")

      :error ->
        conn
        |> put_flash(:error, "Pick 1-20 characters: letters, numbers or underscore.")
        |> redirect(to: ~p"/")
    end
  end

  def delete(conn, _params) do
    conn
    |> configure_session(drop: true)
    |> redirect(to: ~p"/")
  end
end
