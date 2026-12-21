defmodule QuintalWeb.OAuthControllerTest do
  use QuintalWeb.ConnCase, async: false

  import Mox

  alias Quintal.Auth.Mock
  alias Quintal.Repo

  @legacy_collections [
    "place.quintal.feed.prosa",
    "place.quintal.canto.config",
    "place.quintal.canto.blogroll",
    "place.quintal.canto.depoimento",
    "place.quintal.canto.recado",
    "place.quintal.graph.follow"
  ]

  @current_collections [
    "br.blog.quintal.feed.prosa",
    "br.blog.quintal.canto.config",
    "br.blog.quintal.canto.blogroll",
    "br.blog.quintal.canto.depoimento",
    "br.blog.quintal.canto.recado",
    "br.blog.quintal.graph.follow"
  ]

  setup :verify_on_exit!

  describe "GET /oauth/client-metadata.json" do
    test "serves the public client metadata document", %{conn: conn} do
      conn = get(conn, "/oauth/client-metadata.json")
      body = json_response(conn, 200)

      config = Application.fetch_env!(:quintal, Quintal.Auth.ProtoRune)
      scope = body["scope"]

      assert body["client_id"] == Keyword.fetch!(config, :client_id)
      assert body["redirect_uris"] == [Keyword.fetch!(config, :redirect_uri)]
      assert scope == Keyword.fetch!(config, :scope)
      assert scope =~ "atproto"
      refute scope =~ "bsky"

      for collection <- @legacy_collections ++ @current_collections do
        assert "repo:#{collection}" in String.split(scope)
      end

      for blob <- ~w(image/jpeg image/png image/webp audio/mpeg audio/mp4 audio/ogg audio/webm audio/wav) do
        assert "blob:#{blob}" in String.split(scope)
      end

      assert body["dpop_bound_access_tokens"] == true
      assert body["token_endpoint_auth_method"] == "none"
    end
  end

  describe "GET /oauth/callback" do
    test "exchanges the code and stores only the did in the cookie", %{conn: conn} do
      pending = %{state: "abc"}

      # quem já mora no quintal entra direto, sem código
      Repo.insert!(%Quintal.Identidade{
        did: "did:plc:alice",
        handle: "alice.bsky.social",
        pds_url: "https://bsky.social",
        atualizado_em: DateTime.utc_now()
      })

      # sem sessão restaurável, o bootstrap assíncrono nem dispara
      stub(Mock, :current_session, fn _did -> {:error, :not_found} end)

      expect(Mock, :open_session, fn ^pending, %{"code" => "123", "state" => "abc"} ->
        {:ok, "did:plc:alice"}
      end)

      conn =
        conn
        |> init_test_session(%{oauth_pending: pending})
        |> get("/oauth/callback", %{"code" => "123", "state" => "abc"})

      assert redirected_to(conn) == "/"
      assert get_session(conn, :quintal_did) == "did:plc:alice"
      refute get_session(conn, :oauth_pending)
    end

    test "cara nova com convite válido entra e queima o código", %{conn: conn} do
      {:ok, convite} = Quintal.Convites.gerar("admin")

      stub(Mock, :current_session, fn _did -> {:error, :not_found} end)

      expect(Mock, :open_session, fn _pending, _params -> {:ok, "did:plc:nova"} end)

      conn =
        conn
        |> init_test_session(%{oauth_pending: %{state: "abc"}, convite: convite.codigo})
        |> get("/oauth/callback", %{"code" => "123", "state" => "abc"})

      assert redirected_to(conn) == "/boas-vindas"
      assert get_session(conn, :quintal_did) == "did:plc:nova"
      refute get_session(conn, :convite)
      assert Repo.get(Quintal.Convite, convite.codigo).usado_por == "did:plc:nova"
    end

    test "cara nova sem convite volta para a portaria", %{conn: conn} do
      expect(Mock, :open_session, fn _pending, _params -> {:ok, "did:plc:estranho"} end)
      expect(Mock, :logout, fn "did:plc:estranho" -> :ok end)

      conn =
        conn
        |> init_test_session(%{oauth_pending: %{state: "abc"}})
        |> get("/oauth/callback", %{"code" => "123", "state" => "abc"})

      assert redirected_to(conn) == "/convite"
      refute get_session(conn, :quintal_did)
    end

    test "rejects when there is no pending flow", %{conn: conn} do
      conn = get(conn, "/oauth/callback", %{"code" => "123", "state" => "abc"})

      assert conn.status == 401
      assert conn.resp_body =~ "<h1>opa, pode entrar não"
      assert length(Regex.scan(~r/<html\b/, conn.resp_body)) == 1
      assert length(Regex.scan(~r|/assets/app\.css|, conn.resp_body)) == 1
    end

    test "rejects when the exchange fails", %{conn: conn} do
      expect(Mock, :open_session, fn _pending, _params ->
        {:error, :invalid_grant}
      end)

      conn =
        conn
        |> init_test_session(%{oauth_pending: %{state: "abc"}})
        |> get("/oauth/callback", %{"code" => "bad", "state" => "abc"})

      assert conn.status == 401
      refute get_session(conn, :quintal_did)
    end
  end
