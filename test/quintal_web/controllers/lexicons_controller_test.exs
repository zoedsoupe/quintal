defmodule QuintalWeb.LexiconsControllerTest do
  use QuintalWeb.ConnCase, async: false

  test "GET /lexicons lista todos os lexicons" do
    html =
      :get
      |> build_conn("http://quintal.blog.br/lexicons")
      |> get("/lexicons")
      |> html_response(200)

    assert html =~ "os lexicons do quintal"
    assert html =~ "place.quintal.feed.prosa"
    assert html =~ "place.quintal.richtext.facet"
    assert html =~ "place.quintal.canto.config"
    assert html =~ "br.blog.quintal.feed.prosa"
    assert html =~ "br.blog.quintal.richtext.facet"
    assert html =~ "br.blog.quintal.canto.config"
    assert html =~ "json cru"
  end

  test "GET /lexicons/:nsid mostra um lexicon" do
    html =
      :get
      |> build_conn("http://quintal.blog.br/lexicons/place.quintal.feed.prosa")
      |> get("/lexicons/place.quintal.feed.prosa")
      |> html_response(200)

    assert html =~ "place.quintal.feed.prosa"
    assert html =~ "chave tid"
    assert html =~ "replyRef"
    assert html =~ "todos os lexicons"
    assert html =~ "<h1><code>place.quintal.feed.prosa</code></h1>"
    refute html =~ "página própria"
  end

  test "GET /lexicons/:nsid mostra o lexicon atual" do
    html =
      :get
      |> build_conn("http://quintal.blog.br/lexicons/br.blog.quintal.feed.prosa")
      |> get("/lexicons/br.blog.quintal.feed.prosa")
      |> html_response(200)

    assert html =~ "<h1><code>br.blog.quintal.feed.prosa</code></h1>"
    assert html =~ "br.blog.quintal.richtext.facet"
    assert html =~ "todos os lexicons"
  end

  test "GET /lexicons/:nsid.json serve o json cru atual e o legado" do
    for nsid <- ["br.blog.quintal.feed.prosa", "place.quintal.feed.prosa"] do
      body =
        :get
        |> build_conn("http://quintal.blog.br/lexicons/#{nsid}.json")
        |> get("/lexicons/#{nsid}.json")
        |> response(200)

      assert JSON.decode!(body)["id"] == nsid
    end
  end

  test "GET /lexicons/:nsid desconhecido responde 404" do
    conn =
      :get
      |> build_conn("http://quintal.blog.br/lexicons/place.quintal.nao.existe")
      |> get("/lexicons/place.quintal.nao.existe")

    html = html_response(conn, 404)
    assert html =~ "<h1>o axô procurou"
    assert length(Regex.scan(~r/<html\b/, html)) == 1
    assert length(Regex.scan(~r|/assets/app\.css|, html)) == 1
  end
end
