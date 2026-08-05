# Scalable Chat

A minimal chat app that demonstrates distributed messaging with Elixir, Phoenix
PubSub and LiveView across a **3-node BEAM cluster**, with no message broker and
no database.

Built with Elixir 1.20 / OTP 27, Phoenix 1.8, LiveView 1.2.

## The one idea worth taking away

Phoenix PubSub's default adapter (`Phoenix.PubSub.PG2`) is built on Erlang's
`:pg` process groups, and `:pg` is **cluster-wide**. So this:

```elixir
Phoenix.PubSub.broadcast(ScalableChat.PubSub, "chat:room:general", {:new_message, msg})
```

executed on node1 delivers to subscriber processes on node2 and node3, with no
Redis, no Kafka, no NATS, and no code of yours involved.

Which means **"distributed messaging" is not a feature you build here.** It is
what you get for free the moment the BEAM nodes are connected. The only
distribution work in this project is cluster formation — 12 lines of
`libcluster` config. Read [`lib/scalable_chat/chat.ex`](lib/scalable_chat/chat.ex)
and notice there is no node list, no routing, and no replication logic anywhere
in it.

**Multi-session works by the same mechanism, and that is the real point.** Every
LiveView is its own process, and each subscribes to the topic it is displaying.
One user signed into four tabs spread over three servers is simply four
subscriber processes on one topic. There is no per-user fan-out, no session
registry, and no special case for it anywhere in the code.

A consequence worth naming: because any node can serve any session, **you do not
need sticky sessions at the load balancer.** That is the property that actually
makes this scale horizontally.

## Running it

```bash
mix setup          # deps + assets
./scripts/cluster.sh   # starts all 3 nodes, Ctrl-C stops them
```

Or one node per terminal, which gives nicer logs:

```bash
./scripts/node.sh 1    # node1@127.0.0.1 -> http://localhost:4000
./scripts/node.sh 2    # node2@127.0.0.1 -> http://localhost:4001
./scripts/node.sh 3    # node3@127.0.0.1 -> http://localhost:4002
```

### Seeing the thing it is meant to demonstrate

**User A and User B on different servers.** Open <http://localhost:4000> as
`alice`, and <http://localhost:4001> in a *different browser or a private window*
as `bob`. Chat in `#general`. Each message shows a `via nodeN` badge naming the
node that published it — so you can see alice's messages arriving in bob's
browser from a different server.

> Use a private window or a second browser for the second user. Two normal tabs
> share one cookie, so they would be the *same* user — which is the multi-session
> case below, not the two-user case.

**User A in multiple sessions across servers.** With alice still signed in on
4000, open <http://localhost:4002> and sign in as `alice` again. The sidebar now
shows `alice ×2` with a badge for each node she is on. Send a message from either
session: it appears in **both** of alice's sessions and in bob's, from one
broadcast.

**Direct messages.** Click any name in the online list to open a DM. DM room ids
are derived by sorting the two usernames (`dm-alice-bob`), so both participants
independently compute the same topic with no coordination and no DM table.

**Cluster liveness.** The header shows this node and its connected peers. Kill a
node (`Ctrl-C` in its terminal) and watch it drop out of the other browsers'
headers; restart it and watch it rejoin. Chat keeps working throughout among the
survivors.

## Architecture

```
Browser (LiveView over WebSocket)
        │
        ▼
ChatLive  ── subscribes to "chat:room:<id>" ──┐
        │                                     │
        │  publish/3                          │  {:new_message, msg}
        ▼                                     │
ScalableChat.Chat ──── Phoenix.PubSub (PG2 / :pg) ────┐
        │                                             │  cluster-wide
        └── also broadcasts to "chat:history" ───► History (ETS, per node)
                                                      │
     libcluster ── connects node1 ↔ node2 ↔ node3 ────┘
```

| Concern | Mechanism | File |
| --- | --- | --- |
| Cluster formation | `libcluster`, Epmd strategy | [`config/runtime.exs`](config/runtime.exs) |
| Message fan-out | `Phoenix.PubSub` (PG2 adapter) | [`lib/scalable_chat/chat.ex`](lib/scalable_chat/chat.ex) |
| Who's online, where | `Phoenix.Presence` (CRDT) | [`lib/scalable_chat_web/presence.ex`](lib/scalable_chat_web/presence.ex) |
| Recent messages | ETS cache fed via PubSub | [`lib/scalable_chat/chat/history.ex`](lib/scalable_chat/chat/history.ex) |
| Rooms and DM ids | Pure functions, no storage | [`lib/scalable_chat/chat/rooms.ex`](lib/scalable_chat/chat/rooms.ex) |
| UI | One LiveView | [`lib/scalable_chat_web/live/chat_live.ex`](lib/scalable_chat_web/live/chat_live.ex) |

