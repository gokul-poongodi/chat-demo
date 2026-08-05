defmodule ScalableChatWeb.ChatLive do
  @moduledoc """
  The chat UI.

  Worth noticing how little of this module is about distribution. It subscribes
  to a topic, it broadcasts to a topic, and it tracks presence. Whether the other
  participants are in the same BEAM VM or on a different machine never comes up,
  because PubSub has already abstracted that away.

  The only distribution-aware code here exists purely to *display* the cluster
  (`:net_kernel.monitor_nodes/1` and the node badges), so you can watch it work.
  Delete all of it and the chat still functions identically across nodes.
  """

  use ScalableChatWeb, :live_view

  alias ScalableChat.Chat
  alias ScalableChat.Chat.Rooms
  alias ScalableChatWeb.Presence

  # Server-side throttle: a busy keyboard should not turn into a cluster-wide
  # broadcast per keystroke.
  @typing_throttle_ms 1_000
  # How long an indicator survives without a refresh.
  @typing_ttl_ms 3_000

  @impl true
  def mount(_params, _session, socket) do
    # One id per LiveView process, which means one per browser tab. Deliberately
    # *not* derived from the cookie: two tabs share a cookie, but they must count
    # as two sessions for this demo to demonstrate anything.
    session_id = Base.url_encode64(:crypto.strong_rand_bytes(6), padding: false)

    if connected?(socket) do
      Chat.subscribe_presence()
      # Event-driven cluster view rather than polling. Sends us {:nodeup, node}
      # and {:nodedown, node} as the cluster changes shape.
      :net_kernel.monitor_nodes(true)
    end

    socket =
      socket
      |> assign(
        session_id: session_id,
        room_id: nil,
        tracked?: false,
        typing: %{},
        # nil rather than 0: monotonic time has an arbitrary origin and is
        # routinely negative, so a 0 sentinel would make the throttle below
        # never open and typing indicators would never be sent at all.
        last_typing_at: nil,
        nodes: Enum.sort(Node.list()),
        users: []
      )
      |> stream(:messages, [])

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    room_id = params["room_id"] || Rooms.default_room()

    cond do
      not Rooms.authorized?(room_id, socket.assigns.username) ->
        {:noreply,
         socket
         |> put_flash(:error, "That conversation isn't yours to open.")
         |> push_navigate(to: ~p"/chat/#{Rooms.default_room()}")}

      room_id == socket.assigns.room_id ->
        {:noreply, socket}

      true ->
        {:noreply, join_room(socket, room_id)}
    end
  end

  # Moving between rooms is just changing which topic this process listens to.
  defp join_room(socket, room_id) do
    if connected?(socket) do
      if previous = socket.assigns.room_id, do: Chat.unsubscribe_room(previous)
      Chat.subscribe_room(room_id)
    end

    socket
    |> assign(room_id: room_id, typing: %{})
    |> track_presence(room_id)
    # `reset: true` swaps the whole list when the room changes.
    |> stream(:messages, Chat.list_messages(room_id), reset: true)
  end

  # Already tracked, so this is a room change: amend the existing meta rather
  # than tracking a second time, which would double-count the session.
  defp track_presence(%{assigns: %{tracked?: true}} = socket, room_id) do
    Presence.update(self(), Chat.presence_topic(), socket.assigns.username, fn meta ->
      %{meta | room_id: room_id}
    end)

    socket
  end

  defp track_presence(socket, room_id) do
    if connected?(socket) do
      {:ok, _ref} =
        Presence.track(self(), Chat.presence_topic(), socket.assigns.username, %{
          session_id: socket.assigns.session_id,
          node: node(),
          room_id: room_id,
          online_at: DateTime.utc_now()
        })

      socket |> assign(tracked?: true) |> assign_users()
    else
      socket
    end
  end

  @impl true
  def handle_event("send", %{"body" => body}, socket) do
    case Chat.publish(socket.assigns.room_id, socket.assigns.username, body) do
      {:ok, _message} ->
        # Clear the composer only once the message is actually out, so the input
        # emptying is real confirmation rather than an optimistic guess.
        {:noreply, push_event(socket, "chat:sent", %{})}

      {:error, :empty} ->
        {:noreply, socket}

      {:error, :too_long} ->
        {:noreply, put_flash(socket, :error, "That message is too long.")}
    end
  end

  @impl true
  def handle_event("typing", _params, socket) do
    now = System.monotonic_time(:millisecond)

    if due?(socket.assigns.last_typing_at, now) do
      Chat.broadcast_typing(socket.assigns.room_id, socket.assigns.username)
      {:noreply, assign(socket, last_typing_at: now)}
    else
      {:noreply, socket}
    end
  end

  defp due?(nil, _now), do: true
  defp due?(last, now), do: now - last > @typing_throttle_ms

  # A message published anywhere in the cluster. Nothing here distinguishes a
  # local broadcast from a remote one, because there is no difference.
  @impl true
  def handle_info({:new_message, message}, socket) do
    {:noreply, stream_insert(socket, :messages, message)}
  end

  @impl true
  def handle_info({:typing, username}, socket) do
    # Refcount rather than a single flag, so overlapping timers from successive
    # keystrokes cannot clear an indicator that is still current.
    Process.send_after(self(), {:typing_expired, username}, @typing_ttl_ms)
    {:noreply, update(socket, :typing, &Map.update(&1, username, 1, fn n -> n + 1 end))}
  end

  @impl true
  def handle_info({:typing_expired, username}, socket) do
    typing =
      case Map.get(socket.assigns.typing, username) do
        nil -> socket.assigns.typing
        1 -> Map.delete(socket.assigns.typing, username)
        n -> Map.put(socket.assigns.typing, username, n - 1)
      end

    {:noreply, assign(socket, typing: typing)}
  end

  @impl true
  def handle_info(%Phoenix.Socket.Broadcast{event: "presence_diff"}, socket) do
    # The diff is available, but rebuilding from `list/1` keeps this simple and
    # is cheap at demo scale. A large deployment would apply joins and leaves
    # incrementally instead.
    {:noreply, assign_users(socket)}
  end

  @impl true
  def handle_info({node_event, _node}, socket) when node_event in [:nodeup, :nodedown] do
    {:noreply, assign(socket, nodes: Enum.sort(Node.list()))}
  end

  @impl true
  def handle_info(_message, socket), do: {:noreply, socket}

  defp assign_users(socket) do
    users =
      Chat.presence_topic()
      |> Presence.list()
      |> Enum.map(fn {username, %{metas: metas}} ->
        %{
          username: username,
          # One meta per live session, so this is literally the tab count.
          sessions: length(metas),
          nodes: metas |> Enum.map(& &1.node) |> Enum.uniq() |> Enum.sort(),
          rooms: MapSet.new(metas, & &1.room_id)
        }
      end)
      |> Enum.sort_by(& &1.username)

    assign(socket, users: users)
  end

  defp here_count(users, room_id) do
    Enum.count(users, &MapSet.member?(&1.rooms, room_id))
  end

  defp short_node(node_name) do
    node_name |> to_string() |> String.split("@") |> hd()
  end

  # Stable colour per node so you can recognise them at a glance.
  defp node_class(node_name) do
    case :erlang.phash2(node_name, 3) do
      0 -> "bg-primary/15 text-primary"
      1 -> "bg-secondary/20 text-secondary"
      2 -> "bg-accent/20 text-accent"
    end
  end

  defp typing_label(typing) do
    case Map.keys(typing) |> Enum.sort() do
      [] -> nil
      [one] -> "#{one} is typing…"
      names -> "#{Enum.join(names, ", ")} are typing…"
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="h-dvh flex flex-col bg-base-100 text-base-content">
      <header class="flex items-center gap-3 border-b border-base-300 px-4 py-2 text-sm">
        <span class="font-semibold">Scalable Chat</span>

        <span class={["rounded px-2 py-0.5 font-mono text-xs", node_class(node())]}>
          this node: {short_node(node())}
        </span>

        <span class="hidden items-center gap-1 text-xs opacity-70 sm:flex">
          cluster: <span :if={@nodes == []} class="italic">alone</span>
          <span
            :for={peer <- @nodes}
            class={["rounded px-1.5 py-0.5 font-mono", node_class(peer)]}
          >
            {short_node(peer)}
          </span>
        </span>

        <div class="ml-auto flex items-center gap-3">
          <span class="text-xs opacity-70">
            you are <span class="font-semibold">{@username}</span>
            <span class="font-mono opacity-60">#{@session_id}</span>
          </span>
          <.link
            href={~p"/session"}
            method="delete"
            class="text-xs underline opacity-70 hover:opacity-100"
          >
            sign out
          </.link>
        </div>
      </header>

      <p
        :if={Phoenix.Flash.get(@flash, :error)}
        class="bg-error/10 px-4 py-1 text-xs text-error"
      >
        {Phoenix.Flash.get(@flash, :error)}
      </p>

      <div class="flex min-h-0 flex-1">
        <aside class="w-56 shrink-0 overflow-y-auto border-r border-base-300 p-3 text-sm">
          <p class="mb-1 text-xs font-semibold uppercase opacity-50">Rooms</p>
          <ul class="mb-5 space-y-0.5">
            <li :for={room <- Rooms.public()}>
              <.link
                patch={~p"/chat/#{room.id}"}
                class={[
                  "flex items-center justify-between rounded px-2 py-1",
                  @room_id == room.id && "bg-base-300 font-semibold",
                  @room_id != room.id && "hover:bg-base-200"
                ]}
              >
                <span>#{room.name}</span>
                <span :if={here_count(@users, room.id) > 0} class="text-xs opacity-50">
                  {here_count(@users, room.id)}
                </span>
              </.link>
            </li>
          </ul>

          <p class="mb-1 text-xs font-semibold uppercase opacity-50">
            Online · {length(@users)}
          </p>
          <ul class="space-y-1.5">
            <li :for={user <- @users}>
              <div class="flex items-baseline gap-1">
                <.link
                  :if={user.username != @username}
                  patch={~p"/chat/#{Rooms.dm_id(@username, user.username)}"}
                  class="truncate hover:underline"
                  title={"Direct message #{user.username}"}
                >
                  {user.username}
                </.link>
                <span :if={user.username == @username} class="truncate font-semibold">
                  {user.username} <span class="text-xs opacity-50">(you)</span>
                </span>
                <span
                  :if={user.sessions > 1}
                  class="rounded bg-base-300 px-1 text-[10px]"
                  title="Open sessions for this user"
                >
                  ×{user.sessions}
                </span>
              </div>
              <div class="mt-0.5 flex flex-wrap gap-1">
                <span
                  :for={peer <- user.nodes}
                  class={["rounded px-1 font-mono text-[10px]", node_class(peer)]}
                >
                  {short_node(peer)}
                </span>
              </div>
            </li>
          </ul>
        </aside>

        <section class="flex min-w-0 flex-1 flex-col">
          <div class="flex items-baseline gap-2 border-b border-base-300 px-4 py-2">
            <h1 class="font-semibold">{Rooms.label(@room_id, @username)}</h1>
            <span :if={Rooms.dm?(@room_id)} class="text-xs opacity-60">direct message</span>
            <span class="ml-auto text-xs opacity-50">
              {here_count(@users, @room_id)} here
            </span>
          </div>

          <div
            id="messages"
            phx-update="stream"
            phx-hook=".Autoscroll"
            class="flex-1 space-y-2 overflow-y-auto px-4 py-3"
          >
            <p id="messages-empty" class="hidden text-sm opacity-50 only:block">
              No messages yet. Anything sent here reaches every node in the cluster.
            </p>

            <div :for={{dom_id, message} <- @streams.messages} id={dom_id} class="text-sm">
              <div class="flex items-baseline gap-2">
                <span class="font-semibold">{message.username}</span>
                <span class="text-xs opacity-40">
                  {Calendar.strftime(message.sent_at, "%H:%M:%S")}
                </span>
                <span
                  class={["rounded px-1 font-mono text-[10px]", node_class(message.origin_node)]}
                  title="Node that published this message"
                >
                  via {short_node(message.origin_node)}
                </span>
              </div>
              <p class="whitespace-pre-wrap break-words">{message.body}</p>
            </div>
          </div>

          <div class="h-5 px-4 text-xs italic opacity-60">
            {typing_label(@typing)}
          </div>

          <form
            id="composer"
            phx-submit="send"
            phx-change="typing"
            phx-hook=".Composer"
            class="flex gap-2 border-t border-base-300 p-3"
          >
            <input
              type="text"
              name="body"
              autocomplete="off"
              placeholder={"Message #{Rooms.label(@room_id, @username)}"}
              class="input input-bordered input-sm flex-1"
            />
            <button type="submit" class="btn btn-primary btn-sm">Send</button>
          </form>
        </section>
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".Composer">
        export default {
          mounted() {
            this.input = this.el.querySelector("input[name=body]")
            this.input.focus()
            // Server confirms the broadcast happened before we clear the field.
            this.handleEvent("chat:sent", () => {
              this.input.value = ""
              this.input.focus()
            })
          }
        }
      </script>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".Autoscroll">
        export default {
          mounted() { this.pin() },
          // Only follow new messages if the reader was already at the bottom,
          // so scrolling back through history is not yanked away from them.
          beforeUpdate() {
            const slack = this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight
            this.wasAtBottom = slack < 60
          },
          updated() { if (this.wasAtBottom !== false) this.pin() },
          pin() { this.el.scrollTop = this.el.scrollHeight }
        }
      </script>
    </div>
    """
  end
end
