-module(shikisha_screen).

-export([
    new/2,
    kilo/1,
    keys/1,
    settle/2,
    select/2,
    since/2,
    kept/4,
    seek/3,
    key/3,
    alert/2,
    rings/3,
    called/2,
    waiting/1,
    entries/1,
    frame/3,
    paint/1,
    transcript/3,
    reason/1,
    safe/1,
    style/1
]).

%% Ten braille frames of three bytes each.
-define(SPINNER, ~"⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏").

-define(WORDS_MIN, 20).
%% A mark a line may start with, set before its text by one space.
-define(MARK(Char),
    (Char =:= $- orelse Char =:= $* orelse Char =:= $> orelse Char =:= $? orelse Char =:= $! orelse
        Char =:= 16#2726 orelse Char =:= 16#2022 orelse Char =:= 16#25B8 orelse Char =:= 16#23BF orelse
        Char =:= 16#258F orelse Char =:= 16#2502 orelse Char =:= 16#00B7 orelse Char =:= 16#25CF orelse
        Char =:= 16#23FA)
).

-type id() :: shikisha_session:id().
-type kind() ::
    message
    | {reason, binary()}
    | directory
    | flow_directory
    | {flow_task, binary()}
    | {flow_reject, pos_integer()}
    | {flow_back, pos_integer()}
    | search
    | title
    | {prompt, binary(), binary()}
    | {answer, binary(), [shikisha_proto:question()], #{binary() => binary()}}.
-type mode() ::
    normal
    | help
    | transcript
    | inbox
    | {flow, pos_integer(), binary(), non_neg_integer()}
    | {view, binary(), non_neg_integer()}
    | {input, kind(), binary()}.
%% What waits on the operator, named by what it is, so that a key acts on the
%% entry that was seen and not on whatever took its place.
-type waits_key() ::
    {request, id()} | {turn, id()} | {gate, pos_integer()} | {slot, pos_integer()}.
-type waiting() :: #{
    key := waits_key(),
    text := binary(),
    where := binary(),
    files => [binary()],
    kind => landing | build | task | conduct | plan | manual
}.
%% A search of the log. `at` counts matching lines from the newest one. `seek/3`
%% fills in how many there are and which log line `at` is, and scrolls to it
%% when `jump` is set.
-type find() :: #{
    text := binary(),
    at := pos_integer(),
    count := non_neg_integer(),
    line := non_neg_integer() | undefined,
    jump := boolean(),
    old => non_neg_integer()
}.
%% Where the log is read. `follow` keeps the newest line at the bottom. `{at,
%% Line, Skip}` keeps log line `Line`, counted from the first line the session
%% ever wrote, at the bottom with `Skip` of its rows below the frame, so that
%% what arrives does not move what is read. `top` is settled by `seek/3`.
-type scroll() :: follow | top | {at, non_neg_integer(), non_neg_integer()}.
-type ui() :: #{
    selected := id() | undefined,
    mode := mode(),
    scroll := scroll(),
    move := integer(),
    hop := integer(),
    details := boolean(),
    zoom := boolean(),
    height := pos_integer(),
    places := #{id() => scroll()},
    note := binary(),
    cwd := binary(),
    home := binary(),
    bell := boolean(),
    agent := shikisha_driver:agent() | conductor,
    find := find() | none,
    page := {term(), pos_integer(), [line()]} | none,
    files := [binary()],
    beat := non_neg_integer(),
    inbox := [waiting()],
    pick := waits_key() | none
}.
-type key() ::
    up
    | down
    | page_up
    | page_down
    | half_up
    | half_down
    | line_up
    | line_down
    | top
    | bottom
    | enter
    | tab
    | backspace
    | esc
    | stop
    | {char, char()}
    | {paste, binary()}.
-type action() ::
    {start, shikisha_fleet:opts()}
    | {send, id(), binary()}
    | {allow, id(), binary()}
    | {answer, id(), binary(), #{binary() => binary()}}
    | {deny, id(), binary()}
    | {deny, id(), binary(), binary()}
    | {mode, id(), binary()}
    | {title, id(), binary()}
    | {renew, id()}
    | {fresh, id()}
    | {interrupt, id()}
    | {close, id()}
    | {flow, #{cwd => binary(), task => binary(), from => id()}}
    | {decide, pos_integer(), shikisha_flow:decision()}
    | {build, pos_integer()}
    | quit.
%% `log` holds the lines from `first` on, the oldest first.
-type view() :: #{
    sessions := [shikisha_session:info()],
    log := [entry()],
    first => non_neg_integer(),
    free_mb := non_neg_integer() | undefined,
    now := integer(),
    flows => [term()],
    file => {pos_integer(), binary(), term()}
}.
-type sgr() ::
    bold
    | dim
    | italic
    | underline
    | strike
    | reverse
    | red
    | green
    | yellow
    | blue
    | magenta
    | cyan
    | accent
    | tan
    | ember
    | glow
    | violet
    | lilac
    | sky
    | shade.
-type span() :: {[sgr()], binary()}.
-type line() :: [span()].
%% A line of a log. A prompt starts a turn; a detail is what a tool gave back,
%% shown when details are; `said` is what the agent says to the operator.
-type entry() :: line() | {prompt | detail | said, line()}.

%% The log of one session as a console keeps it: the number of its oldest
%% line, and the lines from there on.
-type kept() :: {id(), non_neg_integer(), [entry()]} | none.

-export_type([
    ui/0, scroll/0, kept/0, entry/0, key/0, action/0, view/0, sgr/0, span/0, line/0, waiting/0
]).

%% Control characters, the line separators, and the bidi controls that can
%% reorder what is shown. Each is written as a blank.
-define(UNSAFE,
    ~B"[\x00-\x1f\x7f\x{80}-\x{9f}\x{61c}\x{200e}\x{200f}\x{2028}-\x{202e}\x{2066}-\x{2069}]"
).
%% What shows nothing and would ride along in what is copied: every format
%% and default ignorable character but ZWJ and the two selectors that pick
%% text or emoji. Each is left out.
-define(SILENT, ~B"(?![\x{200d}\x{fe0e}\x{fe0f}])[\p{Cf}\p{DI}]").
%% ZWJ and those two selectors where no emoji or keycap is built: after a
%% digit, # or * unless it starts a keycap, after anything else that is not
%% an emoji, and past two in a row. Each is left out.
-define(JOINERS,
    ~B"(?<=[0-9#*])(?!\x{fe0f}\x{20e3})[\x{200d}\x{fe0e}\x{fe0f}]+|(?<![\p{ExtPict}\x{1f3fb}-\x{1f3ff}0-9#*\x{200d}\x{fe0e}\x{fe0f}])[\x{200d}\x{fe0e}\x{fe0f}]+|(?<=[\x{200d}\x{fe0e}\x{fe0f}]{2})[\x{200d}\x{fe0e}\x{fe0f}]+"
).
%% What `safe/1` takes out: every control and format character, and the line
%% and paragraph separators. A frame keeps the format characters that join an
%% emoji, a line for a script does not need them.
-define(HIDDEN, ~B"[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]").
-define(LINE_MAX, 2000).
-define(SEARCH_MAX, 512).
%% Thirty-two or more characters in a row that show as nothing: spaces of any
%% kind, tabs, and the letters that are drawn blank.
-define(BLANKS, ~B"[\p{Zs}\t\x{115F}\x{1160}\x{2800}\x{3164}\x{FFA0}]{32,}").
-define(INPUT_MAX, 100000).
-define(PASTE_START, "\e[200~").
-define(PASTE_END, "\e[201~").
-define(HINTS,
    ~"n new · i message · a allow · d/D deny · m mode · c interrupt · x close · o scrollback · ? keys · q detach"
).
-define(KEYS, [
    {~"up down j k", ~"select a session"},
    {~"tab", ~"jump to the next session that waits on you"},
    {~"n", ~"new session: directory, then a first prompt; tab picks the agent or a conductor"},
    {~"f  h  w", ~"new flow; h hands this session's talk to a flow; w what waits on you"},
    {~"i enter", ~"write a message; alt+enter adds a line"},
    {~"a  d  D", ~"allow or deny the oldest permission request; D says why"},
    {~"v", ~"read the whole request before you answer"},
    {~"m", ~"switch the permission mode: ask, edits, auto, plan"},
    {~"c  C  F", ~"interrupt the turn; C renews a spent budget; F starts over"},
    {~"r  x", ~"rename the session; x closes it and stops its claude"},
    {~"o", ~"the whole log in the terminal's own scrollback, to search and copy"},
    {~"pgup pgdn", ~"scroll a page; ctrl+u ctrl+d half of one, shift+up down a row"},
    {~"g G", ~"the oldest line, the newest; G and end follow what arrives"},
    {~"{  }", ~"the prompt before, the one after"},
    {~"t", ~"show or hide what the tools gave back"},
    {~"z", ~"the log on the whole screen; up down then scroll it a row"},
    {~"/", ~"search the log; [ older match, ] newer, esc clears"},
    {~"b  q", ~"bell on or off; q detaches, the sessions keep running"},
    {~"?", ~"this list"}
]).

-spec new(binary(), binary()) -> ui().
new(Cwd, Home) ->
    #{
        selected => undefined,
        mode => normal,
        scroll => follow,
        move => 0,
        hop => 0,
        details => false,
        zoom => false,
        height => 20,
        places => #{},
        note => ~"",
        cwd => Cwd,
        home => Home,
        bell => true,
        agent => claude,
        find => none,
        page => none,
        beat => 0,
        inbox => [],
        pick => none,
        files => []
    }.

%% Returns the keys and what is left of a paste whose end has not been read
%% yet. The caller puts that in front of the next bytes it reads.
-spec keys(binary()) -> {[key()], binary()}.
keys(Typed) ->
    keys(Typed, []).

keys(<<?PASTE_START, Rest/binary>> = Typed, Keys) ->
    case binary:split(Rest, <<?PASTE_END>>) of
        [Pasted, After] -> keys(After, [{paste, pasted(Pasted)} | Keys]);
        [_Unfinished] -> {lists:reverse(Keys), Typed}
    end;
%% The start of a paste cut off by the end of a read waits for the rest.
keys(Partial, Keys) when
    Partial =:= ~"\e["; Partial =:= ~"\e[2"; Partial =:= ~"\e[20"; Partial =:= ~"\e[200"
->
    {lists:reverse(Keys), Partial};
keys(<<"\e[A", Rest/binary>>, Keys) ->
    keys(Rest, [up | Keys]);
keys(<<"\e[B", Rest/binary>>, Keys) ->
    keys(Rest, [down | Keys]);
keys(<<"\e[5~", Rest/binary>>, Keys) ->
    keys(Rest, [page_up | Keys]);
keys(<<"\e[6~", Rest/binary>>, Keys) ->
    keys(Rest, [page_down | Keys]);
keys(<<"\e[1;2A", Rest/binary>>, Keys) ->
    keys(Rest, [line_up | Keys]);
keys(<<"\e[1;2B", Rest/binary>>, Keys) ->
    keys(Rest, [line_down | Keys]);
keys(<<Home:3/binary, Rest/binary>>, Keys) when
    Home =:= ~"\e[H"; Home =:= ~"\eOH"
->
    keys(Rest, [top | Keys]);
keys(<<End:3/binary, Rest/binary>>, Keys) when
    End =:= ~"\e[F"; End =:= ~"\eOF"
->
    keys(Rest, [bottom | Keys]);
keys(<<Home:4/binary, Rest/binary>>, Keys) when
    Home =:= ~"\e[1~"; Home =:= ~"\e[7~"
->
    keys(Rest, [top | Keys]);
keys(<<End:4/binary, Rest/binary>>, Keys) when
    End =:= ~"\e[4~"; End =:= ~"\e[8~"
->
    keys(Rest, [bottom | Keys]);
keys(<<"\e[", Rest/binary>>, Keys) ->
    keys(sequence(Rest), Keys);
keys(<<"\e\r", Rest/binary>>, Keys) ->
    keys(Rest, [{paste, ~"\n"} | Keys]);
keys(<<"\e", Rest/binary>>, Keys) ->
    keys(Rest, [esc | Keys]);
keys(<<"\r", Rest/binary>>, Keys) ->
    keys(Rest, [enter | Keys]);
keys(<<"\n", Rest/binary>>, Keys) ->
    keys(Rest, [enter | Keys]);
keys(<<"\t", Rest/binary>>, Keys) ->
    keys(Rest, [tab | Keys]);
keys(<<127, Rest/binary>>, Keys) ->
    keys(Rest, [backspace | Keys]);
keys(<<8, Rest/binary>>, Keys) ->
    keys(Rest, [backspace | Keys]);
keys(<<3, Rest/binary>>, Keys) ->
    keys(Rest, [stop | Keys]);
keys(<<4, Rest/binary>>, Keys) ->
    keys(Rest, [half_down | Keys]);
keys(<<21, Rest/binary>>, Keys) ->
    keys(Rest, [half_up | Keys]);
keys(<<Char/utf8, Rest/binary>>, Keys) when Char >= 32 -> keys(Rest, [{char, Char} | Keys]);
keys(<<_, Rest/binary>>, Keys) ->
    keys(Rest, Keys);
keys(<<>>, Keys) ->
    {lists:reverse(Keys), <<>>}.

%% A paste is text, never keys: line ends become \n and every other control
%% character is dropped, so nothing in it can act on a session.
pasted(Bytes) ->
    Lines = binary:replace(Bytes, [~"\r\n", ~"\r"], ~"\n", [global]),
    Spaced = binary:replace(Lines, ~"\t", ~" ", [global]),
    <<
        <<Char/utf8>>
     || <<Char/utf8>> <= valid(Spaced), Char >= 32 orelse Char =:= $\n, Char =/= 127
    >>.

valid(Bytes) ->
    case unicode:characters_to_binary(Bytes) of
        Bytes -> Bytes;
        _ -> <<>>
    end.

%% Only parameter and intermediate bytes go on with a sequence: anything
%% else ends it, so an Esc in it starts what comes next, such as a paste.
sequence(<<Byte, Rest/binary>>) when Byte >= 16#20, Byte =< 16#3F -> sequence(Rest);
sequence(<<Final, Rest/binary>>) when Final >= 16#40, Final =< 16#7E -> Rest;
sequence(Rest) -> Rest.

