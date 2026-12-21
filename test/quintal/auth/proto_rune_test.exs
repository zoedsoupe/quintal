defmodule Quintal.Auth.ProtoRuneTest do
  use QuintalWeb.ConnCase, async: false

  import Mox
  import Phoenix.LiveViewTest

  alias ProtoRune.Atproto.OAuth.Client
  alias ProtoRune.Atproto.OAuth.Session
  alias ProtoRune.Security.Crypto
  alias Quintal.Auth.Mock
  alias Quintal.Auth.ProtoRune, as: Auth
  alias Quintal.Auth.SessionRegistry
  alias Quintal.Auth.SessionSupervisor
  alias Quintal.Auth.TokenStore
  alias Quintal.HTTPMock

  setup :verify_on_exit!

  @legacy_repo_scopes [
    "repo:place.quintal.feed.prosa",
    "repo:place.quintal.graph.follow",
    "repo:place.quintal.canto.recado",
    "repo:place.quintal.canto.depoimento",
    "repo:place.quintal.canto.blogroll",
    "repo:place.quintal.canto.config"
  ]

  @current_repo_scopes Auth.current_repo_scopes()

  @legacy_scope Enum.join(["atproto" | @legacy_repo_scopes] ++ ["blob:image/png"], " ")

  @complete_scope Enum.join(["atproto" | @current_repo_scopes] ++ @legacy_repo_scopes, " ")

  test "the requested scope carries legacy and current collections plus atproto/blob" do
    config = Application.fetch_env!(:quintal, Auth)
    granted = config |> Keyword.fetch!(:scope) |> String.split()

    assert "atproto" in granted
    assert Enum.all?(@legacy_repo_scopes, &(&1 in granted))
    assert Enum.all?(@current_repo_scopes, &(&1 in granted))

    for blob <- ~w(image/jpeg image/png image/webp audio/mpeg audio/mp4 audio/ogg audio/webm audio/wav) do
      assert "blob:#{blob}" in granted
    end
  end

  test "a restored legacy-only session requires reauthorization and keeps its tokens" do
    did = did()
    store_session(did, @legacy_scope)

    assert {:error, :reauthorization_required} = Auth.current_session(did)
    assert manager_pids(did) == []
    assert {:ok, _blob} = TokenStore.fetch(did, [])
  end

  test "a restored session missing any current repo scope requires reauthorization" do
    for missing <- @current_repo_scopes do
      did = did()
      scope = Enum.join(@current_repo_scopes -- [missing], " ")
      store_session(did, scope)

      assert {:error, :reauthorization_required} = Auth.current_session(did)
      assert manager_pids(did) == []
      assert {:ok, _blob} = TokenStore.fetch(did, [])
    end
  end

  test "a complete current session restores and starts its manager" do
    did = did()
    store_session(did, @complete_scope)

    assert {:ok, %Session{} = session} = Auth.current_session(did)
    assert session.did == did
    assert session.scope == @complete_scope

    assert [{pid, _value}] = manager_pids(did)
    assert Process.alive?(pid)
    on_exit(fn -> stop_manager(pid) end)
  end

  test "a running outdated manager returns reauthorization without being stopped" do
    did = did()
    session = store_session(did, @legacy_scope)
    {:ok, pid} = start_manager(session)
    on_exit(fn -> stop_manager(pid) end)

    assert {:error, :reauthorization_required} = Auth.current_session(did)
    assert Process.alive?(pid)
    assert {:ok, _blob} = TokenStore.fetch(did, [])
  end

  test "a fresh complete authorization replaces an outdated running manager" do
    did = did()
    old_session = store_session(did, @legacy_scope)
    {:ok, old_pid} = start_manager(old_session)
    on_exit(fn -> stop_manager(old_pid) end)

    {:ok, client} =
      Client.new(
        client_id: "http://localhost/oauth/client-metadata.json",
        redirect_uri: "http://localhost/oauth/callback",
        scope: @complete_scope
      )

    pending = %{
      did: did,
      handle: "alice.bsky.social",
      service_url: "https://pds.example",
      issuer: "https://auth.example",
      state: "state-abc",
      code_verifier: "verifier",
      dpop_key: client.dpop_key,
      dpop_jwk: client.dpop_jwk,
      dpop_nonce: nil,
      token_endpoint: "https://auth.example/token"
    }

    expect(HTTPMock, :request, fn :post, url, _opts ->
      assert url == "https://auth.example/token"

      {:ok,
       %{
         status: 200,
         headers: [],
         body: %{
           "access_token" => "new-access-token",
           "refresh_token" => "new-refresh-token",
           "token_type" => "DPoP",
           "scope" => @complete_scope,
           "sub" => did,
           "expires_in" => 3600
         }
       }}
    end)

    assert {:ok, ^did} =
             Auth.open_session(%{client: client, pending: pending}, %{
               "code" => "abc",
               "state" => "state-abc"
             })

    refute Process.alive?(old_pid)

    assert {:ok, %Session{} = session} = Auth.current_session(did)
    assert session.scope == @complete_scope
    assert session.access_token == "new-access-token"

    assert [{new_pid, _value}] = manager_pids(did)
    assert new_pid != old_pid
    on_exit(fn -> stop_manager(new_pid) end)
  end

  test "reauth required sends private pages home with a reconnect message", %{conn: conn} do
    stub(Mock, :current_session, fn "did:plc:alice" ->
      {:error, :reauthorization_required}
    end)

    conn = init_test_session(conn, %{quintal_did: "did:plc:alice"})

    assert {:error, {:redirect, %{to: "/", flash: flash}}} = live(conn, "/inicio")
    assert flash["info"] =~ "reconectada"
    assert flash["info"] =~ "permissões de escrita"
  end

  defp did, do: "did:plc:scope#{System.unique_integer([:positive])}"

  defp store_session(did, scope) do
    session = session(did, scope)
    {:ok, blob} = Crypto.encrypt(:erlang.term_to_binary(session), Quintal.Auth.key())
    :ok = TokenStore.put(did, blob, [])
    session
  end

  defp session(did, scope) do
    %Session{
      did: did,
      handle: "alice.bsky.social",
      access_token: "access-token",
      refresh_token: "refresh-token",
      token_type: "DPoP",
      scope: scope,
      expires_at: System.system_time(:second) + 3600,
      service_url: "https://pds.example",
      issuer: "https://auth.example",
      token_endpoint: "https://auth.example/token",
      dpop_key: :crypto.strong_rand_bytes(32),
      dpop_jwk: %{}
    }
  end

  defp start_manager(session) do
    opts = [
      session: session,
      store: Quintal.Auth.store(),
      key: Quintal.Auth.key(),
      registry: SessionRegistry
    ]

    spec = %{
      id: ProtoRune.SessionManager,
      start: {ProtoRune.SessionManager, :start_link, [opts]},
      restart: :temporary
    }

    DynamicSupervisor.start_child(SessionSupervisor, spec)
  end

  defp stop_manager(pid) do
    DynamicSupervisor.terminate_child(SessionSupervisor, pid)
  end

  defp manager_pids(did), do: Registry.lookup(SessionRegistry, did)
end
