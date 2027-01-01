-module(shikisha_review_gate_tests).

-include_lib("eunit/include/eunit.hrl").
-include_lib("kernel/include/file.hrl").

%% A new directory under /tmp by its real path: on macOS /tmp is a link.
tmp() ->
    Made = "/tmp/" ++ name(),
    ok = file:make_dir(Made),
    {ok, Dir} = shikisha_sandbox:real(Made),
    Dir.

name() ->
    "review-gate-box-" ++ integer_to_list(erlang:unique_integer([positive])).

%% A sandbox holding a worktree root, a flow directory, an inputs
%% directory and an outside directory, as strings; `bin/1` makes the
%% binaries the gate speaks.
fixture() ->
    Sandbox = tmp(),
    Root = Sandbox ++ "/work",
    Rel = "flows/f-1",
    Dir = Root ++ "/" ++ Rel,
    Inputs = Sandbox ++ "/inputs",
    Outside = Sandbox ++ "/outside",
    ok = filelib:ensure_path(Root),
    ok = filelib:ensure_path(Dir),
    ok = filelib:ensure_path(Inputs),
    ok = filelib:ensure_path(Outside),
    #{
        sandbox => Sandbox,
        root => Root,
        rel => Rel,
        dir => Dir,
        inputs => Inputs,
        outside => Outside
    }.

bin(Path) ->
    list_to_binary(Path).

%% The gate of the fixture flow, named `review-1.md`, without inputs.
gate(F) ->
    {ok, Gate} = shikisha_review_gate:derive(
        bin(maps:get(root, F)), bin(maps:get(dir, F)), #{name => ~"review-1.md"}
    ),
    Gate.

%% The gate of the fixture flow with the inputs directory.
gate_inputs(F) ->
    {ok, Gate} = shikisha_review_gate:derive(
        bin(maps:get(root, F)),
        bin(maps:get(dir, F)),
        #{name => ~"review-1.md", inputs => bin(maps:get(inputs, F))}
    ),
    Gate.

%% The binary path of `Name` directly inside `Dir`.
in(Dir, Name) ->
    iolist_to_binary([Dir, ~"/", Name]).

