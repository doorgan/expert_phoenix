defmodule ExpertPhoenixTest do
  use ExUnit.Case, async: true

  alias ExpertExtensions.Test.Request

  @routes [:get, :post, :match, :forward, :resources, :live]

  describe "metadata" do
    test "describes functions and macros that Phoenix defines" do
      for %{mfa: {module, name, arity}} <- document().contexts do
        Code.ensure_loaded!(module)

        assert function_exported?(module, name, arity) or macro_exported?(module, name, arity),
               "#{inspect(module)}.#{name}/#{arity} does not exist"
      end
    end

    test "refers to docs that Phoenix has" do
      docs =
        for {_name, scope} <- document().scopes,
            %{doc: {_module, _kind, _name, _arity} = doc} <- scope.entries,
            uniq: true,
            do: doc

      documented =
        for module <- docs |> Enum.map(&elem(&1, 0)) |> Enum.uniq(),
            {:docs_v1, _, _, _, _, _, entries} = Code.fetch_docs(module),
            {{kind, name, arity}, _, _, %{"en" => _doc}, _} <- entries,
            do: {module, kind, name, arity}

      assert docs -- documented == []
    end
  end

  describe "controllers" do
    test "complete the controllers under the alias of the scopes around the route" do
      source = """
      scope "/", ExpertPhoenix.Test do
        scope "/admin", Web.Admin do
          get "/", Use|, :index
        end
      end
      """

      assert [%{label: "UserController", detail: detail}] = complete(source, :controllers)
      assert detail =~ "ExpertPhoenix.Test.Web.Admin.UserController"
    end

    test "complete the controllers under the namespace of the router outside of a scope" do
      source = ~s(get "/", PageCon|, :index)

      assert ["ExpertPhoenix.Test.Web.PageController"] =
               source |> complete(:controllers, module: "ExpertPhoenix.Router") |> labels()

      assert [] = complete(source, :controllers, module: "Elsewhere.Router")
    end

    test "complete the controllers with their full names outside of a scope" do
      assert [admin, page] = complete(~s(resources "/", ExpertPhoenix.Test.Web.|), :controllers)
      assert admin.label == "ExpertPhoenix.Test.Web.Admin.UserController"
      assert page.label == "ExpertPhoenix.Test.Web.PageController"

      assert page.range == %{start: %{line: 1, character: 16}, end: %{line: 1, character: 39}}
    end

    test "use the alias option of a scope, with or without a path, and drop outer aliases with alias: false" do
      source = """
      scope "/", alias: ExpertPhoenix.Test.Web do
        resources "/pages", Pa|
      end
      """

      assert ["PageController"] = source |> complete(:controllers) |> labels()

      source = """
      scope "/", ExpertPhoenix.Test.Web do
        scope "/other", alias: false do
          get "/", ExpertPhoenix.Test.Web.Pa|, :index
        end
      end
      """

      assert ["ExpertPhoenix.Test.Web.PageController"] =
               source |> complete(:controllers) |> labels()

      source = """
      scope alias: ExpertPhoenix.Test.Web do
        get "/", Pa|, :index
      end
      """

      assert ["PageController"] = source |> complete(:controllers) |> labels()
    end
  end

  describe "paths" do
    test "complete the paths of the routes over the typed segment" do
      assert [page, comments] = complete_path(~S[~p"/pa|"])

      assert %{label: "/pages/:id", detail: "GET ExpertPhoenix.Test.Web.PageController"} = page
      assert page.filter_text == "pages/:id"
      assert page.snippet == ~S"pages/#{${1:id}}"
      assert page.range == %{start: %{line: 1, character: 5}, end: %{line: 1, character: 7}}

      assert comments.snippet == ~S"pages/#{${1:id}}/comments/#{${2:comment_id}}"
    end

    test "complete the segments after an interpolation" do
      assert [%{label: "/pages/:id/comments/:comment_id"} = item] =
               complete_path(~S[~p"/pages/#{Map.get(%{id: 1}, :id)}/|"])

      assert item.snippet == ~S"comments/#{${1:comment_id}}"
    end

    test "interpolate the segments of a glob" do
      assert [%{label: "/files/*path", snippet: ~S"files/#{${1:path}}"}] =
               complete_path(~S[~p"/fi|"])
    end

    test "name the LiveView and every verb of a path" do
      assert [%{detail: "GET ExpertPhoenix.Test.Web.DashboardLive"}] =
               complete_path(~S[~p"/dash|"])

      assert [%{label: "/plain/users/:id", detail: detail} | _] =
               complete_path(~S[~p"/plain/users/|"])

      assert detail == "GET, PATCH, PUT, DELETE ExpertPhoenix.Test.Web.Admin.UserController"
    end

    test "resolve to the action of the first route that matches, in the range of the sigil" do
      assert %{entity: entity, range: range} =
               resolve_path(~S[link(~p"/pa|ges/#{page}?#{query}")])

      assert entity == %{
               kind: :function,
               module: ExpertPhoenix.Test.Web.PageController,
               name: :show,
               arity: 2
             }

      assert range == %{start: %{line: 1, character: 6}, end: %{line: 1, character: 33}}

      assert %{entity: %{name: :index}} = resolve_path(~S[~p"/sites/n|ew"])
      assert %{entity: %{name: :show}} = resolve_path(~S[~p"/files/a/b|"])
      assert %{entity: %{name: :show}} = resolve_path(~S[~p"/people/by-#{name}|"])
    end

    test "resolve to the GET route when the path has other verbs" do
      assert %{entity: %{name: :show}} = resolve_path(~S[~p"/sites/|1"])
    end

    test "resolve to a LiveView" do
      assert %{entity: %{kind: :module, module: ExpertPhoenix.Test.Web.DashboardLive}} =
               resolve_path(~S[~p"/dash|board"])
    end

    test "hover shows the routes of the path" do
      assert %{contents: contents, range: %{start: %{character: 1}}} =
               ~S[~p"/sites/|1#top"] |> path_request() |> ExpertPhoenix.hover()

      assert contents == """
             ```
             POST /sites/:id ExpertPhoenix.Test.Web.PageController.index/2
             GET /sites/:id ExpertPhoenix.Test.Web.PageController.show/2
             ```\
             """
    end

    test "have no hover or entity when no route matches" do
      for source <- [~S[~p"/no|thing"], ~S[~p"/#{page}/|new"]] do
        assert ExpertPhoenix.hover(path_request(source)) == nil
        assert resolve_path(source) == nil
      end
    end

    test "do not complete a static segment with an interpolation, or a query" do
      assert [] = complete_path(~S[~p"/#{page}/|"])
      assert [] = complete_path(~S[~p"/pages?|"])
    end
  end

  describe "actions" do
    test "complete the actions of the controller of the route over the typed atom" do
      source = """
      scope "/", ExpertPhoenix.Test.Web do
        get "/", PageController, :sh|
      end
      """

      assert [%{label: ":show", range: range}] = complete(source, :actions)
      assert range == %{start: %{line: 2, character: 28}, end: %{line: 2, character: 31}}
    end

    test "complete every action after the comma" do
      source = """
      scope "/", ExpertPhoenix.Test.Web do
        get "/", PageController, |
      end
      """

      assert [":index", ":show"] = source |> complete(:actions) |> labels()
    end

    test "counts each codepoint as one column" do
      prefix = ~s(get "/é😀", ExpertPhoenix.Test.Web.PageController, :sh)
      cursor = String.length(prefix) + 1

      assert [%{range: range}] = complete(prefix <> "|", :actions)

      assert range == %{
               start: %{line: 1, character: cursor - 3},
               end: %{line: 1, character: cursor}
             }
    end
  end

  describe "plugs and LiveViews" do
    test "complete the module plugs of forward/2" do
      source = """
      scope "/", ExpertPhoenix.Test.Web do
        forward "/health", Hea|
      end
      """

      assert ["HealthPlug"] = source |> complete(:plugs) |> labels()
    end

    test "complete the LiveViews of live/2" do
      source = """
      scope "/", ExpertPhoenix.Test.Web do
        live "/dashboard", Dash|
      end
      """

      assert ["DashboardLive"] = source |> complete(:live_views) |> labels()
    end

    test "leave LiveComponents out of live/2" do
      source = """
      scope "/", ExpertPhoenix.Test.Web do
        live "/dashboard", DashboardC|
      end
      """

      assert [] = source |> complete(:live_views) |> labels()
    end
  end

  describe "resolve" do
    test "resolves a controller under the aliases of the scopes around the route" do
      source = """
      scope "/", ExpertPhoenix.Test do
        scope "/admin", Web.Admin do
          get "/", UserCon|troller, :index
        end
      end
      """

      assert %{
               entity: %{kind: :module, module: ExpertPhoenix.Test.Web.Admin.UserController},
               range: %{start: %{line: 3, character: 14}, end: %{line: 3, character: 28}}
             } = resolve(source, :controllers)
    end

    test "uses the aliases of the enclosing scopes only, not of sibling scopes" do
      source = """
      scope "/", ExpertPhoenix.Test do
        scope "/admin", Web.Admin do
          get "/", UserController, :index
        end

        scope "/web", Web do
          get "/", Page|Controller, :index
        end
      end
      """

      assert %{entity: %{module: ExpertPhoenix.Test.Web.PageController}} =
               resolve(source, :controllers)
    end

    test "resolves the segments of an alias up to the end of the segment at the cursor" do
      source = """
      scope "/", ExpertPhoenix.Test do
        get "/", Web.Admin.User|Controller, :index
      end
      """

      assert %{entity: %{module: ExpertPhoenix.Test.Web.Admin.UserController}, range: range} =
               resolve(source, :controllers)

      assert range == %{start: %{line: 2, character: 12}, end: %{line: 2, character: 36}}
    end

    test "resolves an action to the function of the controller of the route" do
      source = """
      scope "/", ExpertPhoenix.Test.Web do
        get "/", PageController, :sh|ow
      end
      """

      assert %{
               entity: %{
                 kind: :function,
                 module: ExpertPhoenix.Test.Web.PageController,
                 name: :show,
                 arity: 2
               }
             } == resolve(source, :actions)
    end

    test "resolves a LiveView" do
      source = """
      scope "/", ExpertPhoenix.Test.Web do
        live "/dashboard", Dashboard|Live
      end
      """

      assert %{entity: %{module: ExpertPhoenix.Test.Web.DashboardLive}} =
               resolve(source, :live_views)
    end

    test "returns nil for an alias that the source cannot expand" do
      assert nil == resolve(~s(get "/", __MODULE__.Page|Controller, :index), :controllers)

      source = """
      scope "/", __MODULE__.Web do
        get "/", Page|Controller, :index
      end
      """

      assert nil == resolve(source, :controllers)
    end

    test "returns nil for a module that does not exist" do
      assert nil == resolve(~s(get "/", Missin|gController, :index), :controllers)
    end

    test "does not create atoms for unknown modules" do
      suffix = System.unique_integer([:positive])
      name = "Missing#{suffix}Controller"
      atom_name = "Elixir." <> name

      refute existing_atom?(atom_name)
      assert nil == resolve(~s(get "/", #{name}|, :index), :controllers)
      refute existing_atom?(atom_name)
    end
  end

  describe "references" do
    test "lists the routes to a controller, under the alias of their scopes" do
      assert references(%{kind: :module, module: ExpertPhoenix.Test.Web.PageController}) == [
               {~s(get "/", PageController, :index), "PageController"},
               {~s(get "/pages/:id", PageController, :show), "PageController"},
               {~s(get "/", ExpertPhoenix.Test.Web.PageController, :index),
                "ExpertPhoenix.Test.Web.PageController"},
               {~s(get "/pages", ExpertPhoenix.Test.Web.PageController, :index),
                "ExpertPhoenix.Test.Web.PageController"}
             ]
    end

    test "lists the routes in nested scopes and resources" do
      assert references(%{kind: :module, module: ExpertPhoenix.Test.Web.Admin.UserController}) ==
               [
                 {~s(get "/users", UserController, :index), "UserController"},
                 {~s(resources "/users", ExpertPhoenix.Test.Web.Admin.UserController do),
                  "ExpertPhoenix.Test.Web.Admin.UserController"}
               ]
    end

    test "lists the verb routes to an action" do
      entity = %{kind: :function, module: ExpertPhoenix.Test.Web.PageController, arity: 2}

      assert [
               {~s(get "/", PageController, :index), ":index"},
               {~s(get "/", ExpertPhoenix.Test.Web.PageController, :index), ":index"},
               {~s(get "/pages", ExpertPhoenix.Test.Web.PageController, :index), ":index"}
             ] = references(Map.put(entity, :name, :index))

      assert [{~s(get "/pages/:id", PageController, :show), ":show"}] =
               references(Map.put(entity, :name, :show))

      assert [] = references(%{entity | arity: 3} |> Map.put(:name, :index))
    end

    test "lists the routes to LiveViews and to plugs through aliases" do
      assert [{~s(live "/dashboard", DashboardLive), "DashboardLive"}] =
               references(%{kind: :module, module: ExpertPhoenix.Test.Web.DashboardLive})

      assert [{~s(forward "/health", Health), "Health"}] =
               references(%{kind: :module, module: ExpertPhoenix.Test.Web.HealthPlug})
    end

    @tag :tmp_dir
    test "counts each codepoint of a route as one column", %{tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "router.ex")
      line = ~s(  get "/café", PageController, :index)
      File.write!(path, "scope \"/\", ExpertPhoenix.Test.Web do\n#{line}\nend\n")
      calls = [%{position: %{line: 2, character: 3}, target: {Phoenix.Router, :get, 3}}]
      entity = %{kind: :module, module: ExpertPhoenix.Test.Web.PageController}

      assert [%{range: range}] =
               ExpertPhoenix.references(%{entity: entity, files: [%{path: path, calls: calls}]})

      length = range.end.character - range.start.character
      assert String.slice(line, range.start.character - 1, length) == "PageController"
    end

    test "lists the paths of an action in the code and templates of the files" do
      show = %{
        kind: :function,
        module: ExpertPhoenix.Test.Web.PageController,
        name: :show,
        arity: 2
      }

      assert path_references(show, ~S"""
             def path(site), do: |~p"/sites/#{site}?#{%{tab: "é"}}"|
             def new, do: |~p"/sites/new"|
             """) == [~S(~p"/sites/#{site}?#{%{tab: "é"}}")]

      assert path_references(show, ~S"""
             |~H'''
             é <a href={~p"/sites/#{@site["id"]}"}>Site</a>
             <%!-- <a href={~p"/sites/1"}>Site</a> --%>
             <a href={~p[/files/a/b]}>File</a>
             '''|
             """) == [~S(~p"/sites/#{@site["id"]}"), "~p[/files/a/b]"]

      template = ~S(<a href="/sites/1"></a><a href={~p"/sites/1"}></a>)
      assert path_references(show, template, "phoenix-heex") == [~S(~p"/sites/1")]
    end

    test "lists the paths of a LiveView" do
      live_view = %{kind: :module, module: ExpertPhoenix.Test.Web.DashboardLive}
      assert path_references(live_view, ~S(|~p"/dashboard"|)) == [~S(~p"/dashboard")]
      assert path_references(live_view, ~S(|~p"/live"|)) == [~S(~p"/live")]
    end

    test "lists a path with several verbs for its GET action only" do
      index = %{
        kind: :function,
        module: ExpertPhoenix.Test.Web.PageController,
        name: :index,
        arity: 2
      }

      assert path_references(index, ~S(|~p"/sites/1"|)) == []
      assert path_references(index, ~S(|~p"/sites/new"|)) == [~S(~p"/sites/new")]
    end

    test "reads only the calls of the request" do
      entity = %{kind: :module, module: ExpertPhoenix.Test.Web.PageController}
      [first | _calls] = calls()

      assert [{~s(get "/", PageController, :index), "PageController"}] =
               references(entity, [first])
    end
  end

  @router Path.expand("support/router.ex", __DIR__)

  defp references(entity, calls \\ calls()) do
    lines = @router |> File.read!() |> String.split("\n")

    for %{path: @router, range: range} <-
          ExpertPhoenix.references(%{entity: entity, files: [%{path: @router, calls: calls}]}) do
      line = Enum.at(lines, range.start.line - 1)
      length = range.end.character - range.start.character
      {String.trim(line), String.slice(line, range.start.character - 1, length)}
    end
  end

  # The sigils of the source are between `|`.
  defp path_references(entity, source, language_id \\ "elixir") do
    parts = String.split(source, "|")
    source = Enum.join(parts)

    {sigils, _before} =
      parts
      |> Enum.with_index()
      |> Enum.flat_map_reduce("", fn {part, index}, before ->
        sigil = %{range: %{start: position(before), end: position(before <> part)}}
        {if(rem(index, 2) == 1, do: [sigil], else: []), before <> part}
      end)

    file = %{path: "source", language_id: language_id, source: source, sigils: sigils}

    for %{path: "source", range: range} <-
          ExpertPhoenix.references(%{entity: entity, files: [file]}) do
      length = range.end.character - range.start.character

      source
      |> String.split("\n")
      |> Enum.at(range.start.line - 1)
      |> String.slice(range.start.character - 1, length)
    end
  end

  defp position(before) do
    lines = String.split(before, "\n")
    %{line: length(lines), character: String.length(List.last(lines)) + 1}
  end

  defp calls do
    {_ast, calls} =
      @router
      |> File.read!()
      |> Code.string_to_quoted!(columns: true)
      |> Macro.prewalk([], fn
        {route, meta, arguments} = node, calls when route in @routes ->
          router = if route == :live, do: Phoenix.LiveView.Router, else: Phoenix.Router
          target = {router, route, length(arguments)}

          {node,
           [%{position: %{line: meta[:line], character: meta[:column]}, target: target} | calls]}

        node, calls ->
          {node, calls}
      end)

    Enum.sort(calls)
  end

  defp complete(source, scope, opts \\ []),
    do: source |> request(scope, opts) |> ExpertPhoenix.complete()

  defp resolve(source, scope), do: source |> request(scope, []) |> ExpertPhoenix.resolve()

  defp request(source, scope, opts) do
    route =
      source
      |> Request.build()
      |> Map.fetch!(:ancestors)
      |> Enum.find_value(fn
        {route, _meta, _arguments} when route in @routes -> route
        _ancestor -> nil
      end)

    router = if route == :live, do: Phoenix.LiveView.Router, else: Phoenix.Router
    request = Request.build(source, [call: {router, route}, scope: scope] ++ opts)

    # Expert only calls the handlers in calls that match a context.
    assert Enum.any?(
             document().contexts,
             &(&1[:mfa] == request.call.target and &1.scope == scope)
           )

    request
  end

  defp complete_path(source) do
    assert %{items: items, mode: :override} = source |> path_request() |> ExpertPhoenix.complete()
    items
  end

  defp resolve_path(source), do: source |> path_request() |> ExpertPhoenix.resolve()

  defp path_request(source), do: Request.build(source, scope: :paths, sigil: "p")

  defp document, do: ExpertPhoenix.Metadata.document()

  defp labels(items), do: Enum.map(items, & &1.label)

  defp existing_atom?(name) do
    String.to_existing_atom(name)
    true
  rescue
    ArgumentError -> false
  end
end