### Topics

| Topic | Carries | Persisted? |
| --- | --- | --- |
| `chat:room:<room_id>` | messages, typing events | messages yes, typing no |
| `chat:history` | every message, for each node's cache | — |
| `chat:presence` | Presence joins and leaves | no |

Typing indicators are broadcast on the room topic but deliberately *not* on the
history topic, which is what keeps transient signals out of the message log.

### There is no room process

A common first instinct is one GenServer per room. It is unnecessary: PubSub
delivers without a coordinator, so rooms cost nothing and scale to as many as you
like. You would only add a room process if you needed **serialized ordering**,
**server-side room state**, or **per-room rate limiting** — and at that point you
would also need a cluster-wide registry (`:global`, `Horde`, or `Registry` +
`libring`) to keep exactly one of them alive, plus a plan for what happens to it
during a netsplit. Skipping all that is a real simplification, not a shortcut.

## Deliberate trade-offs

**History is a per-node cache, not persistence.** Each node keeps the last 50
messages per room in ETS, populated by subscribing to `chat:history`. Since every
node sees every message, the caches converge — a replicated read model fed by the
same broadcast that drives the UI. It is honest about its limits:

- a node that joins the cluster **late has no backlog** (verified: a restarted
  node sees only messages sent after it came up), and
- restarting the whole cluster **loses everything**.

That keeps the project runnable with zero external dependencies. Swapping in a
real store is a two-place change — `list/1` and the write in `handle_info/2` in
`history.ex` — and that is exactly where Postgres, Cassandra or Redis streams
would go.

**Presence is eventually consistent.** `Phoenix.Tracker` gossips deltas
periodically rather than synchronously, so a new session appears on other nodes
after a short delay (well under two seconds here). This is a property of the CRDT
design, not a bug, and it is why the tests poll rather than assert immediately.
Do not build anything that needs presence to be instantly authoritative.

**Identity is a username in a cookie.** No passwords, no user table — this
project is about distribution, not authentication. `mix phx.gen.auth` would
replace [`user_auth.ex`](lib/scalable_chat_web/user_auth.ex) without touching the
chat layer. Usernames are restricted to `[a-z0-9_]{1,20}` so that `-` stays safe
as the DM id separator and room ids stay URL-clean.

**Distributed Erlang assumes a trusted network.** The shared cookie is the only
credential, and traffic is unencrypted. For production across untrusted networks
you need TLS distribution, or the Redis PubSub adapter instead of clustering.

## Going to production

Only the cluster formation strategy needs to change; nothing in the chat code
does.

```elixir
# config/runtime.exs — swap the strategy, keep everything else
strategy: Cluster.Strategy.Kubernetes.DNS   # headless service, one pod per node
strategy: Cluster.Strategy.DNSPoll          # Fly.io, Render, ECS
strategy: Cluster.Strategy.Gossip           # UDP multicast, zero config
```

Other things you would want, in rough priority order:

1. **Persist messages.** Replace the ETS cache (see above). Write on publish,
   read on mount.
2. **Bound the fan-out.** PG2 broadcasts to every node that has a subscriber. That
   is ideal up to a few dozen nodes; beyond that look at
   `Phoenix.PubSub.Redis` or sharding topics so not every node sees every message.
3. **Rate limit publishes.** Currently anyone can broadcast as fast as they can
   submit. Typing events are already throttled server-side to one per second.
4. **TLS for distribution**, or drop distributed Erlang for the Redis adapter.
5. **Authentication and authorization** beyond the cookie.

## Tests

```bash
mix test        # 45 tests
mix precommit   # strict compile + format + test
```

Covers PubSub delivery and isolation, body validation, the history cap, DM id
stability and authorization, and — at the LiveView level — that two independent
sessions of the same user both receive one broadcast.

The suite runs on a single node on purpose: a subscriber's code path is identical
local or remote, so the contract is what matters. Genuine multi-node behaviour
was verified against a live 3-node cluster: cross-node message and typing
delivery, history convergence on all three nodes, one user's two sessions
appearing on two different nodes as seen from a *third* node, node failure
removing a peer while survivors kept chatting, and a restarted node rejoining.

## Notes on this environment

OTP 27.2 rejects Let's Encrypt's newer cross-signed `ISRG Root YR` chain with
`key_usage_mismatch`, which breaks Mix's HTTPS downloads (Rebar, the Tailwind and
esbuild binaries, precompiled NIFs) even though `curl` works fine. If you hit it
on a clean machine, fetch the artifact with `curl` and place it where Mix expects
it — for Rebar, `mix local.rebar rebar3 <path>`; for Tailwind/esbuild, drop the
binary in `_build/`. Upgrading OTP is the real fix.