%% The gate derives the resolved root, flow directory, exact name and
%% optional inputs. A flow directory reached through a link is stored
%% resolved. Any failure returns no gate, tagged with the step.
derive_test() ->
    F = fixture(),
    try
        RootStr = maps:get(root, F),
        DirStr = maps:get(dir, F),
        Root = bin(RootStr),
        Dir = bin(DirStr),
        Inputs = bin(maps:get(inputs, F)),
        Plain = #{name => ~"review-1.md"},
        ?assertEqual(
            {ok, #{root => Root, dir => Dir, name => ~"review-1.md", inputs => undefined}},
            shikisha_review_gate:derive(Root, Dir, Plain)
        ),
        ?assertEqual(
            {ok, #{root => Root, dir => Dir, name => ~"review-1.md", inputs => Inputs}},
            shikisha_review_gate:derive(Root, Dir, Plain#{inputs => Inputs})
        ),
        %% A flow directory reached through a link is stored resolved.
        Link = RootStr ++ "/flow-link",
        ok = file:make_symlink(DirStr, Link),
        ?assertEqual(
            {ok, #{root => Root, dir => Dir, name => ~"review-1.md", inputs => undefined}},
            shikisha_review_gate:derive(Root, bin(Link), Plain)
        ),
        %% A directory outside the root, and a sibling sharing the root's
        %% path prefix, are outside.
        ?assertEqual(
            {error, outside},
            shikisha_review_gate:derive(Root, bin(maps:get(outside, F)), Plain)
        ),
        Sibling = maps:get(sandbox, F) ++ "/work-other",
        ok = filelib:ensure_path(Sibling),
        ?assertEqual({error, outside}, shikisha_review_gate:derive(Root, bin(Sibling), Plain)),
        %% Unresolvable paths and bad options fail closed.
        ?assertEqual(
            {error, dir}, shikisha_review_gate:derive(Root, bin(DirStr ++ "/missing"), Plain)
        ),
        ?assertEqual(
            {error, root},
            shikisha_review_gate:derive(bin(maps:get(sandbox, F) ++ "/missing"), Dir, Plain)
        ),
        ?assertEqual({error, root}, shikisha_review_gate:derive(~"relative", Dir, Plain)),
        ?assertEqual({error, name}, shikisha_review_gate:derive(Root, Dir, #{name => ~"plan.md"})),
        ?assertEqual(
            {error, name}, shikisha_review_gate:derive(Root, Dir, #{name => ~"review-1234567.md"})
        ),
        ?assertEqual(
            {error, inputs},
            shikisha_review_gate:derive(
                Root, Dir, Plain#{inputs => bin(maps:get(sandbox, F) ++ "/missing")}
            )
        )
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% A gate is valid only as the exact four-key shape: absolute binaries, an
%% exact review name, optional absolute inputs and the flow directory
%% segment-aware within the root. A sibling sharing a path prefix is not
%% within. Only a valid gate may allow anything, and shell, network and
%% other classifications always ask.
valid_test() ->
    F = fixture(),
    try
        G = gate(F),
        Root = maps:get(root, G),
        ?assert(shikisha_review_gate:valid(G)),
        ?assert(shikisha_review_gate:valid(G#{inputs => bin(maps:get(inputs, F))})),
        %% Malformed shapes.
        ?assertNot(shikisha_review_gate:valid(maps:remove(inputs, G))),
        ?assertNot(shikisha_review_gate:valid(G#{extra => ~"x"})),
        ?assertNot(shikisha_review_gate:valid(G#{root => binary_to_list(Root)})),
        ?assertNot(shikisha_review_gate:valid(G#{root => ~"relative"})),
        ?assertNot(shikisha_review_gate:valid(G#{dir => ~"relative"})),
        ?assertNot(shikisha_review_gate:valid(G#{name => ~"plan.md"})),
        ?assertNot(shikisha_review_gate:valid(G#{name => ~"review-1234567.md"})),
        ?assertNot(shikisha_review_gate:valid(G#{name => ~"review-.md"})),
        ?assertNot(shikisha_review_gate:valid(G#{name => 42})),
        ?assertNot(shikisha_review_gate:valid(G#{inputs => ~"relative"})),
        ?assertNot(shikisha_review_gate:valid(G#{inputs => 42})),
        %% A sibling sharing the root's path prefix is not within it.
        Sibling = iolist_to_binary([Root, ~"-other"]),
        ?assertNot(shikisha_review_gate:valid(G#{dir => in(Sibling, ~"f-1")})),
        ?assertNot(shikisha_review_gate:valid(~"not a map")),
        ?assertNot(shikisha_review_gate:valid(#{})),
        %% An invalid gate asks, and so do shell, network and other.
        Path = in(maps:get(dir, G), maps:get(name, G)),
        ?assertEqual(ask, shikisha_review_gate:check(maps:remove(name, G), {write, Path}, Root)),
        ?assertEqual(ask, shikisha_review_gate:check(G, shell, Root)),
        ?assertEqual(ask, shikisha_review_gate:check(G, network, Root)),
        ?assertEqual(ask, shikisha_review_gate:check(G, other, Root)),
        ?assertEqual(ask, shikisha_review_gate:check(G, {write}, Root)),
        ?assertEqual(ask, shikisha_review_gate:check(G, ~"write", Root))
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% A write of exactly the review file is allowed, whether the file is
%% absent or already a regular file. Once the stored flow directory no
%% longer resolves, the gate is stale and asks.
write_exact_test() ->
    F = fixture(),
    try
        G = gate(F),
        Root = maps:get(root, G),
        Dir = maps:get(dir, G),
        Path = in(Dir, maps:get(name, G)),
        ?assertEqual({error, enoent}, file:read_link_info(Path)),
        ?assertEqual(allow, shikisha_review_gate:check(G, {write, Path}, Root)),
        ok = file:write_file(maps:get(dir, F) ++ "/review-1.md", ~"review"),
        ?assertEqual(allow, shikisha_review_gate:check(G, {write, Path}, Root)),
        %% The gate goes stale when a stored path stops resolving to itself.
        ok = file:del_dir_r(maps:get(dir, F)),
        ?assertEqual(ask, shikisha_review_gate:check(G, {write, Path}, Root))
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% A relative candidate is made absolute against `Cwd`: from the root with
%% the flow directory's relative path, and from the flow directory with
%% the bare file name. A relative path containing `..` refuses before
%% resolution, even when it would land on the review file.
write_relative_test() ->
    F = fixture(),
    try
        G = gate(F),
        Root = maps:get(root, G),
        Dir = maps:get(dir, G),
        Name = maps:get(name, G),
        Rel = maps:get(rel, F),
        ?assertEqual(
            allow, shikisha_review_gate:check(G, {write, bin(Rel ++ "/review-1.md")}, Root)
        ),
        ?assertEqual(allow, shikisha_review_gate:check(G, {write, Name}, Dir)),
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {write, bin(Rel ++ "/../f-1/review-1.md")}, Root)
        ),
        ?assertEqual(ask, shikisha_review_gate:check(G, {write, ~"../f-1/review-1.md"}, Dir))
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% An absolute candidate is checked as it stands, whatever `Cwd` is. A
%% relative candidate against a non-absolute `Cwd` is ambiguous.
write_absolute_test() ->
    F = fixture(),
    try
        G = gate(F),
        Path = in(maps:get(dir, G), maps:get(name, G)),
        ?assertEqual(allow, shikisha_review_gate:check(G, {write, Path}, maps:get(root, G))),
        ?assertEqual(allow, shikisha_review_gate:check(G, {write, Path}, maps:get(dir, G))),
        ?assertEqual(
            allow, shikisha_review_gate:check(G, {write, Path}, bin(maps:get(outside, F)))
        ),
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {write, maps:get(name, G)}, ~"relative")
        )
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% A write anywhere but exactly the review file refuses: a nested
%% directory, another file in the flow directory, the root itself, a
%% suffixed name.
write_nested_refused_test() ->
    F = fixture(),
    try
        G = gate(F),
        Root = maps:get(root, G),
        Dir = maps:get(dir, G),
        Name = maps:get(name, G),
        ok = filelib:ensure_path(maps:get(dir, F) ++ "/nested"),
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {write, in(Dir, ~"nested/review-1.md")}, Root)
        ),
        ?assertEqual(ask, shikisha_review_gate:check(G, {write, in(Dir, ~"plan.md")}, Root)),
        ?assertEqual(ask, shikisha_review_gate:check(G, {write, in(Root, Name)}, Root)),
        ?assertEqual(
            ask,
            shikisha_review_gate:check(G, {write, in(Root, ~"flows/f-1/review-1.md.bak")}, Root)
        )
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% Any `..` segment refuses before resolution, even when the candidate
%% would resolve to the exact review file.
write_traversal_refused_test() ->
    F = fixture(),
    try
        G = gate(F),
        Root = maps:get(root, G),
        Dir = maps:get(dir, G),
        Name = maps:get(name, G),
        ?assertEqual(
            ask,
            shikisha_review_gate:check(G, {write, iolist_to_binary([Dir, ~"/../f-1/", Name])}, Root)
        ),
        ?assertEqual(
            ask,
            shikisha_review_gate:check(
                G, {write, iolist_to_binary([Root, ~"/flows/../flows/f-1/", Name])}, Root
            )
        ),
        ?assertEqual(ask, shikisha_review_gate:check(G, {write, ~"../f-1/review-1.md"}, Dir)),
        ?assertEqual(
            ask,
            shikisha_review_gate:check(G, {write, ~"flows/../../work/flows/f-1/review-1.md"}, Root)
        )
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% `.` segments and empty or dot-only paths refuse before resolution, even
%% when the candidate would resolve to the review file.
write_dot_parts_refused_test() ->
    F = fixture(),
    try
        G = gate(F),
        Root = maps:get(root, G),
        Dir = maps:get(dir, G),
        Name = maps:get(name, G),
        Rel = maps:get(rel, F),
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {write, iolist_to_binary([Dir, ~"/./", Name])}, Root)
        ),
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {write, bin("./" ++ Rel ++ "/review-1.md")}, Root)
        ),
        ?assertEqual(ask, shikisha_review_gate:check(G, {write, ~"./review-1.md"}, Dir)),
        ?assertEqual(ask, shikisha_review_gate:check(G, {write, ~""}, Root)),
        ?assertEqual(ask, shikisha_review_gate:check(G, {write, ~"."}, Root))
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% A write through a link that leaves the flow directory refuses, while a
%% link that resolves back into it allows: the parent is resolved and
%% compared, not the string.
write_symlink_escape_refused_test() ->
    F = fixture(),
    try
        G = gate(F),
        Root = maps:get(root, G),
        Dir = maps:get(dir, G),
        RootStr = maps:get(root, F),
        DirStr = maps:get(dir, F),
        OutsideStr = maps:get(outside, F),
        %% A link inside the flow directory pointing outside.
        ok = file:make_symlink(OutsideStr, DirStr ++ "/escape"),
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {write, in(Dir, ~"escape/review-1.md")}, Root)
        ),
        %% A link inside the root pointing at the flow directory allows:
        %% the resolved parent is the gate's directory.
        ok = file:make_symlink(DirStr, RootStr ++ "/flow"),
        ?assertEqual(
            allow, shikisha_review_gate:check(G, {write, in(Root, ~"flow/review-1.md")}, Root)
        ),
        %% A link at the root pointing outside refuses.
        ok = file:make_symlink(OutsideStr, RootStr ++ "/escape"),
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {write, in(Root, ~"escape/review-1.md")}, Root)
        )
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% A link planted exactly at the review path refuses, whatever it points
%% at: the final component is inspected, not followed.
write_preexisting_link_refused_test() ->
    F = fixture(),
    try
        G = gate(F),
        Root = maps:get(root, G),
        Dir = maps:get(dir, G),
        Name = maps:get(name, G),
        DirStr = maps:get(dir, F),
        PathStr = DirStr ++ "/review-1.md",
        %% A link at the review path pointing outside.
        ok = file:make_symlink(maps:get(outside, F), PathStr),
        ?assertEqual(ask, shikisha_review_gate:check(G, {write, in(Dir, Name)}, Root)),
        %% A link at the review path pointing inside the flow directory.
        ok = file:delete(PathStr),
        ok = file:write_file(DirStr ++ "/real.md", ~"x"),
        ok = file:make_symlink(DirStr ++ "/real.md", PathStr),
        ?assertEqual(ask, shikisha_review_gate:check(G, {write, in(Dir, Name)}, Root))
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% A directory sitting at the review path refuses: only a regular file or
%% nothing there may be written.
write_preexisting_dir_refused_test() ->
    F = fixture(),
    try
        G = gate(F),
        Root = maps:get(root, G),
        Dir = maps:get(dir, G),
        Name = maps:get(name, G),
        PathStr = maps:get(dir, F) ++ "/review-1.md",
        ok = filelib:ensure_path(PathStr),
        ?assertMatch({ok, #file_info{type = directory}}, file:read_link_info(bin(PathStr))),
        ?assertEqual(ask, shikisha_review_gate:check(G, {write, in(Dir, Name)}, Root))
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% A candidate that does not exist yet is allowed: `enoent` proceeds.
write_enoent_allowed_test() ->
    F = fixture(),
    try
        G = gate(F),
        Path = in(maps:get(dir, G), maps:get(name, G)),
        ?assertEqual({error, enoent}, file:read_link_info(Path)),
        ?assertEqual(allow, shikisha_review_gate:check(G, {write, Path}, maps:get(root, G))),
        ?assertEqual(allow, shikisha_review_gate:check(G, {write, Path}, maps:get(dir, G)))
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% Only the exact name of the gate's round may be written: another round,
%% a suffixed name, a prefixed name.
write_wrong_round_refused_test() ->
    F = fixture(),
    try
        G = gate(F),
        Root = maps:get(root, G),
        Dir = maps:get(dir, G),
        ?assertEqual(ask, shikisha_review_gate:check(G, {write, in(Dir, ~"review-2.md")}, Root)),
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {write, in(Dir, ~"review-1.md.bak")}, Root)
        ),
        ?assertEqual(ask, shikisha_review_gate:check(G, {write, in(Dir, ~"xreview-1.md")}, Root)),
        %% A gate of another round allows its own file and refuses this one.
        {ok, G12} = shikisha_review_gate:derive(Root, Dir, #{name => ~"review-12.md"}),
        ?assertEqual(
            allow, shikisha_review_gate:check(G12, {write, in(Dir, ~"review-12.md")}, Root)
        ),
        ?assertEqual(ask, shikisha_review_gate:check(G12, {write, in(Dir, ~"review-1.md")}, Root))
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% A candidate whose parent directory does not exist refuses: the parent
%% must resolve to the gate's directory.
write_missing_parent_refused_test() ->
    F = fixture(),
    try
        G = gate(F),
        Root = maps:get(root, G),
        Dir = maps:get(dir, G),
        ?assertEqual({error, enoent}, file:read_link_info(in(Dir, ~"missing/review-1.md"))),
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {write, in(Dir, ~"missing/review-1.md")}, Root)
        ),
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {write, in(Root, ~"missing/review-1.md")}, Root)
        )
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% A read resolving within the root is allowed, absolute or relative. The
%% optional inputs directory extends what may be read only under a gate
%% that carries it.
read_within_root_test() ->
    F = fixture(),
    try
        RootStr = maps:get(root, F),
        DirStr = maps:get(dir, F),
        InputsStr = maps:get(inputs, F),
        ok = filelib:ensure_path(RootStr ++ "/src"),
        ok = file:write_file(RootStr ++ "/src/notes.md", ~"x"),
        ok = file:write_file(DirStr ++ "/plan.md", ~"x"),
        ok = file:write_file(DirStr ++ "/review-1.md", ~"x"),
        ok = file:write_file(InputsStr ++ "/spec.md", ~"x"),
        G = gate(F),
        Gi = gate_inputs(F),
        Root = maps:get(root, G),
        Dir = maps:get(dir, G),
        Inputs = maps:get(inputs, Gi),
        ?assertEqual(
            allow, shikisha_review_gate:check(G, {read, bin(RootStr ++ "/src/notes.md")}, Root)
        ),
        ?assertEqual(allow, shikisha_review_gate:check(G, {read, ~"src/notes.md"}, Root)),
        ?assertEqual(allow, shikisha_review_gate:check(G, {read, bin(DirStr ++ "/plan.md")}, Root)),
        ?assertEqual(allow, shikisha_review_gate:check(G, {read, ~"plan.md"}, Dir)),
        %% The review file itself is within the root.
        ?assertEqual(
            allow, shikisha_review_gate:check(G, {read, in(Dir, maps:get(name, G))}, Root)
        ),
        %% The inputs directory is readable only under a gate that has it.
        ?assertEqual(
            allow, shikisha_review_gate:check(Gi, {read, bin(InputsStr ++ "/spec.md")}, Root)
        ),
        ?assertEqual(allow, shikisha_review_gate:check(Gi, {read, in(Inputs, ~"spec.md")}, Root)),
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {read, bin(InputsStr ++ "/spec.md")}, Root)
        )
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% A read resolving outside the root and the inputs refuses: an outside
%% directory, a sibling sharing the root's prefix, a missing file, dot
%% segments, an empty path, a non-binary path, a relative path against a
%% non-absolute cwd.
read_outside_refused_test() ->
    F = fixture(),
    try
        RootStr = maps:get(root, F),
        SandboxStr = maps:get(sandbox, F),
        OutsideStr = maps:get(outside, F),
        ok = file:write_file(OutsideStr ++ "/secret.md", ~"x"),
        ok = filelib:ensure_path(SandboxStr ++ "/work-other"),
        ok = file:write_file(SandboxStr ++ "/work-other/notes.md", ~"x"),
        ok = filelib:ensure_path(RootStr ++ "/src"),
        ok = file:write_file(RootStr ++ "/src/notes.md", ~"x"),
        G = gate(F),
        Gi = gate_inputs(F),
        Root = maps:get(root, G),
        Outside = bin(OutsideStr),
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {read, bin(OutsideStr ++ "/secret.md")}, Root)
        ),
        ?assertEqual(
            ask, shikisha_review_gate:check(Gi, {read, bin(OutsideStr ++ "/secret.md")}, Root)
        ),
        ?assertEqual(
            ask,
            shikisha_review_gate:check(G, {read, bin(SandboxStr ++ "/work-other/notes.md")}, Root)
        ),
        %% A missing file within the root does not resolve.
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {read, bin(RootStr ++ "/src/missing.md")}, Root)
        ),
        %% Dot segments refuse before resolution, even for existing files.
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {read, bin(RootStr ++ "/./src/notes.md")}, Root)
        ),
        ?assertEqual(ask, shikisha_review_gate:check(G, {read, ~"src/../src/notes.md"}, Root)),
        %% Empty and non-binary paths are ambiguous.
        ?assertEqual(ask, shikisha_review_gate:check(G, {read, ~""}, Root)),
        ?assertEqual(ask, shikisha_review_gate:check(G, {read, 42}, Root)),
        %% A relative read against a non-absolute cwd is ambiguous.
        ?assertEqual(ask, shikisha_review_gate:check(G, {read, ~"src/notes.md"}, ~"relative")),
        %% The outside directory is not within the inputs either.
        ?assertEqual(ask, shikisha_review_gate:check(Gi, {read, in(Outside, ~"secret.md")}, Root))
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.

%% A read through a link that leaves the root refuses: the candidate is
%% resolved, every link followed, and the result must stay within the root
%% or inputs. A link that stays within allows.
read_symlink_escape_refused_test() ->
    F = fixture(),
    try
        RootStr = maps:get(root, F),
        DirStr = maps:get(dir, F),
        OutsideStr = maps:get(outside, F),
        ok = filelib:ensure_path(RootStr ++ "/src"),
        ok = file:write_file(RootStr ++ "/src/notes.md", ~"x"),
        ok = file:write_file(OutsideStr ++ "/secret.md", ~"x"),
        ok = file:make_symlink(OutsideStr, RootStr ++ "/escape"),
        ok = file:make_symlink(OutsideStr, DirStr ++ "/escape"),
        ok = file:make_symlink(RootStr ++ "/src", RootStr ++ "/alias"),
        ok = file:make_symlink(OutsideStr ++ "/secret.md", RootStr ++ "/src/link.md"),
        G = gate(F),
        Root = maps:get(root, G),
        Dir = maps:get(dir, G),
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {read, bin(RootStr ++ "/escape/secret.md")}, Root)
        ),
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {read, in(Dir, ~"escape/secret.md")}, Root)
        ),
        ?assertEqual(
            ask, shikisha_review_gate:check(G, {read, bin(RootStr ++ "/src/link.md")}, Root)
        ),
        ?assertEqual(
            allow, shikisha_review_gate:check(G, {read, bin(RootStr ++ "/alias/notes.md")}, Root)
        )
    after
        file:del_dir_r(maps:get(sandbox, F))
    end.
