defmodule ScalableChatWeb.Router do
  use ScalableChatWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {ScalableChatWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", ScalableChatWeb do
    pipe_through :browser

    get "/", PageController, :home
    post "/session", SessionController, :create
    delete "/session", SessionController, :delete

    # A single live_session means switching rooms is a patch over the existing
    # WebSocket rather than a fresh connection and remount.
    live_session :chat, on_mount: {ScalableChatWeb.UserAuth, :require_username} do
      live "/chat", ChatLive, :index
      live "/chat/:room_id", ChatLive, :room
    end
  end

  # Other scopes may use custom stacks.
  # scope "/api", ScalableChatWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard in development
  if Application.compile_env(:scalable_chat, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: ScalableChatWeb.Telemetry
    end
  end
end