-spec settle(ui(), [shikisha_session:info()]) -> ui().
settle(#{selected := Selected, places := Places} = Seen, Sessions) ->
    Ids = [Id || #{id := Id} <- Sessions],
    Ui = Seen#{places := maps:with(Ids, Places)},
    case {lists:member(Selected, Ids), Ids} of
        {true, _} -> viewing(Ui, Sessions);
        {false, [First | _]} -> viewing(chosen(First, Ui), Sessions);
        {false, []} -> viewing(chosen(undefined, Ui), Sessions)
    end.

%% The view is of one request. When that one is answered or withdrawn the
%% view closes, also when another request waits behind it: what `a` allows is
%% what was read.
viewing(#{mode := {view, Request, _}} = Ui, Sessions) ->
    case pending(Ui, Sessions) of
        [#{id := Request}] -> Ui;
        _ -> Ui#{mode := normal, page := none, note := ~"the request you were reading is gone"}
    end;
viewing(#{mode := {input, {answer, Request, _, _}, _}} = Ui, Sessions) ->
    case pending(Ui, Sessions) of
        [#{id := Request}] -> Ui#{page := none};
        _ -> Ui#{mode := normal, page := none, note := ~"the questions you were answering are gone"}
    end;
viewing(#{mode := {flow, _, _, _}} = Ui, _Sessions) ->
    Ui;
viewing(Ui, _Sessions) ->
    Ui#{page := none}.

%% Selects a session, as when one was just started.
-spec select(id(), ui()) -> ui().
select(Id, Ui) ->
    chosen(Id, Ui).

%% Another session is another log: it is read where it was left, a search
%% starts over at its newest match, and a request that was being read is not
%% this session's.
chosen(Id, #{mode := {view, _, _}} = Ui) ->
    chosen(Id, Ui#{mode := normal});
chosen(Id, #{selected := Selected, scroll := Scroll, places := Places, find := Find} = Ui) ->
    Left =
        case Scroll of
            {at, _, _} when is_integer(Selected) -> Places#{Selected => Scroll};
            _ -> maps:remove(Selected, Places)
        end,
    Ui#{
        selected := Id,
        scroll := maps:get(Id, Left, follow),
        move := 0,
        hop := 0,
        places := Left,
        find := again(Find)
    }.

again(none) -> none;
again(Find) -> maps:remove(old, Find#{at := 1, jump := true}).

pending(#{selected := Selected}, Sessions) ->
    [Request || #{id := Id, pending := [Request | _]} <- Sessions, Id =:= Selected].

%% What only the frame's size and the log can settle, before a frame is drawn:
%% where a search stands, where the log is read and how far a request can be
%% scrolled.
-spec seek(ui(), view(), {pos_integer(), pos_integer()}) -> ui().
seek(Ui, View, Size) ->
    sought(boxed(Ui, View), View, Size).

%% The inbox as the frame shows it. The picked entry stays picked while it
%% waits; when it is gone the first one is picked.
boxed(#{pick := Pick} = Ui, View) ->
    Entries = entries(View),
    Keys = [Key || #{key := Key} <- Entries],
    Picked =
        case {lists:member(Pick, Keys), Keys} of
            {true, _} -> Pick;
            {false, [First | _]} -> First;
            {false, []} -> none
        end,
    Ui#{inbox := Entries, pick := Picked}.

%% What waits on the operator in a daemon's `status`: requests and finished
%% turns, the oldest first, then the flows at their gate and those waiting
%% for a session. A request of a flow's session says
%% whose it is; a turn a flow's session finished is the flow's to read, not
%% the operator's. What a daemon sends is matched field by field.
-spec entries(#{sessions := [shikisha_session:info()], flows => [term()], atom() => term()}) ->
    [waiting()].
entries(#{sessions := Sessions} = View) ->
    Flows = flows(View),
    Roles = roles(Flows),
    Asked = [
        {Since, #{
            key => {request, Id},
            text => format("~b asks~ts: ~ts ~ts", [Id, whose(Id, Roles), Tool, Summary]),
            where => Cwd
        }}
     || #{id := Id, state := awaiting_permission, since := Since, cwd := Cwd} = Info <- Sessions,
        [#{tool := Tool, summary := Summary} | _] <- [maps:get(pending, Info, [])],
        is_binary(Tool),
        is_binary(Summary)
    ],
    Turns = [
        {Since, #{key => {turn, Id}, text => format("~b finished its turn", [Id]), where => Cwd}}
     || #{id := Id, state := idle, since := Since, cwd := Cwd} = Info <- Sessions,
        waits(Info),
        operators(Info, Id, Roles)
    ],
    Gates = [
        #{
            key => {gate, Id},
            text => gate(Info),
            where => repo_of(Info, Cwd),
            files => names(Info),
            kind => landed(Info)
        }
     || #{id := Id, state := at_gate, cwd := Cwd} = Info <- Flows
    ],
    Slots = [
        #{key => {slot, Id}, text => slot(Info), where => Cwd, files => names(Info)}
     || #{id := Id, state := waiting, cwd := Cwd} = Info <- Flows
    ],
    [Entry || {_Since, Entry} <- lists:keysort(1, Asked ++ Turns)] ++ Gates ++ Slots.

repo_of(#{kind := conduct, proposal := #{repo := Repo}}, _Cwd) when is_binary(Repo) -> Repo;
repo_of(_Info, Cwd) -> Cwd.

%% A degraded fallback is never merged or approved from the screen, even when
%% an earlier pull request is still attached to it.
landed(#{fallback := quota}) ->
    manual;
landed(#{reason := Reason}) when
    Reason =:= quota_exhausted; Reason =:= stale_report; Reason =:= manual_review
->
    manual;
landed(#{pr := Pr}) when is_binary(Pr) -> landing;
landed(Info) ->
    gated(maps:get(kind, Info, plan)).

gated(build) -> build;
gated(task) -> task;
gated(conduct) -> conduct;
gated(_Kind) -> plan.

flows(View) ->
    [
        Flow
     || #{id := Id, cwd := Cwd} = Flow <- maps:get(flows, View, []),
        is_integer(Id),
        Id > 0,
        is_binary(Cwd)
    ].

%% A session waits on the operator unless it is a flow's and only finished
%% a turn: the flow reads that.
operators(#{state := idle}, Id, Roles) -> not is_map_key(Id, Roles);
operators(_Info, _Id, _Roles) -> true.

flowing(#{inbox := Entries}) ->
    length([Key || #{key := {Kind, _} = Key} <- Entries, Kind =:= gate orelse Kind =:= slot]).

%% The flow and role of each session a flow opened. A conductor's session
%% is not counted: it talks with the operator, who answers its turns.
roles(Flows) ->
    #{
        Session => {Id, Role}
     || #{id := Id, sessions := Sessions} = Flow <- Flows,
        maps:get(kind, Flow, plan) =/= conduct,
        is_map(Sessions),
        Role := Session <- Sessions,
        is_integer(Session),
        Role =:= author orelse Role =:= reviewer
    }.

whose(Session, Roles) ->
    case Roles of
        #{Session := {Flow, Role}} -> format(" for flow ~b (~ts)", [Flow, Role]);
        #{} -> <<>>
    end.

slot(#{id := Id} = Info) ->
    Why =
        case maps:get(reason, Info, none) of
            low_memory -> ~"memory is short";
            _ -> ~"all sessions are taken"
        end,
    format("flow ~b waits for a session: ~ts, close one to go on", [Id, Why]).

names(#{files := Files}) when is_list(Files) -> [Name || Name <- Files, is_binary(Name)];
names(_Info) -> [].

gate(#{id := Id, fallback := quota} = Info) ->
    manual_gate(Id, Info);
gate(#{id := Id, reason := Reason} = Info) when
    Reason =:= quota_exhausted; Reason =:= stale_report; Reason =:= manual_review
->
    manual_gate(Id, Info);
gate(#{id := Id, kind := conduct, proposal := #{kind := Kind, title := Title}} = Info) when
    is_atom(Kind), is_binary(Title)
->
    format("flow ~b proposes a ~ts~ts: ~ts~ts", [Id, Kind, in_repo(Info), Title, proposing(Info)]);
gate(#{id := Id} = Info) ->
    Kind =
        case maps:get(kind, Info, plan) of
            build -> ~"build";
            task -> ~"task";
            _ -> ~"plan"
        end,
    Reason =
        case maps:get(reason, Info, none) of
            accepted -> ~"the reviewer accepted it";
            ready -> ~"the author is done";
            green -> ~"its checks passed";
            no_checks -> ~"no check reported";
            red -> ~"a check failed";
            conflict -> ~"it does not merge cleanly";
            merge_failed -> ~"gh could not merge it";
            unwatched -> ~"gh gave no answer";
            no_changes -> ~"the author changed nothing";
            push_failed -> ~"the push or the pull request failed";
            commit_failed -> ~"the author's changes could not be committed";
            round_limit -> ~"out of rounds";
            Other when is_atom(Other) -> atom_to_binary(Other);
            _ -> ~"-"
        end,
    Round =
        case maps:get(round, Info, 1) of
            Number when is_integer(Number) -> Number;
            _ -> 1
        end,
    format("flow ~b at its gate: ~ts, ~ts, round ~b~ts~ts", [
        Id, Kind, Reason, Round, spent(Info), pulled(Info)
    ]).

manual_gate(Id, Info) ->
    Reason =
        case maps:get(reason, Info, none) of
            quota_exhausted -> ~"provider quota is exhausted";
            stale_report -> ~"the fallback left its report unchanged";
            _ -> ~"Mistral wrote and reviewed it, so review is degraded"
        end,
    format("flow ~b needs manual review and shipping: ~ts~ts", [Id, Reason, pulled(Info)]).

pulled(#{pr := Pr}) when is_binary(Pr) -> [~" · ", Pr];
pulled(Info) -> pairing(Info).

%% The repository a proposal is for, from the conductor's directory, where
%% it is not that directory.
in_repo(#{cwd := Cwd, proposal := #{repo := Repo}}) when
    is_binary(Cwd), is_binary(Repo), Repo =/= Cwd
->
    Prefix = <<Cwd/binary, "/">>,
    case binary:longest_common_prefix([Repo, Prefix]) =:= byte_size(Prefix) of
        true ->
            [~" in ", binary:part(Repo, byte_size(Prefix), byte_size(Repo) - byte_size(Prefix))];
        false ->
            [~" in ", Repo]
    end;
in_repo(_Info) ->
    <<>>.

%% The size and the models of the build a plan would start, or of the build
%% itself, where the daemon says.
pairing(#{kind := plan, size := Size, builds := #{author := Author, reviewer := Reviewer}}) ->
    paired(~"builds ", Size, played(Author), played(Reviewer));
pairing(#{kind := build, size := Size, author := Author, reviewer := Reviewer, models := Models}) when
    is_map(Models)
->
    paired(
        <<>>,
        Size,
        played(#{agent => Author, model => maps:get(author, Models, <<>>)}),
        played(#{agent => Reviewer, model => maps:get(reviewer, Models, <<>>)})
    );
pairing(#{kind := task, size := Size, author := Author, models := Models}) when is_map(Models) ->
    alone(Size, played(#{agent => Author, model => maps:get(author, Models, <<>>)}));
pairing(_Info) ->
    <<>>.

%% The roles of the flow a conductor's proposal would start.
proposing(#{
    proposal := #{kind := plan}, builds := #{author := Author, reviewer := Reviewer}
}) ->
    case {played(Author), played(Reviewer)} of
        {{ok, Writes}, {ok, Reviews}} ->
            format(" · ~ts writes the plan, ~ts reviews", [Writes, Reviews]);
        _ ->
            <<>>
    end;
proposing(#{proposal := #{kind := task}, size := Size, builds := #{author := Author}}) ->
    alone(Size, played(Author));
proposing(#{size := Size, builds := #{author := Author, reviewer := Reviewer}}) ->
    paired(<<>>, Size, played(Author), played(Reviewer));
proposing(_Info) ->
    <<>>.

paired(Lead, Size, {ok, Author}, {ok, Reviewer}) ->
    format(" · ~ts~ts: ~ts writes, ~ts reviews", [Lead, named(Size), Author, Reviewer]);
paired(_Lead, _Size, _Author, _Reviewer) ->
    <<>>.

alone(Size, {ok, Author}) ->
    format(" · ~ts: ~ts writes, no reviewer", [named(Size), Author]);
alone(_Size, error) ->
    <<>>.

named(Size) ->
    case shikisha_config:sized(Size) of
        {ok, Given} -> atom_to_binary(Given);
        error -> ~"medium"
    end.

played(#{agent := Name, model := Model}) when is_binary(Model) ->
    case shikisha_driver:agent(Name) of
        {ok, Agent} when is_atom(Name) ->
            {ok, shikisha_config:shown(#{agent => Agent, model => Model})};
        _ ->
            error
    end;
played(_Role) ->
    error.

%% What the flow has taken so far, when the daemon says.
spent(#{turns := Turns, cost := Cost, seconds := Seconds} = Info) when
    is_integer(Turns), Turns >= 0, is_number(Cost), Cost >= 0, is_integer(Seconds), Seconds >= 0
->
    format(", ~b turns, ~ts tokens, $~.2f, ~ts", [
        Turns, kilo(maps:get(tokens, Info, 0)), float(Cost), took(Seconds)
    ]);
spent(_Info) ->
    <<>>.

%% A count of tokens as a person reads it: 950, 12k, 3.4M.
-spec kilo(term()) -> binary().
kilo(Count) when is_integer(Count), Count >= 0, Count < 1000 -> integer_to_binary(Count);
kilo(Count) when is_integer(Count), Count >= 0, Count < 1000000 -> format("~bk", [Count div 1000]);
kilo(Count) when is_integer(Count), Count >= 0 -> format("~.1fM", [Count / 1000000]);
kilo(_Count) -> ~"-".

took(Seconds) when Seconds < 60 -> format("~bs", [Seconds]);
took(Seconds) when Seconds < 3600 -> format("~bm", [Seconds div 60]);
took(Seconds) -> format("~bh~2..0bm", [Seconds div 3600, Seconds rem 3600 div 60]).

%% How many things wait on the operator.
-spec waiting(ui()) -> non_neg_integer().
waiting(#{inbox := Entries}) ->
    length(Entries).

sought(#{mode := {flow, Id, Name, Scroll}} = Ui, #{sessions := Sessions} = View, {Cols, Rows}) ->
    {_Room, Body} = layout(Ui, Sessions, Rows),
    Files =
        case [names(Info) || #{id := Flow} = Info <- maps:get(flows, View, []), Flow =:= Id] of
            [Given] -> Given;
            [] -> maps:get(files, Ui)
        end,
    Paged = read_page(Ui#{height := most(1, Body), files := Files}, View, most(2, Cols)),
    Paged#{mode := {flow, Id, Name, least(Scroll, most(0, length(page(Paged)) - Body))}};
sought(#{mode := {view, Request, Scroll}} = Ui, #{sessions := Sessions}, {Cols, Rows}) ->
    {_Room, Body} = layout(Ui, Sessions, Rows),
    Paged = paged(Ui#{height := most(1, Body)}, Sessions, most(2, Cols)),
    Paged#{mode := {view, Request, least(Scroll, most(0, length(page(Paged)) - Body))}};
sought(Ui, #{sessions := Sessions} = View, {Cols, Rows}) ->
    {_Room, Body} = layout(Ui, Sessions, Rows),
    Found = found(Ui#{height := most(1, Body)}, View, most(2, Cols)),
    Log = log(Found, View, most(2, Cols)),
    placed(lined(Found, Log), Log, Body).

%% The log as it is read: the lines that are shown, by their place among them
%% from 0, and the number each has in the log. A place is kept as a number, so
%% that lines shown or hidden do not move it. The rows a line takes are counted
%% only for the lines that are looked at.
log(#{details := Details}, #{log := Entries} = View, Cols) ->
    First = maps:get(first, View, 0),
    Shown = visible(Entries, First, Details),
    #{
        first => 0,
        oldest => First,
        ends => First + length(Entries),
        last => length(Shown) - 1,
        lines => list_to_tuple(shaded(Shown, text)),
        numbers => list_to_tuple([Number || {Number, _, _} <- Shown]),
        prompts => starts(Shown, 0, text),
        cols => Cols
    }.

-spec visible([entry()], non_neg_integer(), boolean()) ->
    [{non_neg_integer(), text | prompt | detail | said, line()}].
visible([Entry | Entries], Number, Details) ->
    case kind(Entry) of
        {detail, _} when not Details -> visible(Entries, Number + 1, Details);
        {Kind, Line} -> [{Number, Kind, Line} | visible(Entries, Number + 1, Details)]
    end;
visible([], _Number, _Details) ->
    [].

%% Where each prompt starts: the lines of one prompt follow each other.
starts([{_, prompt, _} | Shown], At, Before) when Before =/= prompt ->
    [At | starts(Shown, At + 1, prompt)];
starts([{_, Kind, _} | Shown], At, _Before) ->
    starts(Shown, At + 1, Kind);
starts([], _At, _Before) ->
    [].

%% What the operator wrote is drawn on a band of its own, to be found among
%% what the agent wrote. What the agent says starts with a mark and the rest
%% of it is set under it, to be told from the tools it ran.
shaded([{_, Kind, Line} | Shown], Before) ->
    [shaded(Kind, Before, Line) | shaded(Shown, Kind)];
shaded([], _Before) ->
    [].

shaded(prompt, _Before, Line) -> [{[shade | Style], Text} || {Style, Text} <- Line];
shaded(said, said, Line) -> [{[], ~"  "} | Line];
shaded(said, _Before, Line) -> [{[bold, accent], ~"✦ "} | Line];
shaded(_Kind, _Before, Line) -> Line.

-spec kind(entry()) -> {text | prompt | detail | said, line()}.
kind({prompt, Line}) -> {prompt, Line};
kind({said, Line}) -> {said, Line};
kind({detail, Line}) -> {detail, Line};
kind(Line) -> {text, Line}.

line(#{lines := Lines}, At) ->
    element(At + 1, Lines).

height(#{cols := Cols} = Log, At) ->
    length(wrap(shown(line(Log, At)), Cols)).

number(#{numbers := Numbers}, At) ->
    element(At + 1, Numbers).

%% The place of the last line shown whose number is at most `Number`: a line
%% that is hidden is read at the one shown before it.
at(Number, #{numbers := Numbers}) ->
    most(0, at(Number, Numbers, 1, tuple_size(Numbers)) - 1).

at(Number, Numbers, Low, High) when Low =< High ->
    Middle = (Low + High) div 2,
    case element(Middle, Numbers) of
        Here when Here =< Number -> most(Middle, at(Number, Numbers, Middle + 1, High));
        _ -> at(Number, Numbers, Low, Middle - 1)
    end;
at(_Number, _Numbers, _Low, _High) ->
    0.

%% A search looks at every line, the details that are hidden too. A match
%% that is jumped to in a detail shows the details.
found(#{find := #{text := Text, at := At, jump := Jump} = Find} = Ui, View, Cols) ->
    #{lines := Lines, last := Last} = Every = log(Ui#{details := true}, View, Cols),
    case hits(lists:reverse(tuple_to_list(Lines)), pattern(Text), 0) of
        [] ->
            Ui#{
                find := maps:remove(old, Find#{
                    at := 1, count := 0, line := undefined, jump := false
                })
            };
        Hits ->
            Numbered = [number(Every, Last - Hit) || Hit <- Hits],
            Now = most(1, least(length(Hits), stood(Jump, At, Find, Numbered))),
            Number = number(Every, Last - nth(Now, Hits)),
            Found = Ui#{
                find := Find#{at := Now, count := length(Hits), jump := false, old => Number}
            },
            case Jump of
                true -> jumped(Found#{details := shows(Number, Ui, View)}, Number);
                false -> Found
            end
    end;
found(Ui, _View, _Cols) ->
    Ui.

shows(_Number, #{details := true}, _View) ->
    true;
shows(Number, _Ui, #{log := Entries} = View) ->
    case lists:nthtail(Number - maps:get(first, View, 0), Entries) of
        [{detail, _} | _] -> true;
        _ -> false
    end.

%% The match that is marked, by its place from the bottom among the lines
%% shown, when it is shown.
lined(#{find := #{old := Number} = Find} = Ui, #{last := Last} = Log) when Last >= 0 ->
    At = at(Number, Log),
    case number(Log, At) of
        Number -> Ui#{find := Find#{line := Last - At}};
        _ -> Ui#{find := Find#{line := undefined}}
    end;
lined(#{find := #{} = Find} = Ui, _Log) ->
    Ui#{find := Find#{line := undefined}};
lined(Ui, _Log) ->
    Ui.

%% A match that is jumped to is shown in the middle of the body.
jumped(#{height := Body} = Ui, Number) ->
    Ui#{scroll := {at, Number, 0}, move := -(Body div 2)}.

%% Settles where the log is read: a move the keys asked for is made in rows,
%% never past the oldest row or the newest, and reading the newest row is
%% following it.
placed(#{scroll := Scroll, move := Move, hop := Hop} = Ui, #{last := Last} = Log, Body) ->
    case Last < 0 of
        true ->
            Ui#{scroll := follow, move := 0, hop := 0};
        false ->
            Start =
                case Scroll of
                    {at, Number, Skip} when Number =< element(Last + 1, map_get(numbers, Log)) ->
                        held(at(Number, Log), Number, Skip, Log);
                    top ->
                        topmost(Log, Body);
                    _ ->
                        {Last, 0}
                end,
            Hopped = hopped(Hop, Start, Log, Body),
            Place = roof(moved(Hopped, Move, Log), Log, Body),
            Still = Move =:= 0 andalso Hop =:= 0 andalso Start =:= Place,
            Ui#{scroll := stays(Scroll, Still, Place, Log), move := 0, hop := 0}
    end.

%% A place on a line that is hidden stays on that line until a key moves it,
%% so that details hidden and shown again come back to where they were read.
stays({at, Number, _} = Scroll, true, {At, _} = Place, #{oldest := Oldest, ends := Ends} = Log) when
    Number >= Oldest, Number < Ends
->
    case number(Log, At) of
        Number -> anchor(Place, Log);
        _ -> Scroll
    end;
stays(_Scroll, _Still, Place, Log) ->
    anchor(Place, Log).

%% A place keeps its rows only on the line it was on, and no more of them than
%% the line has at this width.
held(At, Number, Skip, Log) ->
    case number(Log, At) of
        Number -> {At, least(Skip, height(Log, At) - 1)};
        _ -> {At, 0}
    end.

anchor({Last, 0}, #{last := Last}) -> follow;
anchor({At, Skip}, Log) -> {at, number(Log, At), Skip}.

%% `{` and `}`: the prompt before or after the one at the top of the body, at
%% the top. Past the last prompt is the end.
%% A prompt whose first rows are above the body is before it.
hopped(0, Place, _Log, _Body) ->
    Place;
hopped(Hop, Place, #{prompts := Prompts, last := Last} = Log, Body) ->
    {Top, Cut} = top(Place, Log, Body),
    Before = [At || At <- Prompts, At < Top orelse (Cut andalso At =:= Top)],
    case {Hop < 0, Before, [At || At <- Prompts, At > Top]} of
        {true, [_ | _], _} -> hopped(Hop + 1, from(lists:last(Before), Log, Body), Log, Body);
        {true, [], _} -> topmost(Log, Body);
        {false, _, [After | _]} -> hopped(Hop - 1, from(After, Log, Body), Log, Body);
        {false, _, []} -> {Last, 0}
    end.

%% The line at the top row of the body, and whether rows of it are above.
top({At, Skip}, Log, Body) ->
    top(At, Log, Body + Skip, 0).

top(At, Log, Need, Rows) when At > 0 ->
    case Rows + height(Log, At) of
        Enough when Enough >= Need -> {At, Enough > Need};
        Short -> top(At - 1, Log, Need, Short)
    end;
top(_At, Log, Need, Rows) ->
    {0, Rows + height(Log, 0) > Need}.

%% Up is positive: `Skip` rows of the line at `At` are below the body.
moved({At, Skip}, Move, Log) when Move > 0 ->
    Rows = height(Log, At),
    case Skip + Move of
        Over when Over >= Rows, At > 0 -> moved({At - 1, 0}, Over - Rows, Log);
        Over -> {At, least(Over, Rows - 1)}
    end;
moved({At, Skip}, Move, #{last := Last} = Log) when Move < 0 ->
    case Skip + Move of
        Under when Under < 0, At < Last ->
            moved({At + 1, height(Log, At + 1) - 1}, Under + 1, Log);
        Under ->
            {At, most(0, Under)}
    end;
%% A wider frame wraps a line into fewer rows than it was scrolled through.
moved({At, Skip}, _Move, Log) ->
    {At, least(Skip, height(Log, At) - 1)}.

%% The body is never scrolled so far up that rows above the oldest one would
%% show.
roof({At, Skip} = Place, Log, Body) ->
    case above(At, Log, Body + Skip, 0) >= Body + Skip of
        true -> Place;
        false -> topmost(Log, Body)
    end.

above(At, Log, Need, Rows) when At >= 0, Rows < Need ->
    above(At - 1, Log, Need, Rows + height(Log, At));
above(_At, _Log, _Need, Rows) ->
    Rows.

%% The place that shows the oldest row at the top of the body.
topmost(Log, Body) ->
    from(0, Log, Body).

%% The place that shows the line at `At` at the top of the body, or the end
%% when what follows it does not fill the body.
from(At, Log, Body) ->
    from(At, Log, Body, 0).

from(At, #{last := Last} = Log, Body, Rows) when At =< Last ->
    case Rows + height(Log, At) of
        Enough when Enough >= Body -> {At, Enough - Body};
        Short -> from(At + 1, Log, Body, Short)
    end;
from(_At, #{last := Last}, _Body, _Rows) ->
    {Last, 0}.

%% The number of the first line a console does not have of a session's log.
-spec since(id(), kept()) -> non_neg_integer().
since(Id, {Id, First, Lines}) -> First + length(Lines);
since(_Id, _Kept) -> 0.

%% What a console keeps after the session sent the lines from `from` on, when
%% it asked for those from `Since`. A reply from another `from` holds the whole
%% log, and the lines the session no longer keeps are dropped here too.
-spec kept(id(), kept(), non_neg_integer(), shikisha_session:tail() | {error, atom()}) -> kept().
kept(Id, Kept, Since, #{first := First, from := From, lines := New}) when
    is_integer(First), First >= 0, is_integer(From), From >= First, is_list(New)
->
    case Kept of
        {Id, Start, Had} when From =:= Since -> dropped(Id, Start, Had ++ New, First);
        _ -> {Id, From, New}
    end;
kept(_Id, _Kept, _Since, _Reply) ->
    none.

dropped(Id, Start, Lines, First) when First > Start, First - Start =< length(Lines) ->
    {Id, First, lists:nthtail(First - Start, Lines)};
dropped(Id, Start, Lines, _First) ->
    {Id, Start, Lines}.

%% Where the search stands among the matches. A line that arrives moves every
%% match one further from the newest, so between two steps of the operator the
%% match is found again by its number in the log.
stood(false, At, #{old := Old}, Numbered) ->
    case [Rank || {Rank, Number} <- lists:enumerate(Numbered), Number =:= Old] of
        [Rank] -> Rank;
        _ -> At
    end;
stood(_Jump, At, _Find, _Numbered) ->
    At.

%% lists:nth/2 is typed for any term; this keeps an index an integer.
-spec nth(pos_integer(), [non_neg_integer()]) -> non_neg_integer().
nth(1, [Hit | _]) -> Hit;
nth(Nth, [_ | Hits]) -> nth(Nth - 1, Hits).

hits([Line | Older], Pattern, Index) ->
    case hit(searched(Line), Pattern) of
        true -> [Index | hits(Older, Pattern, Index + 1)];
        false -> hits(Older, Pattern, Index + 1)
    end;
hits([], _Pattern, _Index) ->
    [].

hit(Line, Pattern) ->
    re:run(text(Line), Pattern, [{capture, none}]) =:= match.

%% A line as it is searched. Cutting and cleaning a line costs far more than
%% matching it, and what can be typed matches the same before and after, so
%% only a line long enough to be cut on screen is cut here.
searched(Line) ->
    case iolist_size([Text || {_, Text} <- Line]) =< ?LINE_MAX of
        true -> Line;
        false -> shown(Line)
    end.

%% The text as typed, matched without regard to case: everything that could
%% mean something in a pattern is escaped.
pattern(Text) ->
    Quoted = re:replace(Text, ~B"[^A-Za-z0-9 ]", ~B"\\&", [global, unicode, {return, binary}]),
    {ok, Pattern} = re:compile(Quoted, [caseless, unicode]),
    Pattern.

-spec key(key(), ui(), [shikisha_session:info()]) -> {ui(), [action()]}.
key(Key, #{mode := normal} = Ui, Sessions) ->
    normal(Key, Ui#{note := ~""}, Sessions);
key(_Key, #{mode := help} = Ui, _Sessions) ->
    {Ui#{mode := normal}, []};
key(_Key, #{mode := transcript} = Ui, _Sessions) ->
    {Ui#{mode := normal}, []};
key(Key, #{mode := inbox} = Ui, _Sessions) ->
    inbox(Key, Ui#{note := ~""});
key(Key, #{mode := {flow, Id, Name, Scroll}} = Ui, _Sessions) ->
    flow_view(Key, Id, Name, Scroll, Ui#{note := ~""});
key(Key, #{mode := {view, Request, Scroll}} = Ui, Sessions) ->
    case pending(Ui, Sessions) of
        [#{id := Request}] when Key =:= {char, $a}, is_integer(map_get(selected, Ui)) ->
            allow(map_get(selected, Ui), Request, Ui#{mode := normal, note := ~""}, Sessions);
        [#{id := Request}] ->
            view(Key, Request, Scroll, Ui#{note := ~""});
        _ ->
            {Ui#{mode := normal, note := ~"that request changed, read it again"}, []}
    end;
key(Key, #{mode := {input, Kind, Text}} = Ui, _Sessions) ->
    input(Key, Kind, Text, Ui).

%% With the list out of sight the arrows scroll the log, as does a wheel
%% that a terminal turns into them.
normal(up, #{zoom := true} = Ui, _Sessions) ->
    {scrolled(line_up, Ui), []};
normal(down, #{zoom := true} = Ui, _Sessions) ->
    {scrolled(line_down, Ui), []};
normal(up, Ui, Sessions) ->
    {step(-1, Ui, Sessions), []};
normal(down, Ui, Sessions) ->
    {step(1, Ui, Sessions), []};
normal({char, $k}, Ui, Sessions) ->
    {step(-1, Ui, Sessions), []};
normal({char, $j}, Ui, Sessions) ->
    {step(1, Ui, Sessions), []};
normal(tab, Ui, Sessions) ->
    {waiting(Ui, Sessions), []};
normal(Key, Ui, _Sessions) when
    Key =:= page_up;
    Key =:= page_down;
    Key =:= half_up;
    Key =:= half_down;
    Key =:= line_up;
    Key =:= line_down
->
    {scrolled(Key, Ui), []};
normal({char, $t}, #{details := Details} = Ui, _Sessions) ->
    {Ui#{details := not Details}, []};
normal({char, $z}, #{zoom := Zoom} = Ui, _Sessions) ->
    {Ui#{zoom := not Zoom}, []};
normal({char, ${}, #{hop := Hop} = Ui, _Sessions) ->
    {Ui#{hop := Hop - 1, move := 0}, []};
normal({char, $}}, #{hop := Hop} = Ui, _Sessions) ->
    {Ui#{hop := Hop + 1, move := 0}, []};
normal(Key, Ui, _Sessions) when Key =:= top; Key =:= {char, $g} ->
    {Ui#{scroll := top, move := 0, hop := 0}, []};
normal(Key, Ui, _Sessions) when Key =:= bottom; Key =:= {char, $G} ->
    {Ui#{scroll := follow, move := 0, hop := 0}, []};
normal({char, $n}, Ui, _Sessions) ->
    {Ui#{mode := {input, directory, ~""}, agent := claude}, []};
normal({char, $w}, Ui, _Sessions) ->
    {Ui#{mode := inbox}, []};
normal({char, $f}, Ui, _Sessions) ->
    {Ui#{mode := {input, flow_directory, ~""}}, []};
normal({char, $q}, Ui, _Sessions) ->
    {Ui, [quit]};
normal(stop, Ui, _Sessions) ->
    {Ui, [quit]};
normal({char, $?}, Ui, _Sessions) ->
    {Ui#{mode := help}, []};
normal({char, $b}, #{bell := true} = Ui, _Sessions) ->
    {Ui#{bell := false, note := ~"bell off"}, []};
normal({char, $b}, #{bell := false} = Ui, _Sessions) ->
    {Ui#{bell := true, note := ~"bell on"}, []};
normal(esc, Ui, _Sessions) ->
    {Ui#{find := none}, []};
normal({paste, _Text}, Ui, _Sessions) ->
    {Ui#{note := ~"paste ignored, press i to write a message first"}, []};
normal(_Key, #{selected := undefined} = Ui, _Sessions) ->
    {Ui, []};
normal(enter, Ui, _Sessions) ->
    {Ui#{mode := {input, message, ~""}}, []};
normal({char, $i}, Ui, _Sessions) ->
    {Ui#{mode := {input, message, ~""}}, []};
normal({char, $a}, #{selected := Id} = Ui, Sessions) ->
    asked(Ui, Sessions, fun(Request) -> allow(Id, Request, Ui, Sessions) end);
normal({char, $d}, #{selected := Id} = Ui, Sessions) ->
    asked(Ui, Sessions, fun(Request) -> {Ui, [{deny, Id, Request}]} end);
normal({char, $D}, Ui, Sessions) ->
    asked(Ui, Sessions, fun(Request) -> {Ui#{mode := {input, {reason, Request}, ~""}}, []} end);
normal({char, $v}, Ui, Sessions) ->
    asked(Ui, Sessions, fun(Request) -> {Ui#{mode := {view, Request, 0}}, []} end);
normal({char, $m}, #{selected := Id} = Ui, Sessions) ->
    {Ui, [
        {mode, Id, next(Mode, Modes)}
     || #{id := Other, mode := Mode} = Info <- Sessions,
        Other =:= Id,
        [_ | _] = Modes <- [shikisha_driver:modes(maps:get(agent, Info, claude))]
    ]};
normal({char, $C}, #{selected := Id} = Ui, _Sessions) ->
    {Ui, [{renew, Id}]};
normal({char, $F}, #{selected := Id} = Ui, _Sessions) ->
    {Ui, [{fresh, Id}]};
normal({char, $c}, #{selected := Id} = Ui, _Sessions) ->
    {Ui, [{interrupt, Id}]};
normal({char, $r}, #{selected := Id} = Ui, Sessions) ->
    Title = hd([T || #{id := Other, title := T} <- Sessions, Other =:= Id] ++ [~""]),
    {Ui#{mode := {input, title, Title}}, []};
normal({char, $o}, Ui, _Sessions) ->
    {Ui#{mode := transcript}, []};
normal({char, $h}, #{selected := Id} = Ui, _Sessions) ->
    {Ui, [{flow, #{from => Id}}]};
normal({char, $x}, #{selected := Id} = Ui, _Sessions) ->
    {Ui, [{close, Id}]};
normal({char, $/}, Ui, _Sessions) ->
    {Ui#{mode := {input, search, ~""}}, []};
normal({char, $[}, Ui, _Sessions) ->
    {match(1, Ui), []};
normal({char, $]}, Ui, _Sessions) ->
    {match(-1, Ui), []};
normal(_Key, Ui, _Sessions) ->
    {Ui, []}.

%% A move of the log waits for `seek/3`, which knows its lines and widths.
scrolled(Key, #{move := Move} = Ui) ->
    Ui#{move := Move + rows(Key, Ui)}.

%% How many rows a key moves, up positive. A page keeps two rows of the last
%% one in sight.
rows(Key, #{height := Body}) when Key =:= page_up; Key =:= page_down ->
    sign(Key) * most(1, Body - 2);
rows(Key, #{height := Body}) when Key =:= half_up; Key =:= half_down ->
    sign(Key) * most(1, Body div 2);
rows(Key, _Ui) ->
    sign(Key).

sign(Key) when Key =:= page_up; Key =:= half_up; Key =:= line_up -> 1;
sign(_Key) -> -1.

%% An answer carries the id of the request it is for, the one the footer
%% shows when the key is pressed. The daemon refuses it for any other.
asked(Ui, Sessions, Answer) ->
    case pending(Ui, Sessions) of
        [#{id := Request}] when is_binary(Request) -> Answer(Request);
        _ -> {Ui#{note := reason(nothing_pending)}, []}
    end.

%% A request that asks questions is allowed with answers: `a` asks the
%% operator each one in turn. Any other request is allowed as it is.
allow(Id, Request, Ui, Sessions) ->
    case questions(Ui, Sessions) of
        [_ | _] = Questions -> {Ui#{mode := {input, {answer, Request, Questions, #{}}, ~""}}, []};
        none -> {Ui, [{allow, Id, Request}]}
    end.

questions(Ui, Sessions) ->
    case pending(Ui, Sessions) of
        [#{tool := Tool, input := Input}] when is_binary(Tool), is_map(Input) ->
            shikisha_proto:questions(Tool, Input);
        _ ->
            none
    end.

match(_Step, #{find := none} = Ui) ->
    Ui#{note := ~"nothing is searched for, press / first"};
match(Step, #{find := #{at := At} = Find} = Ui) ->
    Ui#{find := Find#{at := most(1, At + Step), jump := true}}.

%% The whole of a permission request. It is answered from here as well, so
%% reading it to the end is not a detour.
view(Key, Request, Scroll, Ui) when Key =:= up; Key =:= {char, $k} ->
    {Ui#{mode := {view, Request, most(0, Scroll - 1)}}, []};
view(Key, Request, Scroll, Ui) when Key =:= down; Key =:= {char, $j} ->
    {Ui#{mode := {view, Request, Scroll + 1}}, []};
view(Key, Request, Scroll, Ui) when
    Key =:= page_up;
    Key =:= page_down;
    Key =:= half_up;
    Key =:= half_down;
    Key =:= line_up;
    Key =:= line_down
->
    {Ui#{mode := {view, Request, most(0, Scroll - rows(Key, Ui))}}, []};
view(Key, Request, _Scroll, Ui) when Key =:= top; Key =:= {char, $g} ->
    {Ui#{mode := {view, Request, 0}}, []};
view(Key, Request, _Scroll, Ui) when Key =:= bottom; Key =:= {char, $G} ->
    {Ui#{mode := {view, Request, length(page(Ui))}}, []};
view({char, $a}, Request, _Scroll, #{selected := Id} = Ui) when is_integer(Id) ->
    {Ui#{mode := normal}, [{allow, Id, Request}]};
view({char, $d}, Request, _Scroll, #{selected := Id} = Ui) when is_integer(Id) ->
    {Ui#{mode := normal}, [{deny, Id, Request}]};
view({char, $D}, Request, _Scroll, Ui) ->
    {Ui#{mode := {input, {reason, Request}, ~""}}, []};
view(Key, _Request, _Scroll, Ui) when
    Key =:= esc; Key =:= stop; Key =:= enter; Key =:= {char, $v}; Key =:= {char, $q}
->
    {Ui#{mode := normal}, []};
view(_Key, _Request, _Scroll, Ui) ->
    {Ui, []}.

input({char, Char}, Kind, Text, Ui) ->
    {Ui#{mode := {input, Kind, <<Text/binary, Char/utf8>>}}, []};
input({paste, Pasted}, _Kind, Text, Ui) when byte_size(Text) + byte_size(Pasted) > ?INPUT_MAX ->
    {Ui#{note := ~"that paste is too long"}, []};
input({paste, Pasted}, Kind, Text, Ui) when
    Kind =:= directory; Kind =:= flow_directory; Kind =:= search; Kind =:= title
->
    Line = binary:replace(Pasted, ~"\n", <<>>, [global]),
    {Ui#{mode := {input, Kind, <<Text/binary, Line/binary>>}}, []};
input({paste, Pasted}, Kind, Text, Ui) ->
    {Ui#{mode := {input, Kind, <<Text/binary, Pasted/binary>>}}, []};
input(tab, directory, _Text, #{agent := Agent} = Ui) ->
    {Ui#{agent := after_agent(Agent)}, []};
input(tab, {prompt, _Dir, _Mode}, _Text, #{agent := conductor} = Ui) ->
    {Ui, []};
input(tab, {prompt, Dir, Mode}, Text, #{agent := Agent} = Ui) ->
    case shikisha_driver:modes(Agent) of
        [] -> {Ui, []};
        Modes -> {Ui#{mode := {input, {prompt, Dir, next(Mode, Modes)}, Text}}, []}
    end;
input(backspace, Kind, Text, Ui) ->
    Shorter = slice(Text, 0, most(0, string:length(Text) - 1)),
    {Ui#{mode := {input, Kind, Shorter}}, []};
input(enter, Kind, Text, Ui) ->
    submit(Kind, Text, Ui#{mode := normal});
input(Key, {Flow, _Id}, _Text, Ui) when
    (Key =:= esc orelse Key =:= stop), (Flow =:= flow_reject orelse Flow =:= flow_back)
->
    {Ui#{mode := inbox}, []};
input(Key, _Kind, _Text, Ui) when Key =:= esc; Key =:= stop ->
    {Ui#{mode := normal}, []};
input(_Key, _Kind, _Text, Ui) ->
    {Ui, []}.

submit(directory, Text, Ui) ->
    {Ui#{mode := {input, {prompt, directory(Text, Ui), ~""}, ~""}}, []};
submit(flow_directory, Text, Ui) ->
    {Ui#{mode := {input, {flow_task, directory(Text, Ui)}, ~""}}, []};
submit({flow_task, Dir}, Text, Ui) ->
    case string:trim(Text) of
        <<>> -> {Ui#{note := ~"a flow needs a task"}, []};
        _ -> {Ui, [{flow, #{cwd => Dir, task => Text}}]}
    end;
submit({flow_reject, Id}, Text, Ui) ->
    {Ui#{mode := inbox}, [{decide, Id, {reject, Text}}]};
submit({flow_back, Id}, Text, Ui) ->
    case kind(Id, Ui) of
        manual ->
            {Ui#{mode := inbox, note := ~"a degraded fallback needs manual review"}, []};
        none ->
            {Ui#{mode := inbox, note := ~"that gate changed, read it again"}, []};
        _ ->
            case string:trim(Text) of
                <<>> ->
                    {
                        Ui#{mode := {input, {flow_back, Id}, Text}, note := ~"say what to change"},
                        []
                    };
                _ ->
                    {Ui#{mode := inbox}, [{decide, Id, {back, Text}}]}
            end
    end;
submit({prompt, Dir, _Mode}, Text, #{agent := conductor} = Ui) ->
    Opts = #{kind => conduct, cwd => Dir},
    case string:trim(Text) of
        <<>> -> {Ui, [{flow, Opts}]};
        _ -> {Ui, [{flow, Opts#{task => Text}}]}
    end;
submit({prompt, Dir, Mode}, Text, #{agent := Agent} = Ui) ->
    Opts = #{cwd => Dir, prompt => Text, mode => Mode},
    Given = #{Key => Value || Key := Value <- Opts, Value =/= ~""},
    case Agent of
        claude -> {Ui, [{start, Given}]};
        _ -> {Ui, [{start, Given#{agent => Agent}}]}
    end;
submit({reason, Request}, ~"", #{selected := Id} = Ui) when is_integer(Id) ->
    {Ui, [{deny, Id, Request}]};
submit({reason, Request}, Text, #{selected := Id} = Ui) when is_integer(Id) ->
    {Ui, [{deny, Id, Request, Text}]};
submit({reason, _Request}, _Text, Ui) ->
    {Ui#{note := reason(not_found)}, []};
submit({answer, Request, [Question | Rest], Answers}, Text, #{selected := Id} = Ui) when
    is_integer(Id)
->
    #{text := Asked} = Question,
    case choice(trim(Text), Question) of
        none ->
            Note = ~"type the number of an option, or your own answer",
            {
                Ui#{
                    mode := {input, {answer, Request, [Question | Rest], Answers}, Text},
                    note := Note
                },
                []
            };
        Answer when Rest =:= [] ->
            {Ui, [{answer, Id, Request, Answers#{Asked => Answer}}]};
        Answer ->
            {Ui#{mode := {input, {answer, Request, Rest, Answers#{Asked => Answer}}, ~""}}, []}
    end;
submit({answer, _Request, _Questions, _Answers}, _Text, Ui) ->
    {Ui#{note := reason(not_found)}, []};
submit(search, ~"", Ui) ->
    {Ui#{find := none}, []};
submit(search, Text, Ui) when byte_size(Text) > ?SEARCH_MAX ->
    {Ui#{note := ~"that is too long to search for"}, []};
submit(search, Text, Ui) ->
    Find = #{text => Text, at => 1, count => 0, line => undefined, jump => true},
    {Ui#{find := Find}, []};
submit(title, Text, #{selected := Id} = Ui) when is_integer(Id) ->
    case string:trim(Text) of
        <<>> -> {Ui, []};
        _ -> {Ui, [{title, Id, Text}]}
    end;
submit(title, _Text, Ui) ->
    {Ui#{note := reason(not_found)}, []};
submit(message, ~"", Ui) ->
    {Ui, []};
submit(message, Text, #{selected := Id} = Ui) ->
    {Ui#{scroll := follow, move := 0}, [{send, Id, Text}]}.

%% What was typed for a question: the label of the option with that number,
%% the labels of several numbers where more than one may be picked, or the
%% text itself as the operator's own answer.
choice(<<>>, _Question) ->
    none;
choice(Text, #{options := Options, multi := Multi}) ->
    Picks = [Pick || Pick <- string:lexemes(Text, [$,, $\s]), is_binary(Pick)],
    Picked = [Label || Pick <- Picks, Label <- [label(Pick, Options)], is_binary(Label)],
    case {Picked, length(Picked) =:= length(Picks), Multi, numbers(Picks)} of
        {[Label], true, _, _} -> Label;
        {[_, _ | _], true, true, _} -> join(Picked, ~", ");
        {_, _, _, true} -> none;
        _ -> Text
    end.

numbers(Picks) ->
    [Pick || Pick <- Picks, not number(Pick)] =:= [].

number(Pick) ->
    case string:to_integer(Pick) of
        {Number, <<>>} when is_integer(Number) -> true;
        _ -> false
    end.

label(Pick, Options) ->
    case string:to_integer(Pick) of
        {Number, <<>>} when is_integer(Number), Number >= 1, Number =< length(Options) ->
            option(Number, Options);
        _ ->
            none
    end.

option(1, [#{label := Label} | _]) -> Label;
option(Number, [_ | Options]) -> option(Number - 1, Options).

trim(Text) ->
    case string:trim(Text) of
        Trimmed when is_binary(Trimmed) -> Trimmed;
        _ -> Text
    end.

trim(Text, Where, Spaces) ->
    case string:trim(Text, Where, Spaces) of
        Trimmed when is_binary(Trimmed) -> Trimmed;
        _ -> Text
    end.

%% A conductor comes after the agents: a session that talks the work
%% through and proposes the flows that do it.
after_agent(Agent) ->
    case
        lists:dropwhile(fun(Other) -> Other =/= Agent end, shikisha_driver:agents() ++ [conductor])
    of
        [Agent, Next | _] -> Next;
        _ -> hd(shikisha_driver:agents())
    end.

%% The mode after this one in the list of its agent. No mode is the one a
%% session starts in, which is the first. An unknown mode and those an
%% operator cannot pick lead back to the start.
next(~"", [_, Second | _]) ->
    Second;
next(Mode, [First | _] = Modes) ->
    case lists:dropwhile(fun(Other) -> Other =/= Mode end, Modes) of
        [_, Next | _] -> Next;
        _ -> First
    end.

directory(~"", #{cwd := Cwd}) -> Cwd;
directory(~"~", #{home := Home}) -> Home;
directory(<<"~/", Rest/binary>>, #{home := Home}) -> filename:join(Home, Rest);
directory(Text, #{cwd := Cwd}) -> filename:absname(Text, Cwd).

step(Delta, #{selected := Selected} = Ui, Sessions) ->
    Ids = [Id || #{id := Id} <- Sessions],
    case position(Selected, Ids) of
        undefined ->
            Ui;
        Index ->
            Next = most(1, least(length(Ids), Index + Delta)),
            chosen(lists:nth(Next, Ids), Ui)
    end.

waiting(#{selected := Selected} = Ui, Sessions) ->
    Waiting = [Id || #{id := Id} = Info <- Sessions, waits(Info)],
    case {[Id || Id <- Waiting, Id > Selected], Waiting} of
        {[Next | _], _} -> chosen(Next, Ui);
        {[], [First | _]} -> chosen(First, Ui);
        {[], []} -> Ui
    end.

%% The inbox. A key acts only on the entry that is picked, which is one the
%% operator saw: a session is gone to, where its request is answered as
%% always, and a flow at its gate is decided here.
inbox(Key, Ui) when Key =:= up; Key =:= {char, $k} ->
    {picked(-1, Ui), []};
inbox(Key, Ui) when Key =:= down; Key =:= {char, $j} ->
    {picked(1, Ui), []};
inbox(Key, Ui) when Key =:= esc; Key =:= stop; Key =:= {char, $w}; Key =:= {char, $q} ->
    {Ui#{mode := normal}, []};
inbox(Key, #{pick := Pick} = Ui) ->
    case Pick of
        {Session, Id} when Session =:= request; Session =:= turn ->
            inbox_session(Key, Id, Ui);
        {gate, Id} ->
            inbox_gate(Key, Id, Ui);
        {slot, Id} ->
            inbox_slot(Key, Id, Ui);
        none ->
            {Ui, []}
    end.

inbox_session(enter, Id, Ui) ->
    {(chosen(Id, Ui))#{mode := normal}, []};
inbox_session(_Key, _Id, Ui) ->
    {Ui, []}.

inbox_gate(enter, Id, #{inbox := Entries} = Ui) ->
    Files =
        case [Names || #{key := {_, Gate}, files := Names} <- Entries, Gate =:= Id] of
            [Given | _] -> Given;
            [] -> []
        end,
    Name =
        case Files of
            [] -> <<>>;
            _ -> lists:last(Files)
        end,
    {Ui#{mode := {flow, Id, Name, 0}, files := Files, page := none}, []};
inbox_gate({char, $a}, Id, Ui) ->
    approved(Id, Ui);
inbox_gate({char, $M}, Id, Ui) ->
    merged(Id, Ui);
inbox_gate({char, $b}, Id, Ui) ->
    built(Id, Ui);
inbox_gate({char, Digit}, Id, Ui) when Digit >= $1, Digit =< $3 ->
    resized(Id, Digit, Ui);
inbox_gate({char, $x}, Id, Ui) ->
    {Ui#{mode := {input, {flow_reject, Id}, ~""}}, []};
inbox_gate({char, $s}, Id, Ui) ->
    sent_back(Id, Ui);
inbox_gate(_Key, _Id, Ui) ->
    {Ui, []}.

%% A flow whose pull request is open is merged with `M` and nothing else:
%% `a`, which approves the gates before it, does not merge, and `m`, which
%% switches a session's mode in the list, does nothing here.
approved(Id, Ui) ->
    case kind(Id, Ui) of
        Kind when Kind =:= plan; Kind =:= build; Kind =:= task; Kind =:= conduct ->
            {Ui, [{decide, Id, approve}]};
        _ ->
            {Ui, []}
    end.

merged(Id, Ui) ->
    case kind(Id, Ui) of
        landing -> {Ui, [{decide, Id, merge}]};
        _ -> {Ui, []}
    end.

%% A plan at its gate can be approved and built in one key. A build has no
%% such key: approving it ships.
built(Id, Ui) ->
    case kind(Id, Ui) of
        plan -> {Ui, [{build, Id}]};
        _ -> {Ui, []}
    end.

%% `1`, `2` and `3` set the size a plan at its gate is built at, or a
%% conductor's proposal, and so the models its build runs.
resized(Id, Digit, Ui) ->
    Size = lists:nth(Digit - $0, shikisha_config:sizes()),
    case kind(Id, Ui) of
        Kind when Kind =:= plan; Kind =:= conduct ->
            {Ui, [{decide, Id, {size, Size}}]};
        _ ->
            {Ui, []}
    end.

sent_back(Id, Ui) ->
    case kind(Id, Ui) of
        Kind when
            Kind =:= plan;
            Kind =:= build;
            Kind =:= task;
            Kind =:= conduct;
            Kind =:= landing
        ->
            {Ui#{mode := {input, {flow_back, Id}, ~""}}, []};
        _ ->
            {Ui, []}
    end.

kind(Id, #{inbox := Entries}) ->
    case [Kind || #{key := {gate, Gate}, kind := Kind} <- Entries, Gate =:= Id] of
        [Kind | _] -> Kind;
        [] -> none
    end.

%% A flow waiting for a session can be read and rejected, nothing more.
inbox_slot(Key, Id, Ui) when Key =:= enter; Key =:= {char, $x} ->
    inbox_gate(Key, Id, Ui);
inbox_slot(_Key, _Id, Ui) ->
    {Ui, []}.

%% The view of a flow's files: one file at a time, the newest first. It
%% decides the flow it names, whatever the inbox holds by then.
flow_view(Key, Id, Name, Scroll, Ui) when Key =:= up; Key =:= {char, $k} ->
    {Ui#{mode := {flow, Id, Name, most(0, Scroll - 1)}}, []};
flow_view(Key, Id, Name, Scroll, Ui) when Key =:= down; Key =:= {char, $j} ->
    {Ui#{mode := {flow, Id, Name, Scroll + 1}}, []};
flow_view(Key, Id, Name, Scroll, #{height := Height} = Ui) when
    Key =:= page_up; Key =:= half_up
->
    {Ui#{mode := {flow, Id, Name, most(0, Scroll - Height)}}, []};
flow_view(Key, Id, Name, Scroll, #{height := Height} = Ui) when
    Key =:= page_down; Key =:= half_down; Key =:= {char, $\s}
->
    {Ui#{mode := {flow, Id, Name, Scroll + Height}}, []};
flow_view(Key, Id, Name, _Scroll, Ui) when Key =:= top; Key =:= {char, $g} ->
    {Ui#{mode := {flow, Id, Name, 0}}, []};
flow_view(Key, Id, Name, _Scroll, Ui) when Key =:= bottom; Key =:= {char, $G} ->
    {Ui#{mode := {flow, Id, Name, length(page(Ui))}}, []};
flow_view(Key, Id, Name, _Scroll, #{files := Files} = Ui) when Key =:= tab; Key =:= {char, $]} ->
    {Ui#{mode := {flow, Id, beside(1, Name, Files), 0}, page := none}, []};
flow_view({char, $[}, Id, Name, _Scroll, #{files := Files} = Ui) ->
    {Ui#{mode := {flow, Id, beside(-1, Name, Files), 0}, page := none}, []};
flow_view({char, $a}, Id, _Name, _Scroll, Ui) ->
    approved(Id, Ui);
flow_view({char, $M}, Id, _Name, _Scroll, Ui) ->
    merged(Id, Ui);
flow_view({char, $b}, Id, _Name, _Scroll, Ui) ->
    built(Id, Ui);
flow_view({char, Digit}, Id, _Name, _Scroll, Ui) when Digit >= $1, Digit =< $3 ->
    resized(Id, Digit, Ui);
flow_view({char, $x}, Id, _Name, _Scroll, Ui) ->
    {Ui#{mode := {input, {flow_reject, Id}, ~""}}, []};
flow_view({char, $s}, Id, _Name, _Scroll, Ui) ->
    sent_back(Id, Ui);
flow_view(Key, _Id, _Name, _Scroll, Ui) when
    Key =:= esc; Key =:= stop; Key =:= {char, $q}; Key =:= {char, $w}
->
    {Ui#{mode := inbox, page := none}, []};
flow_view(_Key, _Id, _Name, _Scroll, Ui) ->
    {Ui, []}.

beside(_Step, Name, []) ->
    Name;
beside(Step, Name, Files) ->
    At =
        case position(Name, Files) of
            undefined -> length(Files);
            Index -> Index
        end,
    lists:nth((At - 1 + Step + length(Files)) rem length(Files) + 1, Files).

picked(_Step, #{inbox := []} = Ui) ->
    Ui;
picked(Step, #{inbox := Entries, pick := Pick} = Ui) ->
    Keys = [Key || #{key := Key} <- Entries],
    At =
        case position(Pick, Keys) of
            undefined -> 1;
            Index -> Index
        end,
    Ui#{pick := lists:nth(most(1, least(length(Keys), At + Step)), Keys)}.

%% A session waits on the operator when it asks for permission, or when its
%% turn ended and nobody has read it yet. One that was read is only idle.
waits(#{state := awaiting_permission}) -> true;
waits(#{state := idle} = Info) -> not maps:get(seen, Info, false);
waits(_Info) -> false.

position(Wanted, Ids) ->
    case [Index || {Index, Id} <- lists:enumerate(Ids), Id =:= Wanted] of
        [Index] -> Index;
        [] -> undefined
    end.

%% Whether the terminal bell rings for what changed between two views. The
%% first view after attaching has nothing before it and rings for nothing.
-spec rings(ui(), [shikisha_session:info()] | none, [shikisha_session:info()]) -> boolean().
rings(_Ui, none, _After) ->
    false;
rings(#{bell := Bell}, Before, After) ->
    Bell andalso alert(Before, After).

-spec alert([shikisha_session:info()], [shikisha_session:info()]) -> boolean().
%% True when a session started to need the operator between two views: it
%% stopped working, or it asks about another tool call. A session that was
%% not there before and already asks rings too: a flow opens one and its
%% agent can ask before the next view.
alert(Before, After) ->
    Was = #{Id => asks(Info) || #{id := Id} = Info <- Before},
    lists:any(
        fun
            (#{id := Id, state := awaiting_permission}) when not is_map_key(Id, Was) ->
                true;
            (#{id := Id, state := State} = Info) ->
                State =/= working andalso is_map_key(Id, Was) andalso
                    maps:get(Id, Was) =/= asks(Info)
        end,
        After
    ).

%% True when a flow came to its gate, failed or began waiting for a session
%% between two views. A flow not seen before is not one that changed.
-spec called([term()], [term()]) -> boolean().
called(Before, After) ->
    Was = #{Id => State || #{id := Id, state := State} <- Before},
    lists:any(
        fun
            (#{id := Id, state := State}) when
                State =:= at_gate; State =:= failed; State =:= waiting
            ->
                is_map_key(Id, Was) andalso maps:get(Id, Was) =/= State;
            (_Flow) ->
                false
        end,
        After
    ).

asks(#{state := State, pending := [#{id := Request} | _]}) -> {State, Request};
asks(#{state := State}) -> {State, none}.

-spec frame(ui(), view(), {pos_integer(), pos_integer()}) -> [line()].
frame(#{selected := Selected} = Seen, #{sessions := Sessions} = View, {Cols, Rows}) ->
    {Room, Body} = layout(Seen, Sessions, Rows),
    Ui = paged(Seen, Sessions, most(2, Cols)),
    Chosen = [Info || #{id := Id} = Info <- Sessions, Id =:= Selected],
    Listed =
        case Room of
            0 -> [];
            _ -> list(Selected, Sessions, Room, View, maps:get(beat, Ui))
        end,
    Lines =
        [header(Ui, View)] ++ Listed ++
            [rule(Ui, Chosen, Cols, Body, behind(Ui, View))] ++
            body(Ui, View, Cols, Body) ++ [foot(Ui, Chosen, View, Cols), footer(Ui, Chosen, Cols)],
    [banded(fit(Line, Cols), Cols) || Line <- lists:sublist(Lines, Rows)].

%% A row of a band is a band up to the edge of the frame.
banded(Row, Cols) ->
    case [Style || {Style, _Text} <- Row, lists:member(shade, Style)] of
        [] ->
            Row;
        [_ | _] ->
            Width = shikisha_width:width(iolist_to_binary([Text || {_, Text} <- Row])),
            case Cols - Width of
                Left when Left > 0 -> Row ++ [{[shade], binary:copy(~" ", Left)}];
                _ -> Row
            end
    end.

%% How many rows the session list may take, and how many are left for the body
%% between the two rules. A zoomed log takes the rows of the list too.
layout(#{zoom := true}, _Sessions, Rows) ->
    {0, most(0, Rows - 4)};
layout(_Ui, Sessions, Rows) ->
    Room = most(1, Rows div 3),
    Listed = most(1, least(Room, length(Sessions))),
    {Room, most(0, Rows - Listed - 4)}.

header(#{bell := Bell} = Ui, #{sessions := Sessions, free_mb := Free} = View) ->
    Roles = roles(flows(View)),
    Waiting =
        length([Info || #{id := Id} = Info <- Sessions, waits(Info), operators(Info, Id, Roles)]) +
            flowing(Ui),
    Used = lists:sort(fun most_used/2, [Usage || #{usage := #{used := _} = Usage} <- Sessions]),
    Parts =
        [
            ~" shikisha",
            count(length(Sessions), ~"session"),
            format("~b waiting on you", [Waiting])
        ] ++
            [format("~.1f GB free", [Free / 1024]) || is_integer(Free)] ++
            [limit(hd(Used)) || Used =/= []] ++
            [~"bell off" || not Bell],
    [{[bold], join(Parts, ~"  ·  ")}].

count(1, Noun) -> <<"1 ", Noun/binary>>;
count(Count, Noun) -> format("~b ~ts", [Count, <<Noun/binary, "s">>]).

most_used(#{used := One}, #{used := Other}) -> One >= Other.

%% The window of the account's rate limit that the CLI reports, how much of
%% it is used and when it starts over.
limit(#{window := Window, used := Used} = Usage) ->
    Part = format("~ts limit ~b%", [window(Window), round(Used * 100)]),
    case maps:get(left, Usage, undefined) of
        Left when is_integer(Left) -> <<Part/binary, ", resets in ", (left(Left))/binary>>;
        _ -> Part
    end.

window(~"five_hour") -> ~"5h";
window(~"seven_day") -> ~"week";
window(~"seven_day_opus") -> ~"opus week";
window(~"seven_day_sonnet") -> ~"sonnet week";
window(_Other) -> ~"rate".

left(Seconds) when Seconds >= 86400 ->
    format("~bd ~bh", [Seconds div 86400, Seconds rem 86400 div 3600]);
left(Seconds) when Seconds >= 3600 ->
    format("~bh ~bm", [Seconds div 3600, Seconds rem 3600 div 60]);
left(Seconds) ->
    format("~bm", [most(1, Seconds div 60)]).

list(_Selected, [], _Room, _View, _Beat) ->
    [[{[dim], ~"  no sessions yet, press n to start one"}]];
list(Selected, Sessions, Room, #{now := Now}, Beat) ->
    Ids = [Id || #{id := Id} <- Sessions],
    Skip =
        case position(Selected, Ids) of
            undefined -> 0;
            Index -> most(0, Index - Room)
        end,
    [row(Info, Selected, Now, Beat) || Info <- lists:sublist(Sessions, Skip + 1, Room)].

%% A session that works has a spinner before its state, so every one that is
%% busy can be seen from the list.
row(#{id := Id, state := State} = Info, Selected, Now, Beat) ->
    #{model := Model, cwd := Cwd, since := Since, turns := Turns, cost := Cost, title := Title} =
        Info,
    #{mode := Mode} = Info,
    Mark =
        case Id of
            Selected -> ~"▸";
            _ -> ~" "
        end,
    Shown =
        case Info of
            #{handoff := true} when State =:= working -> handoff;
            #{held := true} when State =:= idle -> held;
            #{seen := true} when State =:= idle -> read;
            _ -> State
        end,
    Text = format("~ts~3b  ~ts  ~ts  ~ts  ~ts  ~4ts  ~3bt  ~7ts  ~ts", [
        Mark,
        Id,
        shikisha_width:pad(labelled(Shown, Beat), 10),
        shikisha_width:pad(mode(Mode), 6),
        shikisha_width:pad(model(Model, maps:get(agent, Info, claude)), 24),
        shikisha_width:pad(base(Cwd), 14),
        age(Now - Since),
        Turns,
        format("$~.2f", [Cost * 1.0]),
        Title
    ]),
    Picked = [reverse || Id =:= Selected],
    case Shown of
        working ->
            [Before, After] = binary:split(Text, spinner(Beat)),
            [
                {Picked ++ colour(Shown), Before},
                {Picked ++ [bold, accent], spinner(Beat)},
                {Picked ++ colour(Shown), After}
            ];
        _ ->
            [{Picked ++ colour(Shown), Text}]
    end.

labelled(working, Beat) -> <<(spinner(Beat))/binary, " ", (label(working))/binary>>;
labelled(Shown, _Beat) -> label(Shown).

spinner(Beat) ->
    binary:part(?SPINNER, Beat rem 10 * 3, 3).

label(handoff) -> ~"handoff";
label(held) -> ~"budget";
label(read) -> ~"idle";
label(idle) -> ~"your turn";
label(working) -> ~"working";
label(awaiting_permission) -> ~"permission";
label(exited) -> ~"exited".

mode(~"default") -> ~"ask";
mode(~"acceptEdits") -> ~"edits";
mode(~"bypassPermissions") -> ~"bypass";
mode(Mode) -> Mode.

colour(handoff) -> [yellow];
colour(held) -> [bold, yellow];
colour(read) -> [dim];
colour(idle) -> [bold, green];
colour(working) -> [yellow];
colour(awaiting_permission) -> [bold, red];
colour(exited) -> [dim].

base(Cwd) ->
    case filename:basename(Cwd) of
        Base when is_binary(Base) -> Base
    end.

%% The agent and the model it runs, the model without its provider: the
%% rule over the log shows all of it. An agent that has not said what it is
%% yet is shown by its name, unless it is `claude`, as every session was
%% before there were others, and `claude` needs no name before its model.
model(Model, claude) ->
    short(Model);
model(Model, Agent) ->
    Name = agent(Agent),
    case short(Model) of
        <<>> -> Name;
        Name -> Name;
        Short -> <<Name/binary, ":", Short/binary>>
    end.

short(<<"claude-", Model/binary>>) ->
    Model;
short(Model) ->
    lists:last([<<>> | binary:split(Model, ~"/", [global, trim_all])]).

agent(Agent) when is_atom(Agent) -> atom_to_binary(Agent);
agent(_Agent) -> ~"-".

%% The agent and all of the model, where the session has said it.
runs(#{model := Model} = Info) when is_binary(Model), Model =/= <<>> ->
    iolist_to_binary([~" · ", agent(maps:get(agent, Info, claude)), ~" · ", Model]);
runs(Info) ->
    iolist_to_binary([~" · ", agent(maps:get(agent, Info, claude))]).

age(Seconds) when Seconds < 60 -> format("~bs", [most(0, Seconds)]);
age(Seconds) when Seconds < 3600 -> format("~bm", [Seconds div 60]);
age(Seconds) -> format("~bh", [Seconds div 3600]).

rule(#{mode := help}, _Chosen, Cols, _Body, _Behind) ->
    titled(~"── keys ", Cols);
rule(#{mode := {flow, Id, Name, Scroll}, files := Files} = Ui, _Chosen, Cols, Body, _Behind) ->
    Total = length(page(Ui)),
    Of =
        case position(Name, Files) of
            undefined -> <<>>;
            At -> format(" · file ~b of ~b", [At, length(Files)])
        end,
    Label = format("── flow ~b · ~ts~ts · rows ~b-~b of ~b ", [
        Id, Name, Of, least(Scroll + 1, Total), least(Scroll + Body, Total), Total
    ]),
    titled(Label, Cols);
rule(#{mode := inbox, inbox := Entries}, _Chosen, Cols, _Body, _Behind) ->
    titled(format("── waiting on you: ~b ", [length(Entries)]), Cols);
rule(
    #{mode := {view, _, Scroll}} = Ui,
    [#{id := Id, pending := [#{tool := Tool} | _]}],
    Cols,
    Body,
    _Behind
) ->
    Total = length(page(Ui)),
    Label = format("── ~b · ~ts request · rows ~b-~b of ~b ", [
        Id, Tool, least(Scroll + 1, Total), least(Scroll + Body, Total), Total
    ]),
    titled(Label, Cols);
rule(#{find := #{text := Text, at := At, count := Count}}, [Chosen], Cols, _Body, Behind) ->
    #{id := Id, cwd := Cwd} = Chosen,
    Label = format("── ~b · ~ts · search ~ts: ~ts~ts ", [Id, Cwd, Text, matches(At, Count), Behind]),
    titled(Label, Cols);
rule(_Ui, [#{id := Id, cwd := Cwd} = Chosen], Cols, _Body, Behind) ->
    Budget = budget(maps:get(budget, Chosen, none)),
    titled(format("── ~b~ts · ~ts~ts~ts ", [Id, runs(Chosen), Cwd, Budget, Behind]), Cols);
rule(_Ui, [], Cols, _Body, _Behind) ->
    rule(Cols).

rule(Cols) ->
    [{[dim], dashes(Cols)}].

%% The rule under the log moves while the selected session works: a spinner,
%% a light passing over the word and how long the turn has run.
foot(#{beat := Beat}, [#{state := working, since := Since}], #{now := Now}, Cols) ->
    Spin = spinner(Beat),
    Word = ~"Working",
    Head = Beat rem (byte_size(Word) + 6) - 3,
    [{[dim], ~"── "}, {[accent], Spin}, {[], ~" "}] ++ shimmer(Word, 0, Head) ++
        [{[dim], <<(~" · ")/binary, (age(Now - Since))/binary, " ", (dashes(Cols))/binary>>}];
foot(_Ui, _Chosen, _View, Cols) ->
    rule(Cols).

shimmer(<<Char, Rest/binary>>, At, Head) ->
    [{glint(abs(At - Head)), <<Char>>} | shimmer(Rest, At + 1, Head)];
shimmer(<<>>, _At, _Head) ->
    [].

glint(0) -> [bold, glow];
glint(1) -> [tan];
glint(_) -> [ember].

%% What a session spent of its budget, where one is set.
budget(#{turns := Turns, usd := Usd}) ->
    Parts =
        [format("~b/~b turns", [Spent, Most]) || {Spent, Most} <- [Turns]] ++
            [format("$~.2f/$~b", [float(Spent), Most]) || {Spent, Most} <- [Usd]],
    <<(~" · budget ")/binary, (join(Parts, ~", "))/binary>>;
budget(_None) ->
    <<>>.

titled(Label, Cols) ->
    [{[dim], <<Label/binary, (dashes(Cols))/binary>>}].

matches(_At, 0) -> ~"no match";
matches(At, Count) -> format("~b of ~b, [ older ] newer, esc clears", [At, Count]).

dashes(Cols) ->
    binary:copy(~"─", Cols).

entry(#{key := Pick, text := Text, where := Where}, Pick) ->
    [{[reverse, bold], <<" ", Text/binary, " ">>}, {[dim], <<"  ", Where/binary>>}];
entry(#{key := Key, text := Text, where := Where}, _Pick) ->
    Style =
        case Key of
            {gate, _} -> [accent];
            {slot, _} -> [yellow];
            {request, _} -> [red];
            {turn, _} -> []
        end,
    [{Style, <<" ", Text/binary, " ">>}, {[dim], <<"  ", Where/binary>>}].

body(#{mode := help}, _View, _Cols, Body) ->
    Keys = [
        [{[bold], shikisha_width:pad(<<"  ", Key/binary>>, 16)}, {[], Text}]
     || {Key, Text} <- ?KEYS
    ],
    filled(lists:sublist(Keys, Body), Body);
body(#{mode := {flow, _, _, Scroll}} = Ui, _View, _Cols, Body) ->
    Rows = page(Ui),
    filled(lists:sublist(lists:nthtail(least(Scroll, length(Rows)), Rows), Body), Body);
body(#{mode := inbox, inbox := []}, _View, _Cols, Body) ->
    filled([[{[dim], ~"  nothing waits on you"}]], Body);
body(#{mode := inbox, inbox := Entries, pick := Pick}, _View, _Cols, Body) ->
    Keys = [Key || #{key := Key} <- Entries],
    Skip =
        case position(Pick, Keys) of
            undefined -> 0;
            Index -> most(0, Index - Body)
        end,
    Rows = [entry(Entry, Pick) || Entry <- lists:sublist(Entries, Skip + 1, Body)],
    filled(Rows, Body);
body(#{mode := {input, {answer, _, [Question | _], _}, _}}, _View, Cols, Body) ->
    Rows = [Row || Line <- asking(Question), Row <- wrap(Line, most(2, Cols))],
    filled(lists:sublist(Rows, Body), Body);
body(#{mode := {view, _, Scroll}} = Ui, _View, _Cols, Body) ->
    Rows = page(Ui),
    filled(lists:sublist(lists:nthtail(least(Scroll, length(Rows)), Rows), Body), Body);
body(Ui, View, Cols, Body) ->
    #{lines := Lines} = Log = log(Ui, View, most(2, Cols)),
    {Below, Skip} = bottom(Ui, Log),
    Older = lists:nthtail(Below, lists:reverse(tuple_to_list(Lines))),
    Rows = rows(Older, most(2, Cols), Body + Skip, marker(Ui), Below, []),
    Kept = lists:sublist(Rows, most(0, length(Rows) - Skip)),
    filled(lists:nthtail(most(0, length(Kept) - Body), Kept), Body).

%% A question with its options numbered, as the operator answers it.
asking(#{text := Text, header := Header, options := Options, multi := Multi}) ->
    Asked =
        [{[bold, accent], ~"✦ "}] ++ [{[dim], <<Header/binary, "  ">>} || Header =/= <<>>] ++
            [{[bold], Text}],
    Hint =
        case Multi of
            true -> ~"  type a number, several like 1,3, or your own answer";
            false -> ~"  type a number or your own answer"
        end,
    [Asked, []] ++ numbered(Options, 1) ++ [[], [{[dim], Hint}]].

numbered([#{label := Label, about := About} | Options], Number) ->
    Line =
        [{[bold, tan], format("  ~b  ", [Number])}, {[bold], Label}] ++
            [{[dim], <<"  ", About/binary>>} || About =/= <<>>],
    [Line | numbered(Options, Number + 1)];
numbered([], _Number) ->
    [].

%% How many lines shown are below the one at the bottom of the body, and how
%% many rows of that one are hidden below it.
bottom(#{scroll := {at, Number, Skip}}, #{last := Last} = Log) when Last >= 0 ->
    case element(Last + 1, map_get(numbers, Log)) >= Number of
        true ->
            At = at(Number, Log),
            {At, Kept} = held(At, Number, Skip, Log),
            {Last - At, Kept};
        false ->
            {0, 0}
    end;
bottom(_Ui, _Log) ->
    {0, 0}.

%% What the rule says when the log is not followed, and when it shows what
%% tools gave back.
behind(#{mode := normal} = Ui, View) ->
    Below =
        case Ui of
            #{scroll := {at, _, _}} ->
                case bottom(Ui, log(Ui, View, 80)) of
                    {0, _} -> ~" · ↓ more below, G follows";
                    {Count, _} -> format(" · ↓ ~b newer lines, G follows", [Count])
                end;
            #{} ->
                ~""
        end,
    Shown =
        case Ui of
            #{details := true} -> <<" · details"/utf8, Below/binary>>;
            #{} -> Below
        end,
    case Ui of
        #{zoom := true} -> <<" · zoom"/utf8, Shown/binary>>;
        #{} -> Shown
    end;
behind(_Ui, _View) ->
    ~"".

filled(Shown, Body) ->
    Shown ++ lists:duplicate(Body - length(Shown), []).

%% The rows of the request that is viewed, wrapped once for a width and kept:
%% a request can be megabytes, and a frame is drawn many times a second.
-spec paged(ui(), [shikisha_session:info()], pos_integer()) -> ui().
paged(#{mode := {view, Request, _}, page := {Request, Cols, _}} = Ui, _Sessions, Cols) ->
    Ui;
paged(#{mode := {view, Request, _}} = Ui, Sessions, Cols) ->
    Lines =
        case pending(Ui, Sessions) of
            [#{id := Request, input := Input}] when is_map(Input) -> shikisha_proto:full(Input);
            _ -> []
        end,
    Rows = [Row || Line <- Lines, Row <- wrap(blanks(clean(Line)), Cols)],
    Ui#{page := {Request, Cols, Rows ++ [[{[dim], ~"── end of the request"}]]}};
paged(Ui, _Sessions, _Cols) ->
    Ui.

%% A file of a flow as the view reads it: a diff by its lines, anything else
%% as markdown. The daemon read it trusting nothing, and every line goes
%% through `clean/1` here.
read_page(#{mode := {flow, Id, Name, _}, page := {{Id, Name}, Cols, _}} = Ui, _View, Cols) ->
    Ui;
read_page(#{mode := {flow, Id, Name, _}} = Ui, View, Cols) ->
    case maps:get(file, View, none) of
        {Id, Name, {ok, Text}} when is_binary(Text) ->
            Lines = file_lines(Name, Text),
            Rows = [Row || Line <- Lines, Row <- wrap(blanks(clean(Line)), Cols)],
            Ui#{
                page := {
                    {Id, Name}, Cols, Rows ++ [[{[dim], <<(~"── end of ")/binary, Name/binary>>}]]
                }
            };
        {Id, Name, {error, Reason}} ->
            Ui#{page := {none, Cols, [[{[dim], <<"  ", (reason(Reason))/binary>>}]]}};
        _ when Name =:= <<>> ->
            Ui#{page := {none, Cols, [[{[dim], ~"  this flow has written nothing yet"}]]}};
        _ ->
            Ui#{page := {none, Cols, []}}
    end.

file_lines(<<"diff", _/binary>>, Text) ->
    [diff_line(Line) || Line <- binary:split(Text, [~"\r\n", ~"\n"], [global])];
file_lines(_Name, Text) ->
    shikisha_markdown:render(Text).

diff_line(<<"+", _/binary>> = Line) -> [{[green], Line}];
diff_line(<<"-", _/binary>> = Line) -> [{[red], Line}];
diff_line(<<"@@", _/binary>> = Line) -> [{[cyan], Line}];
diff_line(<<"diff ", _/binary>> = Line) -> [{[bold], Line}];
diff_line(Line) -> [{[], Line}].

-spec page(ui()) -> [line()].
page(#{page := {_Request, _Cols, Rows}}) -> Rows;
page(#{page := none}) -> [].

%% A long run of blanks is said, not shown: it can push what follows it out of
%% sight, rows below what looks like the end.
blanks(Line) ->
    [Part || {Style, Text} <- Line, Part <- blanks(Style, Text)].

blanks(Style, Text) ->
    case re:run(Text, ?BLANKS, [unicode, {capture, first, index}]) of
        {match, [{Start, Length}]} ->
            <<Head:Start/binary, Run:Length/binary, Rest/binary>> = Text,
            Said = format("[~b blanks]", [string:length(Run)]),
            [{Style, Head}, {[reverse], Said} | blanks(Style, Rest)];
        nomatch ->
            [{Style, Text}]
    end.

%% The last `Need` rows of the log, whose newest line comes first here.
rows([Line | Older], Cols, Need, Marker, Index, Rows) when length(Rows) < Need ->
    Marked = marked(shown(Line), Index, Marker),
    rows(Older, Cols, Need, Marker, Index + 1, wrap(Marked, Cols) ++ Rows);
rows(_Log, _Cols, _Need, _Marker, _Index, Rows) ->
    Rows.

shown(Line) ->
    {Head, _} = take(Line, ?LINE_MAX),
    clean(Head).

marker(#{find := #{text := Text, line := Line}}) -> {pattern(Text), Line};
marker(#{find := none}) -> none.

marked(Line, _Index, none) -> Line;
marked(Line, Index, {Pattern, Index}) -> mark(Line, Pattern, [reverse, bold, yellow]);
marked(Line, _Index, {Pattern, _Current}) -> mark(Line, Pattern, [reverse]).

%% Styles what the pattern matches. A match may run across spans, so it is
%% found in the text of the whole line and the spans are cut where it starts
%% and ends.
mark(Line, Pattern, Style) ->
    case re:run(text(Line), Pattern, [global, {capture, first, index}]) of
        {match, Found} -> shade(Line, [Range || [Range] <- Found], 0, Style);
        _ -> Line
    end.

shade(Spans, [], _At, _Style) ->
    Spans;
shade([], _Ranges, _At, _Style) ->
    [];
shade([{_Sgr, <<>>} | Spans], Ranges, At, Style) ->
    shade(Spans, Ranges, At, Style);
shade([{Sgr, Text} | Spans], [{Start, _} | _] = Ranges, At, Style) when
    Start >= At + byte_size(Text)
->
    [{Sgr, Text} | shade(Spans, Ranges, At + byte_size(Text), Style)];
shade([{Sgr, Text} | Spans], [{Start, _} | _] = Ranges, At, Style) when Start > At ->
    <<Head:(Start - At)/binary, Rest/binary>> = Text,
    [{Sgr, Head} | shade([{Sgr, Rest} | Spans], Ranges, Start, Style)];
shade([{Sgr, Text} | Spans], [{Start, Length} | Later] = Ranges, At, Style) ->
    Bytes = least(byte_size(Text), Start + Length - At),
    <<Head:Bytes/binary, Rest/binary>> = Text,
    Left =
        case At + Bytes >= Start + Length of
            true -> Later;
            false -> Ranges
        end,
    [{(Sgr -- Style) ++ Style, Head} | shade([{Sgr, Rest} | Spans], Left, At + Bytes, Style)].

%% A line wider than the row breaks at a space, the last one in the row
%% that leaves the row at least a third full, else where the row ends. A row
%% narrower than ?WORDS_MIN columns breaks where it ends. The rows after the
%% first are set in under the text, past the line's indent and its mark. The
%% indent is read from the text, not the spans, so a line that a search marks
%% wraps into the same rows.
wrap(Line, Cols) ->
    Hang = hang(text(Line), Cols),
    wrapped(Line, Cols, Hang, indent(Line, Hang)).

wrapped(Line, Cols, Hang, Indent) ->
    case take(Line, Cols) of
        {Row, []} ->
            [Row];
        {[], [{Style, Text} | Spans]} ->
            wider(Style, shikisha_width:first(Text), Spans, Cols, Hang, Indent);
        {Row, [{Style, Text} | Spans]} when Indent =/= [], Row =:= Indent ->
            wider(Style, shikisha_width:first(Text), Spans, Cols, Hang, Indent);
        {Row, Rest} when Cols < ?WORDS_MIN ->
            [Row | wrapped(Indent ++ Rest, Cols, Hang, Indent)];
        {Row, Rest} ->
            {Kept, Moved} = broken(Row, Rest, most(Hang + 1, Cols div 3)),
            [Kept | wrapped(Indent ++ Moved, Cols, Hang, Indent)]
    end.

%% A cluster wider than the row gets a row to itself. The terminal cuts it,
%% and what comes after it starts on the next row where it can be read.
wider(Style, {Cluster, Tail}, Spans, Cols, Hang, Indent) ->
    [[{Style, Cluster}] | wrapped(Indent ++ [{Style, Tail} | Spans], Cols, Hang, Indent)].

%% The columns before the text: the spaces a line starts with and a mark of
%% one column with a space after it. None when that is half the row or more.
hang(Text, Cols) ->
    Lead = byte_size(Text) - byte_size(trim(Text, leading, " ")),
    <<_:Lead/binary, After/binary>> = Text,
    Mark =
        case After of
            <<Char/utf8, " ", _/binary>> when ?MARK(Char) -> 2;
            _ -> 0
        end,
    case Lead + Mark of
        Hang when Hang * 2 < Cols -> Hang;
        _ -> 0
    end.

indent(_Line, 0) ->
    [];
indent(Line, Hang) ->
    Style = [shade || lists:member(shade, lists:append([Style || {Style, _} <- Line]))],
    [{Style, binary:copy(~" ", Hang)}].

%% The row up to the last space at or past column `Min`, and the rest of the
%% line after that space. A row that ends where a word ends is kept whole.
broken(Row, [{_, <<" ", _/binary>>} | _] = Rest, _Min) ->
    {Row, unspaced(Rest)};
broken(Row, Rest, Min) ->
    case space(Row, 0, 0, Min, none) of
        none ->
            {Row, Rest};
        {Index, At} ->
            {Before, [{Style, Text} | After]} = apart(Index, Row),
            <<Head:At/binary, " ", Tail/binary>> = Text,
            {
                Before ++ [{Style, Head} || Head =/= <<>>],
                [{Style, Tail} || Tail =/= <<>>] ++ After ++ Rest
            }
    end.

space([{_, Text} | Spans], Index, Column, Min, Found) ->
    Here = [
        At
     || {At, _} <- binary:matches(Text, ~" "),
        Column + shikisha_width:width(binary:part(Text, 0, At)) >= Min
    ],
    Next =
        case lists:reverse(Here) of
            [Last | _] -> {Index, Last};
            [] -> Found
        end,
    space(Spans, Index + 1, Column + shikisha_width:width(Text), Min, Next);
space([], _Index, _Column, _Min, Found) ->
    Found.

apart(0, Spans) ->
    {[], Spans};
apart(Count, [Span | Spans]) ->
    {Before, After} = apart(Count - 1, Spans),
    {[Span | Before], After}.

unspaced([{Style, Text} | Spans]) ->
    case trim(Text, leading, " ") of
        <<>> -> unspaced(Spans);
        Rest -> [{Style, Rest} | Spans]
    end;
unspaced([]) ->
    [].

%% Room is counted in terminal columns, so a wide character takes two.
take([{Style, Text} | Spans], Room) when Room > 0 ->
    case shikisha_width:cut(Text, Room) of
        {Text, <<>>, Used} ->
            {Row, Rest} = take(Spans, Room - Used),
            {[{Style, Text} | Row], Rest};
        {<<>>, _Tail, _Used} ->
            {[], [{Style, Text} | Spans]};
        {Head, Tail, _Used} ->
            {[{Style, Head}], [{Style, Tail} | Spans]}
    end;
take(Spans, _Room) ->
    {[], Spans}.

footer(#{mode := {input, Kind, Text}, agent := Agent}, _Chosen, Cols) ->
    Label = heading(Kind, Agent),
    Room = most(1, Cols - shikisha_width:width(Label) - 1),
    Shown = binary:replace(Text, ~"\n", ~"↵", [global]),
    Tail = shikisha_width:tail(Shown, Room),
    [{[bold], <<Label/binary, Tail/binary, "▏"/utf8>>}];
footer(#{mode := {flow, _, _, _}, note := Note}, _Chosen, _Cols) when Note =/= ~"" ->
    [{[yellow], <<" ", Note/binary>>}];
footer(#{mode := {flow, Id, _, _}} = Ui, _Chosen, _Cols) ->
    case kind(Id, Ui) of
        manual ->
            manual_flow_footer();
        none ->
            manual_flow_footer();
        plan ->
            [
                {
                    [bold, accent],
                    ~" a approve · b build · 1 2 3 size · x reject · s send back · tab file · esc"
                }
            ];
        conduct ->
            [{[bold, accent], ~" a start it · 1 2 3 size · x drop · s answer · tab file · esc"}];
        landing ->
            [{[bold, accent], ~" M merge · x leave it open · s send back · tab file · esc"}];
        _ ->
            flow_footer()
    end;
footer(#{mode := inbox, note := Note}, _Chosen, _Cols) when Note =/= ~"" ->
    [{[yellow], <<" ", Note/binary>>}];
footer(#{mode := inbox, pick := {gate, Id}} = Ui, _Chosen, _Cols) when is_integer(Id) ->
    case kind(Id, Ui) of
        manual ->
            manual_gate_footer();
        none ->
            manual_gate_footer();
        plan ->
            [
                {
                    [bold, accent],
                    ~" enter reads · a approve · b build · 1 2 3 size · x reject · s send back · esc"
                }
            ];
        conduct ->
            [{[bold, accent], ~" enter reads · a start it · 1 2 3 size · x drop · s answer · esc"}];
        landing ->
            [{[bold, accent], ~" enter reads · M merge · x leave it open · s send back · esc"}];
        _ ->
            gate_footer()
    end;
footer(#{mode := inbox, pick := {gate, _}}, _Chosen, _Cols) ->
    gate_footer();
footer(#{mode := inbox, pick := {slot, _}}, _Chosen, _Cols) ->
    [{[bold, yellow], ~" enter reads it · x reject · up down pick · esc back"}];
footer(#{mode := inbox, pick := {_, _}}, _Chosen, _Cols) ->
    [{[bold], ~" enter goes to it · up down pick · esc back"}];
footer(#{mode := inbox}, _Chosen, _Cols) ->
    [{[dim], ~" esc back"}];
footer(#{mode := help}, _Chosen, _Cols) ->
    [{[dim], ~" any key closes this"}];
footer(#{mode := {view, _, _}}, _Chosen, _Cols) ->
    [
        {
            [bold, red],
            ~" a allow · d deny · D deny and say why · up down pgup pgdn scroll · esc back"
        }
    ];
footer(#{note := Note}, _Chosen, _Cols) when Note =/= ~"" ->
    [{[yellow], <<" ", Note/binary>>}];
footer(_Ui, [#{pending := [#{tool := ~"AskUserQuestion", input := Input} | _]}], _Cols) when
    is_map(Input)
->
    case shikisha_proto:questions(~"AskUserQuestion", Input) of
        [#{text := Text} | _] -> [{[bold, accent], format(" a answers · d deny · ~ts", [Text])}];
        none -> [{[bold, red], ~" a allow · d deny · AskUserQuestion"}]
    end;
footer(_Ui, [#{pending := [#{tool := Tool, summary := Summary, lines := 0} | _]}], _Cols) ->
    [{[bold, red], format(" a allow · d deny · ~ts ~ts", [Tool, Summary])}];
footer(_Ui, [#{pending := [#{tool := Tool, summary := Summary} | _]}], _Cols) ->
    [{[bold, red], format(" a allow · d deny · v reads all of it · ~ts ~ts", [Tool, Summary])}];
footer(_Ui, [#{held := true, pending := []}], _Cols) ->
    [{[bold, yellow], ~" this session spent its budget · C renews it and lets it go on"}];
footer(_Ui, _Chosen, _Cols) ->
    [{[dim], <<" ", ?HINTS/binary>>}].

manual_gate_footer() ->
    [{[bold, yellow], ~" enter reads · x reject · esc"}].

manual_flow_footer() ->
    [{[bold, yellow], ~" x reject · tab file · esc"}].

gate_footer() ->
    [
        {
            [bold, accent],
            ~" enter reads it · a approve · x reject · s send back · up down pick · esc back"
        }
    ].

flow_footer() ->
    [
        {
            [bold, accent],
            ~" a approve · x reject · s send back · tab next file, [ the one before · esc back"
        }
    ].

%% The agent is picked with the directory. Its mode is picked with the
%% prompt, where it has modes to pick from.
heading(directory, Agent) ->
    format(" directory (enter for here, tab agent: ~s)> ", [Agent]);
heading({prompt, _Dir, _Mode}, conductor) ->
    ~" first words to the conductor (enter for none)> ";
heading({prompt, _Dir, _Mode} = Kind, Agent) ->
    case shikisha_driver:modes(Agent) of
        [] -> format(" prompt for ~s (enter for none)> ", [Agent]);
        _ -> prompt(Kind)
    end;
heading({answer, _Request, Questions, Answers}, _Agent) ->
    Done = map_size(Answers),
    format(" answer ~b of ~b> ", [Done + 1, Done + length(Questions)]);
heading(Kind, _Agent) ->
    prompt(Kind).

prompt(message) -> ~" message> ";
prompt(flow_directory) -> ~" flow directory (enter for here)> ";
prompt({flow_task, _Dir}) -> ~" task for the flow> ";
prompt({flow_reject, Id}) -> format(" reject flow ~b, why (enter for no reason)> ", [Id]);
prompt({flow_back, Id}) -> format(" send flow ~b back, what to change> ", [Id]);
prompt({reason, _}) -> ~" deny, tell it why (enter for no reason)> ";
prompt(search) -> ~" search the log (enter for none)> ";
prompt(title) -> ~" title> ";
prompt({prompt, _Dir, ~""}) -> ~" prompt (enter for none, tab picks a mode)> ";
prompt({prompt, _Dir, Mode}) -> format(" prompt (enter for none, tab mode: ~ts)> ", [mode(Mode)]).

%% A row is cleared before it is written: a row that fills the width leaves the
%% cursor on its last column, and clearing from there erases that character.
-spec paint([line()]) -> iodata().
paint(Lines) ->
    paint(Lines, 1).

paint([Line | Lines], Row) ->
    [[format("\e[~b;1H\e[K", [Row]), spans(Line)] | paint(Lines, Row + 1)];
paint([], _Row) ->
    [].

spans(Line) ->
    [[[code(Sgr) || Sgr <- Style], Text, ~"\e[0m"] || {Style, Text} <- Line].

%% The log of a session as it is written into the terminal's own scrollback,
%% outside the alternate screen, where the terminal scrolls, searches and
%% copies it. Each line is cleaned as in a frame and left for the terminal to
%% wrap, so a copied line is one line.
-spec transcript(id(), non_neg_integer(), [entry()]) -> iodata().
transcript(Id, First, Entries) ->
    Lines = [Line || Entry <- Entries, {_Kind, Line} <- [kind(Entry)]],
    Head =
        case length(Lines) of
            0 ->
                format("── shikisha · session ~b · no lines kept ──", [Id]);
            Count ->
                format("── shikisha · session ~b · lines ~b to ~b ──", [
                    Id, First, First + Count - 1
                ])
        end,
    Foot = format("── end of session ~b · any key goes back to the console ──", [Id]),
    [
        [spans([{[dim], Head}]), ~"\r\n"],
        [[spans(blanks(clean(Line))), ~"\r\n"] || Line <- Lines],
        spans([{[dim], Foot}])
    ].

%% A style read from somewhere else, as one `paint/1` knows.
-spec style(term()) -> {ok, sgr()} | error.
style(bold = Style) -> {ok, Style};
style(dim = Style) -> {ok, Style};
style(italic = Style) -> {ok, Style};
style(underline = Style) -> {ok, Style};
style(strike = Style) -> {ok, Style};
style(reverse = Style) -> {ok, Style};
style(red = Style) -> {ok, Style};
style(green = Style) -> {ok, Style};
style(yellow = Style) -> {ok, Style};
style(blue = Style) -> {ok, Style};
style(magenta = Style) -> {ok, Style};
style(cyan = Style) -> {ok, Style};
style(accent = Style) -> {ok, Style};
style(tan = Style) -> {ok, Style};
style(ember = Style) -> {ok, Style};
style(violet = Style) -> {ok, Style};
style(lilac = Style) -> {ok, Style};
style(glow = Style) -> {ok, Style};
style(sky = Style) -> {ok, Style};
style(_) -> error.

code(bold) -> ~"\e[1m";
code(dim) -> ~"\e[2m";
code(italic) -> ~"\e[3m";
code(underline) -> ~"\e[4m";
code(strike) -> ~"\e[9m";
code(reverse) -> ~"\e[7m";
code(red) -> ~"\e[31m";
code(green) -> ~"\e[32m";
code(yellow) -> ~"\e[33m";
code(blue) -> ~"\e[34m";
code(magenta) -> ~"\e[35m";
%% Light text on dark grey, whatever the terminal's own colours are: a
%% colour after it in the style still sets the text.
code(shade) -> ~"\e[48;5;236m\e[97m";
code(cyan) -> ~"\e[36m";
%% The accents are asobi.dev's, in 24-bit colour and never as a background:
%% vermilion for what the agent says, tan for the tools it runs, and ember
%% and cream for the light that moves over a working rule. `violet`, `lilac`
%% and `sky` are the names of an earlier palette that logs on disk may hold.
code(accent) -> ~"\e[38;2;255;111;78m";
code(tan) -> ~"\e[38;2;209;143;90m";
code(ember) -> ~"\e[38;2;227;139;31m";
code(glow) -> ~"\e[38;2;251;246;236m";
code(violet) -> code(accent);
code(lilac) -> code(tan);
code(sky) -> code(tan);
%% A style from a newer daemon is drawn plain, not a crash of the console.
code(_Unknown) -> ~"".

-spec reason(term()) -> binary().
reason({at_capacity, Max}) ->
    format("refused: ~b sessions are already live", [Max]);
reason({low_memory, Free}) ->
    format("refused: only ~b MB of memory is free", [Free]);
reason({not_a_directory, Dir}) ->
    format("~ts is not a directory", [Dir]);
reason({not_found, Name}) ->
    format("~ts was not found on the PATH", [Name]);
reason(nothing_pending) ->
    ~"no permission request is waiting";
reason(not_answers) ->
    ~"those answers do not fit the questions, answer them again";
reason(another_request) ->
    ~"that is not the request that is waiting now, read it again";
reason(idle) ->
    ~"nothing to interrupt";
reason(exited) ->
    ~"that session has exited";
reason(not_found) ->
    ~"that session is gone";
reason(invalid_model) ->
    ~"that model is not one this agent may be given (see models in the app env)";
reason(invalid_mode) ->
    ~"that permission mode cannot be set from here";
reason(over_budget) ->
    ~"that session spent its budget; renew it to go on";
reason(not_held) ->
    ~"that session has not spent its budget";
reason(busy) ->
    ~"that session is at work; start over when it is your turn";
reason(handing_over) ->
    ~"that session is writing its handoff";
reason(invalid_text) ->
    ~"that text is not valid UTF-8";
reason(invalid_agent) ->
    ~"that is not an agent";
reason(invalid_flow) ->
    ~"that is not a flow id";
reason(full) ->
    ~"there are 50 notes; forget one first";
reason(too_long) ->
    ~"a note is one line of at most 300 bytes";
reason(no_config_dir) ->
    ~"there is no config directory to keep notes in";
reason(no_daemon) ->
    ~"no daemon is running";
reason(not_owned) ->
    ~"that session was not opened by this conductor";
reason(same_family) ->
    ~"author and reviewer are of the same model family";
reason(not_at_gate) ->
    ~"that flow is not at its gate";
reason(ended) ->
    ~"that flow has ended";
reason(no_flow) ->
    ~"that flow is gone";
reason(no_file) ->
    ~"that file is not one the flow has read";
reason(missing) ->
    ~"that file is gone";
reason(too_big) ->
    ~"that file is larger than 1 MB, read it outside the console";
reason(not_text) ->
    ~"that file is not UTF-8 text";
reason(not_regular) ->
    ~"that is not a regular file";
reason(proposal_changed) ->
    ~"the conductor wrote its proposal again: read it when its turn ends";
reason(invalid_proposal) ->
    ~"the proposal can no longer be read";
reason(proposal_too_long) ->
    ~"the proposal is too long to start a flow from";
reason(use_merge) ->
    ~"its pull request is open: M merges it, x leaves it open";
reason(not_green) ->
    ~"its pull request's checks have not passed";
reason(not_committed) ->
    ~"the author's changes were not committed: send it back or reject it";
reason(no_diff) ->
    ~"its diff could not be made, so it cannot be pushed: send it back or reject it";
reason(not_a_plan) ->
    ~"only a plan flow is built from its gate";
reason(not_approved) ->
    ~"that plan flow has not been approved";
reason(no_git) ->
    ~"git was not found";
reason(not_a_repo) ->
    ~"that directory is in no git repository";
reason(not_a_directory) ->
    ~"that directory is gone";
reason(outside) ->
    ~"the proposal names a repository outside the conductor's directory";
reason(fetch_failed) ->
    ~"git fetch origin failed, so the build would not start from the latest default branch";
reason(no_default_branch) ->
    ~"no main or master branch to build from";
reason(git_failed) ->
    ~"git failed: is the directory in a repository?";
reason(no_worktree) ->
    ~"the worktree could not be made";
reason(Other) ->
    format("~0tp", [Other]).

%% A cluster wider than the frame is drawn and cut by the terminal: a row is
%% never empty because its first character did not fit.
%% Text that is fit to print outside a frame, on a line of its own or as one
%% field of a line. Text that is not UTF-8 is not printed at all.
-spec safe(binary()) -> binary().
safe(Text) ->
    case unicode:characters_to_binary(Text) of
        Text -> re:replace(Text, ?HIDDEN, ~" ", [global, unicode, {return, binary}]);
        _ -> ~"?"
    end.

fit(Line, Cols) ->
    case take(clean(Line), Cols) of
        {[], [{Style, Text} | _]} ->
            {Cluster, _Rest} = shikisha_width:first(Text),
            [{Style, Cluster}];
        {Row, _} ->
            Row
    end.

clean(Line) ->
    joined([{Style, plain(Text)} || {Style, Text} <- Line, Text =/= <<>>], <<>>).

plain(Text) ->
    Blank = re:replace(Text, ?UNSAFE, ~" ", [global, unicode, {return, binary}]),
    re:replace(Blank, ?SILENT, ~"", [global, unicode, {return, binary}]).

%% Joiners are judged by what is shown before them, in the span before too,
%% once everything that is left out is gone.
joined([{Style, Text} | Spans], Before) ->
    case joiners(Text, Before) of
        <<>> -> joined(Spans, Before);
        Kept -> [{Style, Kept} | joined(Spans, last_two(<<Before/binary, Kept/binary>>))]
    end;
joined([], _Before) ->
    [].

joiners(Text, Before) ->
    case binary:match(Text, [~"\x{200d}", ~"\x{fe0e}", ~"\x{fe0f}"]) of
        nomatch -> Text;
        _ -> judged(Text, Before)
    end.

judged(Text, Before) ->
    Size = byte_size(Before),
    case
        re:replace(<<Before/binary, Text/binary>>, ?JOINERS, ~"", [
            global, unicode, {offset, Size}, {return, binary}
        ])
    of
        <<_:Size/binary, Kept/binary>> -> Kept;
        _ -> <<>>
    end.

%% At least the last two characters of a text: a lookbehind of ?JOINERS
%% reads no further back.
last_two(Text) ->
    lead(binary:part(Text, byte_size(Text), -min(8, byte_size(Text)))).

lead(<<2#10:2, _:6, Rest/binary>>) -> lead(Rest);
lead(Text) -> Text.

text(Line) ->
    iolist_to_binary([Text || {_, Text} <- Line]).

join([First | Parts], Separator) ->
    iolist_to_binary([First | [[Separator, Part] || Part <- Parts]]).

%% max/2 and min/2 are typed for any term; these keep an integer an integer.
-spec most(integer(), integer()) -> integer().
most(One, Other) when One >= Other -> One;
most(_One, Other) -> Other.

-spec least(integer(), integer()) -> integer().
least(One, Other) when One =< Other -> One;
least(_One, Other) -> Other.

-spec slice(binary(), non_neg_integer(), non_neg_integer() | infinity) -> binary().
slice(Text, Start, Length) ->
    case string:slice(Text, Start, Length) of
        Slice when is_binary(Slice) -> Slice
    end.

format(Format, Args) ->
    unicode:characters_to_binary(io_lib:format(Format, Args)).