end

defmodule QuintalWeb.OAuthLoginTest do
  use QuintalWeb.ConnCase, async: false

  import Mox

  alias Quintal.Auth.Mock

  setup :verify_on_exit!

  test "login redireciona para o authorization server e guarda o pending", %{conn: conn} do
    expect(Mock, :authorize_url, fn "alice.bsky.social" ->
      {:ok, "https://bsky.social/oauth/authorize?request_uri=xyz", %{state: "abc"}}
    end)

    conn = get(conn, "/oauth/login", %{"handle" => "alice.bsky.social"})

    assert redirected_to(conn) == "https://bsky.social/oauth/authorize?request_uri=xyz"
    assert get_session(conn, :oauth_pending) == %{state: "abc"}
  end

  test "login com handle ruim volta com flash", %{conn: conn} do
    expect(Mock, :authorize_url, fn _handle -> {:error, :not_found} end)

    conn = get(conn, "/oauth/login", %{"handle" => "ninguem"})

    assert redirected_to(conn) == "/"
    refute get_session(conn, :oauth_pending)
  end

  test "login com convite vigente segue para o authorization server", %{conn: conn} do
    {:ok, convite} = Quintal.Convites.gerar("admin")

    expect(Mock, :authorize_url, fn _handle ->
      {:ok, "https://bsky.social/oauth/authorize?request_uri=xyz", %{state: "abc"}}
    end)

    conn =
      conn
      |> init_test_session(%{convite: convite.codigo})
      |> get("/oauth/login", %{"handle" => "nova.bsky.social"})

    assert redirected_to(conn) == "https://bsky.social/oauth/authorize?request_uri=xyz"
    assert get_session(conn, :convite) == convite.codigo
  end

  test "login com convite queimado no meio do caminho falha antes do oauth", %{conn: conn} do
    {:ok, convite} = Quintal.Convites.gerar("admin")
    :ok = Quintal.Convites.usar(convite.codigo, "did:plc:espertinha")

    conn =
      conn
      |> init_test_session(%{convite: convite.codigo})
      |> get("/oauth/login", %{"handle" => "nova.bsky.social"})

    assert redirected_to(conn) == "/convite"
    assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "já foi usado ou não existe"
    refute get_session(conn, :convite)
    refute get_session(conn, :oauth_pending)
  end

  test "logout revoga e limpa a sessão", %{conn: conn} do
    expect(Mock, :logout, fn "did:plc:alice" -> :ok end)

    conn =
      conn
      |> init_test_session(%{quintal_did: "did:plc:alice"})
      |> post("/oauth/logout")

    assert redirected_to(conn) == "/"
    refute get_session(conn, :quintal_did)
  end
end
