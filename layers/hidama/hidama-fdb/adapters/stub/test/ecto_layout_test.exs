defmodule HidamaStub.EctoLayoutTest do
  # The adapter's layout (docs/design/ecto-adapter-layout.md) read back from the store itself: nil
  # is no row in the nullable column's own relation, never a value in the row.
  use ExUnit.Case, async: false

  import Ecto.Changeset, only: [change: 2]
  import Ecto.Query, only: [where: 3]

  alias Hidama.{Connection, Wire}

  @moduletag :tmp_dir
  @space 1

  defmodule Repo do
    use Ecto.Repo, otp_app: :hidama_stub, adapter: Hidama.EctoAdapter
  end

  defmodule CreatePosts do
    use Ecto.Migration

    def change do
      create table(:posts) do
        add :title, :string
        add :visits, :integer, null: false
      end
    end
  end

  defmodule Post do
    use Ecto.Schema

    schema "posts" do
      field :title, :string
      field :visits, :integer
    end
  end

  setup %{tmp_dir: directory} do
    {:ok, stub} = HidamaStub.start(data_directory: Path.join(directory, "data"))
    Application.put_env(:hidama_stub, Repo, port: stub.port, cacertfile: stub.cacertfile, space: @space, log: false)
    {:ok, repo} = Repo.start_link()
    :ok = Ecto.Migrator.up(Repo, 1, CreatePosts, log: false)

    on_exit(fn ->
      HidamaStub.stop(stub)
      File.rm_rf(directory)
    end)

    %{repo: repo}
  end

  test "a nil column is no row in its relation; a value is one row; the base row holds the rest" do
    post = Repo.insert!(%Post{title: nil, visits: 3})
    assert rows("posts/title") == []
    assert rows("posts") == [{[post.id], [3]}]
    assert Repo.get!(Post, post.id).title == nil

    titled = Repo.update!(change(post, title: "hello"))
    assert rows("posts/title") == [{[post.id], ["hello"]}]
    assert Repo.get!(Post, post.id).title == "hello"
    assert [%Post{title: "hello"}] = Repo.all(Post |> where([p], p.title == "hello"))

    untitled = Repo.update!(change(titled, title: nil))
    assert rows("posts/title") == []
    assert [%Post{id: id}] = Repo.all(Post |> where([p], is_nil(p.title)))
    assert id == post.id

    Repo.delete!(untitled)
    assert rows("posts") == []
    assert rows("posts/title") == []
  end

  # Every row of the relation catalogued as `name` (one key, one value column), read with the wire
  # API rather than the adapter.
  defp rows(name) do
    [[[0, relation]]] =
      answers(Wire.query(@space, 4, Wire.relation(0, [Wire.variable(0), Wire.variable(1)], [Wire.atom(name), Wire.variable(2), Wire.variable(3)]), [Wire.variable(0)]))

    Wire.query(@space, 2, Wire.relation(relation, [Wire.variable(0)], [Wire.variable(1)]), [Wire.variable(0), Wire.variable(1)])
    |> answers()
    |> Enum.map(fn [[0, key], [0, value]] -> {[key], [value]} end)
  end

  defp answers(request) do
    {:ok, frames} = Connection.request(Module.concat(Repo, Hidama.Connection), request)
    Enum.flat_map(frames, fn
      ["answers", rows] -> rows
      _terminal -> []
    end)
  end
end
