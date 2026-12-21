defmodule Quintal.CollectionsTest do
  use ExUnit.Case, async: true

  alias Quintal.Collections

  test "mantém coleções legadas e atuais para a mesma entidade" do
    assert Collections.all(:prosa) == [
             "place.quintal.feed.prosa",
             "br.blog.quintal.feed.prosa"
           ]

    assert Collections.kind("place.quintal.feed.prosa") == {:ok, :prosa}
    assert Collections.kind("br.blog.quintal.feed.prosa") == {:ok, :prosa}
    assert Collections.kind("app.bsky.feed.post") == :error
  end

  test "preserva a coleção ao decompor uma AT URI" do
    assert Collections.parse_uri("at://did:plc:alice/place.quintal.feed.prosa/abc") ==
             {:ok, "did:plc:alice", "place.quintal.feed.prosa", "abc"}

    assert Collections.parse_uri("at://did:plc:alice/app.bsky.feed.post/abc") == :error
  end
end
