defmodule ExpertPhoenix do
  @moduledoc "Provides code intelligence for Phoenix routes."

  Module.register_attribute(__MODULE__, :elixir_semantic_metadata,
    accumulate: true,
    persist: true
  )

  @elixir_semantic_metadata {:elixir_semantic_metadata_v1, ExpertPhoenix.Metadata.document()}

  @route_arguments (for %{mfa: mfa, argument: index, scope: scope} <-
                          ExpertPhoenix.Metadata.document().contexts,
                        scope in [:controllers, :plugs, :live_views, :actions],
                        reduce: %{} do
                      routes ->
                        key = if scope == :actions, do: :action, else: :module

                        Map.update(routes, mfa, %{key => index}, &Map.put(&1, key, index))
                    end)

  def complete(%{semantic: %{scope: scope}} = request) do
    case scope do
      :controllers -> module_items(request, &controller?/1, "Phoenix controller")
      :plugs -> module_items(request, &plug?/1, "Plug")
      :live_views -> module_items(request, &live_view?/1, "Phoenix LiveView")
      :actions -> action_items(request)
      :paths -> %{items: path_items(request), mode: :override}
    end
  end

  def hover(request) do
    with [_ | _] = routes <- path_routes(request) do
      lines =
        for route <- routes do
          target =
            case route_entity(route) do
              %{module: module, name: action} -> Exception.format_mfa(module, action, 2)
              %{module: module} -> inspect(module)
            end

          "#{verb(route)} #{route.path} #{target}\n"
        end

      %{contents: "```\n#{lines}```", range: request.sigil.range}
    else
      [] -> nil
    end
  end

  def resolve(%{semantic: %{scope: :paths}} = request) do
    entity = request |> path_routes() |> link_entity()
    if entity, do: %{entity: entity, range: request.sigil.range}
  end

  def resolve(%{semantic: %{scope: :actions}, identifier: identifier} = request)
      when is_binary(identifier) do
    with {:ok, controller} <- route_controller(request),
         true <- controller?(controller),
         action when action != nil <- existing_atom(identifier),
         true <- function_exported?(controller, action, 2) do
      %{entity: %{kind: :function, module: controller, name: action, arity: 2}}
    else
      _ -> nil
    end
  end

  def resolve(%{identifier: identifier} = request) when is_binary(identifier) do
    {segments, range} = alias_at_cursor(request)
    module = scoped_module(scope_alias(request), request.aliases, segments)

    if module != nil and Code.ensure_loaded?(module),
      do: %{entity: %{kind: :module, module: module}, range: range}
  end

  def resolve(_request), do: nil

  def references(%{entity: entity, files: files}),
    do: route_references(files, entity) ++ path_references(files, entity)

  defp route_references(files, entity) do
    for %{path: path, calls: calls} <- files,
        {:ok, source} <- [File.read(path)],
        {:ok, ast} <- [parse(source, path)],
        targets = Map.new(calls, &{{&1.position.line, &1.position.character}, &1.target}),
        range <- router_ranges(ast, targets, entity),
        do: %{path: path, range: range}
  end

  defp path_references(files, entity) do
    if routed?(entity) do
      patterns = route_patterns()

      for %{path: path, source: _source} = file <- files,
          {text, start} <- templates(file),
          {sigil_path, range} <- sigil_paths(text, start),
          patterns |> path_routes(sigil_path) |> link_entity() == entity,
          do: %{path: path, range: range}
    else
      []
    end
  end

  defp routed?(%{kind: :function, module: module, arity: 2}), do: controller?(module)
  defp routed?(%{kind: :module, module: module}), do: plug?(module) or live_view?(module)
  defp routed?(_entity), do: false

  defp templates(%{language_id: "elixir" <> _script, source: source, sigils: sigils}) do
    lines = String.split(source, "\n")
    for %{range: range} <- sigils, do: {slice(lines, range), range.start}
  end

  defp templates(%{source: source}), do: [{source, %{line: 1, character: 1}}]

  defp slice(lines, %{start: start, end: stop}) do
    lines = Enum.slice(lines, (start.line - 1)..(stop.line - 1))
    {last, _rest} = lines |> List.last() |> split_at(stop.character - 1)
    [first | rest] = List.replace_at(lines, -1, last)
    {_before, first} = split_at(first, start.character - 1)
    Enum.join([first | rest], "\n")
  end

  # The paths of the `~p` sigils in the text, outside of template comments.
  defp sigil_paths(text, start) do
    for [{offset, 3}] <- Regex.scan(~r/<%!--.*?--%>|~p["'(\[{<|\/]/s, text, return: :index),
        rest = binary_part(text, offset, byte_size(text) - offset),
        {parts, length} <- [parse_sigil(rest)] do
      from = advance(start, binary_part(text, 0, offset))
      to = advance(from, binary_part(rest, 0, length))
      {join_parts(parts), %{start: from, end: to}}
    end
  end

  # An interpolation can have the closing delimiter too, so the sigil ends at the
  # first one that makes it valid code.
  defp parse_sigil(<<"~p", opening, _rest::binary>> = text) do
    closing = Map.get(%{?( => ")", ?[ => "]", ?{ => "}", ?< => ">"}, opening, <<opening>>)

    text
    |> :binary.matches(closing, scope: {3, byte_size(text) - 3})
    |> Enum.find_value(fn {offset, 1} ->
      case Code.string_to_quoted(binary_part(text, 0, offset + 1), emit_warnings: false) do
        {:ok, {:sigil_p, _meta, [{:<<>>, _, parts}, _modifiers]}} -> {parts, offset + 1}
        _error -> nil
      end
    end)
  end

  defp advance(%{line: line, character: character}, text) do
    case String.split(text, "\n") do
      [text] -> %{line: line, character: character + columns(text)}
      [_ | rest] -> %{line: line + length(rest), character: columns(List.last(rest)) + 1}
    end
  end

  defp parse(source, path) do
    Code.string_to_quoted(source,
      file: path,
      columns: true,
      literal_encoder: &{:ok, {:__block__, &2, [&1]}}
    )
  end

  defp router_ranges(ast, targets, entity) do
    ast
    |> walk(%{scope: nil, aliases: %{}, targets: targets}, entity, [])
    |> Enum.reverse()
  end

  defp walk({:__block__, _meta, expressions}, state, entity, acc) when is_list(expressions) do
    {acc, _state} =
      Enum.reduce(expressions, {acc, state}, fn
        {:alias, _meta, arguments}, {acc, state} when is_list(arguments) ->
          {acc, %{state | aliases: put_alias(state.aliases, arguments)}}

        expression, {acc, state} ->
          {walk(expression, state, entity, acc), state}
      end)

    acc
  end

  defp walk({:scope, _meta, arguments}, state, entity, acc) when is_list(arguments) do
    scope = nest_scope(state.scope, arguments, state.aliases)
    walk(arguments, %{state | scope: scope}, entity, acc)
  end

  defp walk({_call, meta, arguments} = node, state, entity, acc) when is_list(arguments) do
    acc =
      case Map.fetch(state.targets, {meta[:line], meta[:column]}) do
        {:ok, target} -> Enum.reverse(route_ranges(node, target, state, entity), acc)
        :error -> acc
      end

    walk(arguments, state, entity, acc)
  end

  defp walk({left, right}, state, entity, acc),
    do: walk(right, state, entity, walk(left, state, entity, acc))

  defp walk(list, state, entity, acc) when is_list(list),
    do: Enum.reduce(list, acc, &walk(&1, state, entity, &2))

  defp walk(_node, _state, _entity, acc), do: acc

  defp route_ranges({_route, _meta, arguments}, target, state, entity) do
    with {:__aliases__, meta, _segments} = node <- route_argument(arguments, target, :module),
         {:ok, segments} <- segments(node) do
      module = scoped_module(state.scope, state.aliases, segments)
      action = route_argument(arguments, target, :action)
      alias_range(entity, module, meta, segments) ++ action_range(entity, module, action)
    else
      _ -> []
    end
  end

  defp route_argument(arguments, target, key) do
    case @route_arguments do
      %{^target => %{^key => index}} -> Enum.at(arguments, index)
      %{} -> nil
    end
  end

  defp alias_range(%{kind: :module, module: module}, module, meta, segments),
    do: [range(meta, segments |> Enum.map_join(".", &Atom.to_string/1) |> columns())]

  defp alias_range(_entity, _module, _meta, _segments), do: []

  defp action_range(
         %{kind: :function, module: module, name: action, arity: 2},
         module,
         {:__block__, meta, [action]}
       ),
       do: [range(meta, columns(inspect(action)))]

  defp action_range(_entity, _module, _argument), do: []

  defp range(meta, length) do
    line = meta[:line]
    column = meta[:column]
    %{start: %{line: line, character: column}, end: %{line: line, character: column + length}}
  end

  defp put_alias(aliases, [{:__aliases__, _meta, _segments} = node | options]) do
    case segments(node) do
      {:ok, segments} ->
        as =
          with [keywords] <- options,
               keywords when is_list(keywords) <- literal(keywords),
               {:__aliases__, _, [as]} <- option(keywords, :as) do
            as
          else
            _ -> List.last(segments)
          end

        Map.put(aliases, [as], expand(aliases, segments))

      :error ->
        aliases
    end
  end

  defp put_alias(aliases, [{{:., _, [{:__aliases__, _, base}, :{}]}, _, children}]) do
    for {:__aliases__, _meta, segments} <- children, reduce: aliases do
      aliases -> Map.put(aliases, [List.last(segments)], expand(aliases, base ++ segments))
    end
  end

  defp put_alias(aliases, _arguments), do: aliases

  defp module_items(request, select?, detail) do
    scope = scope_alias(request)
    prefix = if scope, do: scope <> ".", else: ""
    namespace = if scope, do: nil, else: namespace(request)
    typed = typed_alias(request)

    if prefix == "" and typed == "" do
      []
    else
      for {app, _description, _version} <- Application.loaded_applications(),
          module <- Application.spec(app, :modules) || [],
          "Elixir." <> name <- [Atom.to_string(module)],
          String.starts_with?(name, prefix),
          relative = String.replace_prefix(name, prefix, ""),
          relative != "" and matches?(relative, typed, namespace),
          select?.(module) do
        %{
          label: relative,
          kind: :class,
          detail: "#{detail} #{name}",
          range: typed_range(request, typed)
        }
      end
      |> Enum.sort_by(& &1.label)
    end
  end

  defp matches?(name, typed, namespace) do
    cond do
      String.contains?(typed, ".") ->
        String.starts_with?(name, typed)

      namespace == nil ->
        Enum.any?([name | String.split(name, ".")], &String.starts_with?(&1, typed))

      true ->
        case String.split(name, ".") do
          [^namespace | segments] -> Enum.any?(segments, &String.starts_with?(&1, typed))
          _segments -> false
        end
    end
  end

  defp namespace(%{module: module}) when is_binary(module),
    do: module |> String.split(".") |> hd()

  defp namespace(_request), do: ""

  defp action_items(request) do
    with {:ok, controller} <- route_controller(request),
         true <- controller?(controller) do
      hint = request.hint
      typed = if String.ends_with?(line_prefix(request), ":" <> hint), do: ":" <> hint, else: hint

      for {name, 2} <- controller.__info__(:functions),
          name not in [:action, :call],
          String.starts_with?(Atom.to_string(name), hint) do
        %{
          label: inspect(name),
          kind: :function,
          detail: "Phoenix action",
          range: typed_range(request, typed)
        }
      end
    else
      _ -> []
    end
  end

  # `~p"/users/#{user}/ed|"` is matched with the routes segment by segment, and the
  # items replace the last segment, so the interpolations before it stay.
  defp path_items(request) do
    typed_path = sigil_path(request, request.position)
    segments = String.split(typed_path, "/")
    typed = List.last(segments)

    for false <- [String.contains?(typed_path, ["?", "#"]) or String.contains?(typed, ":")],
        {path, [route | _] = routes} <- routes() |> Enum.group_by(& &1.path) |> Enum.sort(),
        rest = path |> String.split("/") |> remaining(segments),
        rest not in [nil, typed] do
      %{
        label: path,
        kind: :reference,
        detail: "#{Enum.map_join(routes, ", ", &verb/1)} #{inspect(route_entity(route).module)}",
        filter_text: rest,
        snippet: interpolate(rest),
        range: typed_range(request, typed)
      }
    end
  end

  defp path_routes(%{sigil: %{content: %{end: stop}}} = request),
    do: path_routes(route_patterns(), sigil_path(request, stop))

  # Phoenix uses the first route that matches a path.
  defp path_routes(patterns, path) do
    [path | _query] = String.split(path, ["?", "#"])

    case Enum.find(patterns, fn {pattern, _route} -> matches_path?(pattern, path) end) do
      {_pattern, %{path: path}} -> for {_pattern, %{path: ^path} = route} <- patterns, do: route
      nil -> []
    end
  end

  # A link uses the `GET` route of its path.
  defp link_entity([]), do: nil

  defp link_entity([first | _] = routes),
    do: routes |> Enum.find(first, &(&1.verb == :get)) |> route_entity()

  defp route_patterns, do: for(route <- routes(), do: {pattern(route.path), route})

  # The text of the sigil before `stop`, with `:` for each interpolation.
  defp sigil_path(%{sigil: %{content: %{start: start}}} = request, stop) do
    text = line_prefix(%{request | position: stop})
    path = text |> String.to_charlist() |> Enum.drop(start.character - 1)

    case Code.string_to_quoted(~s("#{path}")) do
      {:ok, path} when is_binary(path) -> path
      {:ok, {:<<>>, _meta, parts}} -> join_parts(parts)
    end
  end

  defp join_parts(parts), do: Enum.map_join(parts, &if(is_binary(&1), do: &1, else: ":"))

  defp remaining([segment | _] = rest, [typed]),
    do: if(String.starts_with?(segment, typed), do: Enum.join(rest, "/"))

  defp remaining([segment | rest], [typed | segments]),
    do: if(matches_path?(pattern(segment), typed), do: remaining(rest, segments))

  defp remaining([], _segments), do: nil

  defp matches_path?(pattern, path), do: String.trim_trailing(path, "/") =~ pattern

  defp pattern(route) do
    pattern =
      route
      |> String.trim_trailing("/")
      |> split_parameters()
      |> Enum.map_join(fn
        ":" <> _name -> "[^/]+"
        "*" <> _name -> ".+"
        text -> Regex.escape(text)
      end)

    ~r/^#{pattern}$/
  end

  defp split_parameters(path), do: String.split(path, ~r/[:*]\w+/, include_captures: true)

  defp interpolate(path) do
    path
    |> split_parameters()
    |> Enum.map_reduce(1, fn
      <<sigil, name::binary>>, index when sigil in ~c":*" and name != "" ->
        {"\#{${#{index}:#{name}}}", index + 1}

      text, index ->
        {text, index}
    end)
    |> elem(0)
    |> Enum.join()
  end

  defp routes do
    for {app, _description, _version} <- Application.loaded_applications(),
        :phoenix in (Application.spec(app, :applications) || []),
        router <- Application.spec(app, :modules),
        Code.ensure_loaded?(router) and function_exported?(router, :__verify_route__, 1),
        route <- router.__routes__(),
        do: route
  end

  defp verb(%{verb: verb}), do: verb |> Atom.to_string() |> String.upcase()

  # The routes of LiveView 0.20 have no `:mfa`.
  defp route_entity(%{metadata: %{phoenix_live_view: {live_view, _action, _opts, _session}}}),
    do: %{kind: :module, module: live_view}

  defp route_entity(%{plug: plug, plug_opts: action, metadata: metadata}) do
    if controller?(plug) and is_atom(action) and function_exported?(plug, action, 2) do
      %{kind: :function, module: plug, name: action, arity: 2}
    else
      {module, _function, _arity} = Map.get(metadata, :mfa, {plug, :init, 1})
      %{kind: :module, module: module}
    end
  end

  defp alias_at_cursor(%{identifier: identifier, range: %{start: start}, position: position}) do
    {before, rest} = split_at(identifier, position.character - start.character)
    [tail | _rest] = String.split(rest, ".", parts: 2)
    text = before <> tail
    range = %{start: start, end: %{start | character: start.character + columns(text)}}
    {String.split(text, "."), range}
  end

  defp typed_alias(request) do
    case Code.Fragment.cursor_context(line_prefix(request)) do
      {:alias, chars} -> to_string(chars)
      {:dot, {:alias, base}, chars} -> "#{base}.#{chars}"
      _context -> ""
    end
  end

  defp route_controller(%{call: %{args: args, target: target}} = request) do
    with {:ok, segments} <- segments(route_argument(args, target, :module)),
         do: {:ok, scoped_module(scope_alias(request), request.aliases, segments)}
  end

  defp typed_range(%{position: %{line: line, character: character}}, typed) do
    %{
      start: %{line: line, character: character - columns(typed)},
      end: %{line: line, character: character}
    }
  end

  defp line_prefix(%{source: source, position: %{line: line, character: character}}) do
    source
    |> String.split("\n")
    |> Enum.at(line - 1, "")
    |> String.to_charlist()
    |> Enum.take(character - 1)
    |> List.to_string()
  end

  defp scope_alias(%{ancestors: ancestors, aliases: aliases}) do
    for {:scope, _, arguments} <- Enum.reverse(ancestors), reduce: nil do
      scope -> nest_scope(scope, arguments, aliases)
    end
  end

  defp nest_scope(scope, arguments, aliases) do
    case scope_option(arguments) do
      false ->
        nil

      nil ->
        scope

      alias ->
        case segments(alias) do
          {:ok, nested} -> scoped_name(scope, aliases, nested)
          :error -> scope
        end
    end
  end

  defp scope_option(arguments) do
    case Enum.map(Enum.take(arguments, 2), &literal/1) do
      [options | _rest] when is_list(options) -> option(options, :alias)
      [_path, {:__aliases__, _, _} = alias] -> alias
      [_path, options] when is_list(options) -> option(options, :alias)
      _arguments -> nil
    end
  end

  defp option(options, key) do
    case for({name, value} <- options, literal(name) == key, do: literal(value)) do
      [value | _rest] -> value
      [] -> nil
    end
  end

  defp scoped_module(scope, aliases, segments),
    do: scope |> scoped_name(aliases, segments) |> existing_module()

  defp scoped_name(nil, aliases, segments), do: expand(aliases, segments)
  defp scoped_name(scope, _aliases, segments), do: module_name([scope | segments])

  defp expand(aliases, [first | rest]) do
    first = to_string(first)

    aliased =
      Enum.find_value(aliases, fn
        {[segment], module} -> if Atom.to_string(segment) == first, do: module
        _alias -> nil
      end)

    module_name([aliased || first | rest])
  end

  defp existing_module(name) when is_binary(name) do
    String.to_existing_atom("Elixir." <> name)
  rescue
    ArgumentError -> nil
  end

  defp module_name(parts) do
    parts
    |> Enum.flat_map(fn
      module when is_atom(module) -> module_parts(module)
      name when is_binary(name) -> String.split(name, ".", trim: true)
    end)
    |> Enum.join(".")
  end

  defp module_parts(module) do
    case Atom.to_string(module) do
      "Elixir." <> _name -> Module.split(module)
      segment -> [segment]
    end
  end

  defp segments({:__aliases__, _meta, segments}) do
    if Enum.all?(segments, &is_atom/1), do: {:ok, segments}, else: :error
  end

  defp segments(_node), do: :error

  defp existing_atom(name) do
    String.to_existing_atom(name)
  rescue
    ArgumentError -> nil
  end

  defp columns(text), do: text |> String.to_charlist() |> length()

  defp split_at(text, count) do
    {before, rest} = text |> String.to_charlist() |> Enum.split(count)
    {List.to_string(before), List.to_string(rest)}
  end

  defp controller?(module) do
    Code.ensure_loaded?(module) and function_exported?(module, :action, 2) and
      function_exported?(module, :call, 2)
  end

  defp plug?(module) do
    Code.ensure_loaded?(module) and function_exported?(module, :init, 1) and
      function_exported?(module, :call, 2)
  end

  # LiveComponents define `__live__/0` too.
  defp live_view?(module) do
    Code.ensure_loaded?(module) and function_exported?(module, :__live__, 0) and
      match?(%{kind: :view}, module.__live__())
  end

  defp literal({:__block__, _meta, [value]}) when is_atom(value) or is_list(value), do: value
  defp literal(value), do: value
end
