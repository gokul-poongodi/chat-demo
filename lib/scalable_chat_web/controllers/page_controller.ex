defmodule ScalableChatWeb.PageController do
  use ScalableChatWeb, :controller

  alias ScalableChat.Chat.Rooms

  @doc """
  Sign-in page, or a straight redirect if this browser already has a username.
  """
  def home(conn, _params) do
    case Rooms.cast_username(get_session(conn, :username)) do
      {:ok, _username} -> redirect(conn, to: ~p"/chat/#{Rooms.default_room()}")
      :error -> render(conn, :home, layout: false)
    end
  end
end
