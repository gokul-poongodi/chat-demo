defmodule ScalableChatWeb.UserAuth do
  @moduledoc """
  Minimal identity: a username stored in the session cookie.

  There is no password and no user table, because this project is a
  demonstration of distributed messaging rather than of authentication. Anything
  real would replace this module wholesale (see `mix phx.gen.auth`) without
  touching the chat layer, which only ever receives a username string.

  Note what is *not* here: no server-side session store, no sticky-session
  requirement, nothing node-local. The cookie is signed by `secret_key_base`,
  which every node shares, so a browser can reconnect to any node in the cluster
  and still be recognised.
  """

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [redirect: 2]

  alias ScalableChat.Chat.Rooms

  @doc """
  `on_mount` hook that requires a valid username in the session.

  Assigns `:username` on success, otherwise halts and sends the visitor back to
  the sign-in page.
  """
  def on_mount(:require_username, _params, session, socket) do
    case Rooms.cast_username(session["username"]) do
      {:ok, username} -> {:cont, assign(socket, :username, username)}
      :error -> {:halt, redirect(socket, to: "/")}
    end
  end
end
