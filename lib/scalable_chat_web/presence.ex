defmodule ScalableChatWeb.Presence do
  @moduledoc """
  Cluster-wide presence tracking.

  `Phoenix.Presence` replicates its state between nodes over PubSub using a CRDT
  (specifically an ORSWOT), which means `list/1` eventually returns the same
  answer on every node, it tolerates netsplits and heals after them, and it needs
  no shared database or leader.

  ## Why the data shape matters here

  Presence is keyed by **username**, and each key carries a *list* of metas -
  one per tracked process, which in this app means one per browser session:

      %{
        "alice" => %{metas: [
          %{session_id: "a1", node: :"node1@127.0.0.1", room_id: "general"},
          %{session_id: "b2", node: :"node2@127.0.0.1", room_id: "dm-alice-bob"}
        ]}
      }

  So a user signed in from two tabs against two different servers shows up as one
  key with two metas, each stamped with the node serving it. That is the
  multi-session, multi-server requirement rendered directly out of the data
  structure, rather than something the app has to compute.

  Untracking is automatic: presence is tied to the LiveView process, so closing
  a tab removes exactly that one meta and leaves the user's other sessions
  alone.
  """

  use Phoenix.Presence,
    otp_app: :scalable_chat,
    pubsub_server: ScalableChat.PubSub
end
