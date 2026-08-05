defmodule ScalableChat.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      ScalableChatWeb.Telemetry,

      # 1. Form the cluster. Until nodes are connected, everything below is
      #    single-node. After they connect, everything below is cluster-wide -
      #    with no other change anywhere in the codebase.
      {Cluster.Supervisor,
       [Application.get_env(:libcluster, :topologies, []), [name: ScalableChat.ClusterSupervisor]]},

      # 2. PubSub. Started with the default adapter, Phoenix.PubSub.PG2, which
      #    uses Erlang's :pg process groups. This is what makes broadcasts cross
      #    node boundaries for free. Must start before anything that subscribes.
      {Phoenix.PubSub, name: ScalableChat.PubSub},

      # 3. Presence replicates over PubSub, so it starts after it.
      ScalableChatWeb.Presence,

      # 4. Per-node message cache. Subscribes on init, hence after PubSub.
      ScalableChat.Chat.History,

      # 5. Serve requests last, once the machinery above is ready.
      ScalableChatWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: ScalableChat.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    ScalableChatWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
