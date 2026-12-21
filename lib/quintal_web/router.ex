defmodule QuintalWeb.Router do
  use QuintalWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug QuintalWeb.TemaPlug
    plug :fetch_live_flash
    plug :put_root_layout, html: {QuintalWeb.Layouts, :root}
    plug :protect_from_forgery

    # plug :put_secure_browser_headers, %{
    #   "content-security-policy" =>
    #     "default-src 'self'; img-src 'self' https: blob:; media-src 'self' https:; frame-src https://www.youtube-nocookie.com https://embed.music.apple.com https://open.spotify.com; style-src 'self' 'unsafe-inline'; connect-src 'self' ws: wss:"
    # }
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  pipeline :portaria do
    plug QuintalWeb.PortariaPlug
  end

  scope "/", QuintalWeb do
    pipe_through :browser

    get "/lexicons", LexiconsController, :index
    get "/lexicons/:nsid", LexiconsController, :show

    live_session :quintal, on_mount: [{QuintalWeb.SessaoHook, :unificado}] do
      live "/", LandingLive
      live "/cadastro", CadastroLive
      live "/convite", ConviteLive
      live "/faq", FaqLive
      live "/conduta", CondutaLive
      live "/passear", PassearLive
      live "/canto/:handle/prosa/:rkey", ProsaLive
      live "/canto/:handle", CantoLive

      scope "/" do
        pipe_through :portaria

        live "/inicio", HomeLive
        live "/boas-vindas", BoasVindasLive
        live "/prosear", EscreverLive, :prosear
        live "/recadar", EscreverLive, :recado
        live "/visitas", VisitasLive
        live "/conta", ContaLive
        get "/conta/exportar", ContaController, :exportar
      end
    end

    get "/oauth/login", OAuthController, :login
    post "/oauth/logout", OAuthController, :logout
    get "/oauth/callback", OAuthController, :callback
    post "/convite", ConviteController, :create
  end

  scope "/", QuintalWeb do
    pipe_through :api

    get "/oauth/client-metadata.json", OAuthController, :client_metadata
  end
end
