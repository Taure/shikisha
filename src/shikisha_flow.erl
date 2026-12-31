-module(shikisha_flow).
-behaviour(gen_statem).

-include_lib("kernel/include/file.hrl").
-include_lib("kernel/include/logger.hrl").

-export([start_link/2, info/1, info/2, decide/2, fetch/2]).
-export([roles/1, verdict/1, sized/1, proposal/1, plain/1, mode/1, prompt/1]).
-export([init/1, callback_mode/0, handle_event/4, code_change/4]).
-export([saved/2, look/1, push/6, repush/4]).

-type id() :: pos_integer().
-type state() ::
    preparing
    | briefing
    | talking
    | authoring
    | reviewing
    | waiting
    | at_gate
    | shipping
    | pushing
    | landing
    | merging
    | done
    | rejected
    | failed.
-type kind() :: plan | build | task | conduct.

%% Every token of a review is read again by the author, and the reviewer's
%% own context grows with it each round.
-define(FINDINGS,
    ~"Findings only: no summary of what you read, no praise, nothing about what is fine; at most ten, a few lines each. "
).
%% A reviewer's shell asks the operator for most reads (sed may write, a
%% recursive grep may read secrets); its own read and search tools do not.
-define(READING,
    ~"Read and search with your own file tools, not the shell: a shell command such as sed, cat or grep -r stops to ask the operator. "
).
-type role() :: author | reviewer.
%% What a conductor proposes: the kind of flow, its size, a title, the
%% repository it is for as the conductor wrote it, and the spec the flow
%% starts from.
-type proposal() :: #{
    kind := plan | build | task,
    size := shikisha_config:size(),
    title := binary(),
    repo := binary() | none,
    spec := binary()
}.
%% What the gate shows of a proposal: the repository is the directory the
%% flow would start in.
-type header() :: #{
    kind := plan | build | task,
    size := shikisha_config:size(),
    title := binary(),
    repo => binary()
}.
-type decision() ::
    approve
    | merge
    | hold
    | {reject, binary()}
    | {back, binary()}
    | {size, shikisha_config:size()}.
-type opts() :: #{
    resume => shikisha_flow_store:entry(),
    kind => term(),
    spec => binary(),
    cwd => binary(),
    task => binary(),
    from => shikisha_session:id(),
    author => term(),
    reviewer => term(),
    size => term(),
    since => binary(),
    promoted => boolean(),
    parent => id()
}.
-type info() :: #{
    id := id(),
    kind := kind(),
    turns := non_neg_integer(),
    cost := number(),
    tokens := non_neg_integer(),
    seconds := non_neg_integer(),
    state := state(),
    round := pos_integer(),
    reason := term(),
    cwd := binary(),
    dir := binary(),
    home := binary(),
    author := shikisha_driver:agent(),
    reviewer := shikisha_driver:agent(),
    models := #{role() => binary()},
    size := shikisha_config:size() | none,
    builds := shikisha_config:pair() | none,
    proposal := header() | none,
    sessions := #{role() => shikisha_session:id()},
    from := shikisha_session:id() | none,
    branch := binary() | none,
    base := binary() | none,
    pr := binary() | none,
    files := [binary()],
    order := order(),
    parent := id() | none
}.
%% What a standing order does with the flow: nothing yet, held by the
%% operator, shipped by an order, or merging under it at a time.
-type order() :: none | held | {by, binary()} | {merging, binary(), integer()}.
-type prompt() ::
    {brief, binary()}
    | {author, binary(), binary()}
    | {reviewer, binary(), binary(), binary()}
    | {revise, binary(), binary()}
    | {back, binary(), binary()}
    | {build, binary(), binary(), binary()}
    | {task, binary(), binary(), binary()}
    | {build_reviewer, binary(), binary(), binary(), binary(), binary()}
    | {fix, binary(), binary()}
    | {back_build, binary(), binary()}
    | {land_fix, binary(), binary(), binary(), binary() | none, binary()}
    | {missing, binary()}
    | {stale_report, binary()}
    | {no_verdict, binary()}
    | {conduct, binary(), binary(), binary() | none, iodata()}
    | {unreadable, binary(), binary()}
    | {started, id(), plan | build | task, binary()}
    | {dropped, binary()}
    | {answered, binary()}
    | {child, map(), boolean()}.

-export_type([id/0, state/0, kind/0, decision/0, opts/0, info/0, proposal/0, header/0]).

-define(POLL_MS, 5000).
%% How often a pull request's checks are looked at, and how many looks
%% find none before the flow takes it that the repository runs none, or
%% that gh will not answer.
-define(LAND_MS, 60000).
-define(QUIET_LOOKS, 5).
-define(SLOT_MS, 5000).
%% The most a task may hold: the flows file keeps it.
-define(TASK_BYTES, 65536).
-define(WORKING(State),
    (State =:= briefing orelse State =:= authoring orelse State =:= reviewing orelse
        State =:= shipping orelse State =:= talking)
).
-define(ROUNDS, 3).

-spec start_link(id(), opts()) -> gen_statem:start_ret().
start_link(Id, Opts) ->
    gen_statem:start_link(?MODULE, {Id, Opts}, []).

-spec info(pid()) -> info() | {error, no_flow}.
info(Pid) ->
    info(Pid, infinity).

-spec info(pid(), timeout()) -> info() | {error, no_flow}.
info(Pid, Ms) ->
    try
        call(Pid, info, Ms)
    catch
        exit:_ -> {error, no_flow}
    end.

-spec decide(pid(), decision()) -> ok | {error, atom()}.
decide(Pid, Decision) ->
    try call(Pid, {decide, Decision}) of
        ok -> ok;
        {error, Reason} when is_atom(Reason) -> {error, Reason}
    catch
        exit:_ -> {error, no_flow}
    end.

%% A file of the flow by its name, one the flow has read itself, read again
%% trusting nothing.
-spec fetch(pid(), binary()) -> {ok, binary()} | {error, term()}.
fetch(Pid, Name) ->
    try call(Pid, {file, Name}) of
        {ok, Text} when is_binary(Text) -> {ok, Text};
        {error, Reason} -> {error, Reason}
    catch
        exit:_ -> {error, no_flow}
    end.

%% No spec: what comes back depends on the request (`info()` for `info`,
%% otherwise `ok` or `{error, atom()}`), so each caller says what it expects.
call(Pid, Request) ->
    call(Pid, Request, infinity).

call(Pid, Request, Ms) ->
    gen_statem:call(Pid, Request, Ms).

%% The agents and models of the two roles: those `Opts` names, else the
%% pair the config sets for a plan or for a build of the size asked (medium
%% when none is), else opencode writes and vibe reviews. A role is an agent
%% or `agent:model`, matched against the closed set of agents, and a model
%% must be one the agent may be given. Two models of one family are refused:
%% a review by the model that wrote the work is no review.
-spec roles(map()) ->
    {ok, shikisha_config:pair()}
    | {error,
        invalid_agent
        | invalid_model
        | invalid_mode
        | invalid_key
        | missing_key
        | invalid_entry
        | invalid_size
        | same_family}.
roles(#{kind := conduct}) ->
    case shikisha_config:conductor() of
        #{agent := _Agent} = Conductor ->
            case listed(Conductor) of
                ok -> {ok, #{author => Conductor, reviewer => Conductor}};
                {error, Reason} -> {error, Reason}
            end;
        {error, Reasons} ->
            {error, refused(Reasons)}
    end;
roles(Opts) ->
    maybe
        {ok, Key} ?= key(Opts),
        Pair = shikisha_config:pair(Key),
        {ok, Author} ?= given(author, Opts, Pair),
        {ok, Reviewer} ?= given(reviewer, Opts, Pair),
        ok ?= listed(Author),
        ok ?= listed(Reviewer),
        Reviewed = maps:get(kind, Opts, plan) =/= task,
        case Reviewed andalso shikisha_config:family(Author) =:= shikisha_config:family(Reviewer) of
            true -> {error, same_family};
            false -> {ok, #{author => Author, reviewer => Reviewer}}
        end
    end.

refused([{_Role, Reason} | _]) ->
    refused_reason(Reason);
refused(_Reasons) ->
    invalid_agent.

refused_reason({invalid_key, _Key}) -> invalid_key;
refused_reason(invalid_agent) -> invalid_agent;
refused_reason(invalid_model) -> invalid_model;
refused_reason(invalid_mode) -> invalid_mode;
refused_reason(missing_key) -> missing_key;
refused_reason(invalid_entry) -> invalid_entry;
refused_reason(same_family) -> same_family;
refused_reason(_Reason) -> invalid_agent.

key(#{kind := Kind, size := Name}) when Kind =:= build; Kind =:= task ->
    case shikisha_config:sized(Name) of
        {ok, Size} -> {ok, Size};
        error -> {error, invalid_size}
    end;
key(#{kind := Kind}) when Kind =:= build; Kind =:= task ->
    {ok, medium};
key(#{size := Name}) ->
    case shikisha_config:sized(Name) of
        {ok, _Size} -> {ok, plan};
        error -> {error, invalid_size}
    end;
key(#{}) ->
    {ok, plan}.

given(Role, Opts, Pair) ->
    case Opts of
        #{Role := Name} ->
            override(Role, Name, Pair);
        #{} ->
            configured_given(Role, Pair)
    end.

override(Role, Name, Pair) ->
    case shikisha_config:entry(Role, Name) of
        {ok, Given} ->
            case maps:is_key(mode, Given) of
                true -> {ok, Given};
                false -> keep_mode(Role, Given, Pair)
            end;
        {error, Reason} ->
            {error, refused_reason(Reason)}
    end.

keep_mode(Role, Given, {error, Reasons}) ->
    case [Reason || {Configured, Reason} <- Reasons, Configured =:= Role] of
        [invalid_mode | _] -> {error, invalid_mode};
        _ -> {ok, Given}
    end;
keep_mode(Role, #{agent := Agent, model := Model} = Given, #{author := _, reviewer := _} = Pair) ->
    case maps:get(Role, Pair) of
        #{mode := Chosen} ->
            case shikisha_config:check(Role, Agent, Model, {present, Chosen}) of
                {ok, Kept} -> {ok, Kept};
                {error, Reason} -> {error, refused_reason(Reason)}
            end;
        #{} ->
            {ok, Given}
    end.

configured_given(_Role, {error, Reasons}) ->
    {error, refused(Reasons)};
configured_given(Role, #{author := _, reviewer := _} = Pair) ->
    {ok, maps:get(Role, Pair)}.

listed(#{model := <<>>}) ->
    ok;
listed(#{agent := Agent, model := Model}) ->
    case shikisha_driver:model(Agent, Model) of
        Model -> ok;
        _ -> {error, invalid_model}
    end.

%% The mode a reviewer starts in: one that asks before it changes anything,
%% where its agent has one.
-spec mode(shikisha_driver:agent()) -> binary() | none.
mode(Agent) ->
    Modes = shikisha_driver:modes(Agent),
    case [Mode || Mode <- [~"ask", ~"default"], lists:member(Mode, Modes)] of
        [Mode | _] -> Mode;
        [] -> none
    end.

%% The verdict is the last line of a review that is not blank, and nothing
%% but one of the two exact lines counts.
-spec verdict(binary()) -> accept | revise | none.
verdict(Review) ->
    Lines = [Line || Line <- binary:split(Review, [~"\n", ~"\r\n"], [global]), not blank(Line)],
    case lists:reverse(Lines) of
        [Last | _] when is_binary(Last) ->
            case string:trim(Last) of
                ~"VERDICT: ACCEPT" -> accept;
                ~"VERDICT: REVISE" -> revise;
                _ -> none
            end;
        _ ->
            none
    end.

blank(Line) ->
    string:trim(Line) =:= <<>>.

%% The size of the work as a plan or a review gives it: the last line that
%% is exactly `SIZE: small`, `SIZE: medium` or `SIZE: large`.
-spec sized(binary()) -> shikisha_config:size() | none.
sized(Text) ->
    Lines = [string:trim(Line) || Line <- binary:split(Text, [~"\n", ~"\r\n"], [global])],
    case
        [
            Size
         || <<"SIZE: ", Name/binary>> <- lists:reverse(Lines),
            {ok, Size} <- [shikisha_config:sized(Name)]
        ]
    of
        [Size | _] -> Size;
        [] -> none
    end.

%% A conductor's proposal: `KIND:`, `SIZE:`, `TITLE:` and `REPO:` lines, a
%% blank line, then the spec. Only those names and values are read; the size
%% only picks a pair of the config, and the repository is checked against
%% the conductor's directory by the flow.
-spec proposal(binary()) -> {ok, proposal()} | {error, binary()}.
proposal(Bin) ->
    {Head, Body} = parts(binary:split(Bin, [~"\n", ~"\r\n"], [global])),
    Fields =
        #{
            Name => Value
         || Line <- Head,
            [Key, Text] <- [binary:split(Line, ~":")],
            Name <- [string:trim(Key)],
            Value <- [string:trim(Text)],
            is_binary(Name),
            is_binary(Value)
        },
    Spec = string:trim(iolist_to_binary([[Line, $\n] || Line <- Body])),
    case
        {
            proposed_kind(maps:get(~"KIND", Fields, <<>>)),
            proposed_size(maps:get(~"SIZE", Fields, ~"medium")),
            titled(maps:get(~"TITLE", Fields, <<>>)),
            repo(maps:get(~"REPO", Fields, none))
        }
    of
        {{ok, Kind}, {ok, Size}, {ok, Title}, {ok, Repo}} when is_binary(Spec), Spec =/= <<>> ->
            {ok, #{kind => Kind, size => Size, title => Title, repo => Repo, spec => Spec}};
        {{error, Why}, _, _, _} ->
            {error, Why};
        {_, {error, Why}, _, _} ->
            {error, Why};
        {_, _, {error, Why}, _} ->
            {error, Why};
        {_, _, _, {error, Why}} ->
            {error, Why};
        _ ->
            {error, ~"no spec follows the blank line"}
    end.

-spec parts([binary()]) -> {[binary()], [binary()]}.
parts([Line | Rest]) ->
    case blank(Line) of
        true -> parts(Rest);
        false -> head([Line | Rest])
    end;
parts([]) ->
    {[], []}.

-spec head([binary()]) -> {[binary()], [binary()]}.
head([Line | Rest]) ->
    case blank(Line) of
        true ->
            {[], Rest};
        false ->
            {Head, Body} = head(Rest),
            {[Line | Head], Body}
    end;
head([]) ->
    {[], []}.

-spec proposed_kind(binary()) -> {ok, plan | build | task} | {error, binary()}.
proposed_kind(~"plan") -> {ok, plan};
proposed_kind(~"build") -> {ok, build};
proposed_kind(~"task") -> {ok, task};
proposed_kind(_Kind) -> {error, ~"KIND is not plan, build or task"}.

-spec proposed_size(binary()) -> {ok, shikisha_config:size()} | {error, binary()}.
proposed_size(Name) ->
    case shikisha_config:sized(Name) of
        {ok, Size} -> {ok, Size};
        error -> {error, ~"SIZE is not small, medium or large"}
    end.

-spec titled(binary()) -> {ok, binary()} | {error, binary()}.
titled(Title) when is_binary(Title), Title =/= <<>>, byte_size(Title) =< 200 ->
    case shikisha_proto:valid(Title) andalso plain(Title) of
        true -> {ok, Title};
        false -> {error, ~"TITLE is not one line of text"}
    end;
titled(_Title) ->
    {error, ~"TITLE is missing or longer than 200 bytes"}.

-spec repo(binary() | none) -> {ok, binary() | none} | {error, binary()}.
repo(none) ->
    {ok, none};
repo(Repo) when is_binary(Repo), Repo =/= <<>>, byte_size(Repo) =< 4096 ->
    case shikisha_proto:valid(Repo) andalso plain(Repo) of
        true -> {ok, Repo};
        false -> {error, ~"REPO is not one line of text"}
    end;
repo(_Repo) ->
    {error, ~"REPO is empty or longer than 4096 bytes"}.

%% One line, no control characters: a title is shown in the inbox and saved.
-spec plain(binary()) -> boolean().
plain(Text) ->
    re:run(Text, ~B"[\x00-\x1f\x7f]", [{capture, none}]) =:= nomatch.

%% The prompts of a plan flow. Each names the file to write on its last
%% line, so that nothing is pasted from one session into another.
-spec prompt(prompt()) -> binary().
prompt({brief, Spec}) ->
    iolist_to_binary([
        ~"Hand what we talked about over to a shikisha plan flow. Another model will plan the ",
        ~"work from what you write, and a third will review that plan. Write a spec of what we ",
        ~"decided, short enough to read in two minutes, under these headings: Goal, Decisions, ",
        ~"Constraints, Out of scope, Done when, Open questions. Write only what we agreed or ",
        ~"left open; do not plan the work. Change no file other than the spec.\n\n",
        written(Spec)
    ]);
prompt({author, Task, Plan}) ->
    iolist_to_binary([
        ~"You are the author in a shikisha plan flow. A different model reviews what you write.\n\n",
        ~"Task:\n\n",
        Task,
        ~"\n\nRead the repository's AGENTS.md or CLAUDE.md, and docs/adr/ if it has one. ",
        ~"Write a plan for the task: the goal, the approach, the files to change, the risks, ",
        ~"how it will be tested, and a Tasks section: numbered steps, each small enough ",
        ~"to review on its own. Keep it lean. End the plan with the size of the work on a line ",
        ~"of its own: SIZE: small (a few files, clear tests, little risk), SIZE: medium, or ",
        ~"SIZE: large (many modules, a new design, or real risk). The plan is for this ",
        ~"repository: what another repository needs goes under Follow-ups, as work of its ",
        ~"own. Change no file other than the plan.\n\n",
        written(Plan)
    ]);
prompt({reviewer, Task, Plan, Review}) ->
    iolist_to_binary([
        ~"You are the reviewer in a shikisha plan flow. A different model wrote a plan for this task:\n\n",
        Task,
        ~"\n\nRead the plan at ",
        Plan,
        ~" and the code it touches. Challenge it: what is wrong, missing or risky, ranked by ",
        ~"severity, each with what would break and a fix. ",
        ?READING,
        ?FINDINGS,
        ~"If the plan's SIZE line is wrong, ",
        ~"write the right one (SIZE: small, SIZE: medium or SIZE: large) on a line of its own ",
        ~"above the verdict. Change no file other than the review. ",
        ~"The last line of the review must be exactly VERDICT: ACCEPT or VERDICT: REVISE.\n\n",
        written(Review)
    ]);
prompt({revise, Review, Plan}) ->
    iolist_to_binary([
        ~"The reviewer answered in ",
        Review,
        ~". Write a revised plan that answers every finding, or says why it does not, and ",
        ~"ends with its SIZE line. Change only what the findings need, keep the rest as it ",
        ~"was, and do not repeat the review. Change no other file.\n\n",
        written(Plan)
    ]);
prompt({back, Note, Plan}) ->
    iolist_to_binary([
        ~"The operator sent the plan back with this note:\n\n",
        Note,
        ~"\n\nWrite a revised plan that answers it and ends with its SIZE line. ",
        ~"Change no other file.\n\n",
        written(Plan)
    ]);
prompt({build, Branch, Task, Report}) ->
    implement(~"build", ~"A different model reviews your work.", Branch, Task, Report);
prompt({task, Branch, Task, Report}) ->
    implement(~"task", ~"The operator reads the diff; there is no reviewer.", Branch, Task, Report);
prompt({build_reviewer, Task, Report, Diff, Review, Nonce}) ->
    iolist_to_binary([
        ~"You are the reviewer in a shikisha build flow. A different model implemented this task:\n\n",
        Task,
        ~"\n\nIts report is at ",
        Report,
        ~" and the diff of its branch at ",
        Diff,
        ~". Read both and the code they touch. Challenge the work: bugs, missing tests, rules ",
        ~"of the repository it breaks, ranked by severity, each with what would break and a fix. ",
        ?READING,
        ?FINDINGS,
        ~"Start each finding with its severity: [CRITICAL], [HIGH], [MEDIUM] or [LOW]. ",
        ~"Change no file other than the review. ",
        ~"The line before the last must be exactly HIGHEST ",
        Nonce,
        ~": and the severity of the worst finding in lower case, or none. ",
        ~"The last line of the review must be exactly VERDICT: ACCEPT or VERDICT: REVISE.\n\n",
        written(Review)
    ]);
prompt({fix, Review, Report}) ->
    iolist_to_binary([
        ~"The reviewer answered in ",
        Review,
        ~". Fix every finding or say why not, run the checks again, and write a new ",
        ~"report of what changed since the last one, its first line PR: and the title.\n\n",
        written(Report)
    ]);
prompt({back_build, Note, Report}) ->
    iolist_to_binary([
        ~"The operator sent the work back with this note:\n\n",
        Note,
        ~"\n\nAnswer it, run the checks again, and write a new report, its first line ",
        ~"PR: and the title.\n\n",
        written(Report)
    ]);
prompt({land_fix, Pr, Branch, Note, Checks, Report}) ->
    iolist_to_binary([
        ~"The pull request ",
        Pr,
        ~" of branch ",
        Branch,
        ~" is open. The operator sent it back with this note:\n\n",
        Note,
        ~"\n\n",
        case Checks of
            none -> [];
            _ -> [~"Its checks, failed ones marked fail, are listed in ", Checks, ~". "]
        end,
        ~"Fix it in this worktree and run the checks again. shikisha commits what you leave ",
        ~"and pushes the branch, and the pull request follows it, so do not commit, push or ",
        ~"open a new one. Then write a short report of what changed.\n\n",
        written(Report)
    ]);
prompt({missing, File}) ->
    iolist_to_binary([~"The file was not written. Write it now.\n\n", written(File)]);
prompt({stale_report, File}) ->
    iolist_to_binary([
        ~"The file is unchanged from before this request. Replace it with new output for this ",
        ~"request; do not leave the earlier report or review in place.\n\n",
        written(File)
    ]);
prompt({conduct, Task, Proposal, Standing, Memory}) ->
    iolist_to_binary([
        ~"You are the conductor in shikisha. Talk the work through with the operator: ask ",
        ~"what is unclear, read the code, weigh the options. Change no file other than the ",
        ~"proposal and run nothing that changes anything: shikisha flows do the work, on ",
        ~"models picked by their size.\n\n",
        ~"When you and the operator agree on a piece of work, write a proposal, replacing ",
        ~"any earlier one: a line KIND: task (a small, clear change: one author, no ",
        ~"reviewer, the operator reads the diff), KIND: build (clear enough to implement, ",
        ~"with a reviewer of another model) or KIND: plan (it needs a reviewed plan first), ",
        ~"a line SIZE: small (a few files, clear ",
        ~"tests, little risk), SIZE: medium or SIZE: large (many modules, a new design or real ",
        ~"risk), a line TITLE: and one line, a line REPO: where it is needed (below), then a ",
        ~"blank line and the spec under Goal, Decisions, Constraints, Out of scope and Done ",
        ~"when. A proposal is for one repository: work that spans several is one proposal ",
        ~"for each, in the order they depend on each other, the next written once the ",
        ~"operator has started the one before. Then say in a sentence that it is written.\n\n",
        ~"shikisha shows the proposal to the operator at a gate, and the operator's approval ",
        ~"starts the flow in the repository. You never start a flow, and never ask the ",
        ~"operator to start one by hand or with a command: a proposal is how a flow starts. ",
        ~"Lines that start with shikisha: come from shikisha, not from the operator, and tell ",
        ~"you how the flows go.\n\n",
        ~"Your shikisha tools, where you have them, show the sessions, flows, logs and flow ",
        ~"files. For work too small for a flow, open a session with them; you may send to, ",
        ~"retitle and close only the sessions you opened. A question that reading answers is ",
        ~"yours to answer, or a session's: a flow is for work that commits a change, and one ",
        ~"that commits nothing ends without a pull request.\n\n",
        Memory,
        case Standing of
            none ->
                [
                    ~"The directory you run in is not in a git repository. Every proposal ",
                    ~"names the repository it is for with a line REPO: and the repository's ",
                    ~"path, relative to this directory: shikisha refuses one without it.\n\n"
                ];
            _ ->
                [
                    Standing,
                    ~" A plan or build shikisha starts reads the latest default branch, not ",
                    ~"this checkout: say so where what you read here is older or differs. A ",
                    ~"proposal is for this repository; a line REPO: with a path relative to ",
                    ~"this directory names another one under it.\n\n"
                ]
        end,
        case string:trim(Task) of
            <<>> -> ~"Ask the operator what they want to work on.";
            _ -> [~"The operator says:\n\n", Task]
        end,
        ~"\n\nThe proposal goes to: ",
        Proposal
    ]);
prompt({unreadable, Why, Proposal}) ->
    iolist_to_binary([
        ~"shikisha: the proposal could not be read: ",
        Why,
        ~". Write it again with the KIND, SIZE, TITLE and REPO lines first, a blank line, ",
        ~"then the spec.\n\n",
        written(Proposal)
    ]);
prompt({started, Child, Kind, Repo}) ->
    iolist_to_binary([
        ~"shikisha: the operator started flow ",
        integer_to_binary(Child),
        ~", a ",
        atom_to_binary(Kind),
        ~" in ",
        Repo,
        ~", from your proposal. You will hear here how it goes."
    ]);
prompt({dropped, <<>>}) ->
    ~"shikisha: the operator dropped the proposal.";
prompt({dropped, Reason}) ->
    <<"shikisha: the operator dropped the proposal: ", Reason/binary>>;
prompt({answered, Note}) ->
    <<"shikisha: the operator answered the proposal: ", Note/binary>>;
prompt({child, Info, Again}) ->
    iolist_to_binary([~"shikisha: ", told(Info, Again)]);
prompt({no_verdict, Review}) ->
    iolist_to_binary([
        ~"The review must end with a line that is exactly VERDICT: ACCEPT or VERDICT: REVISE. ",
        ~"Write it again with that line last.\n\n",
        written(Review)
    ]).

implement(Kind, Review, Branch, Task, Report) ->
    iolist_to_binary([
        ~"You are the author in a shikisha ",
        Kind,
        ~" flow, in a git worktree of your own on branch ",
        Branch,
        ~". ",
        Review,
        ~"\n\nTask:\n\n",
        Task,
        ~"\n\nRead the repository's AGENTS.md or CLAUDE.md first. Implement the task with its ",
        ~"tests, and run the repository's checks. Do not commit, push or open a pull request: ",
        ~"when you are done, shikisha commits what you leave in the worktree, with the title ",
        ~"of your report. Write only inside this worktree: make ",
        ~"no other worktree, branch or clone, and change no other repository. Where the task ",
        ~"needs a change in another repository, leave it and say in the report what that ",
        ~"repository needs. Then write a short report, its first line PR: and a title for ",
        ~"the pull request as a conventional commit, then what you changed, the ",
        ~"checks you ran and how each ended, and what is left open.\n\n",
        written(Report)
    ]).

written(File) ->
    [~"Write to: ", File].

%% What the conductor is told of a flow it proposed.
told(#{id := Id, state := State} = Info, Again) ->
    Flow = [
        ~"flow ", integer_to_binary(Id), ~" (", atom_to_binary(maps:get(kind, Info, plan)), ~")"
    ],
    Spent = spent_text(Info),
    case State of
        at_gate ->
            [
                Flow,
                ~" is at its gate: ",
                reason_text(maps:get(reason, Info, none)),
                Spent,
                ~". The operator decides there."
            ];
        waiting ->
            [Flow, ~" waits for a session."];
        done ->
            case {maps:get(pr, Info, none), plan_file(Info)} of
                {Pr, _} when is_binary(Pr), map_get(reason, Info) =:= merged ->
                    [Flow, ~" merged: ", Pr, Spent, ~"."];
                {Pr, _} when is_binary(Pr) ->
                    [Flow, ~" shipped: ", Pr, Spent, ~"."];
                {_, none} ->
                    [Flow, ~" was approved", Spent, ~"."];
                {_, Plan} ->
                    [
                        Flow,
                        ~" was approved",
                        Spent,
                        ~". Its plan is ",
                        Plan,
                        ~". Propose the builds that carry it out, one at a time, each a piece ",
                        ~"a reviewer can judge on its own, with the plan's path in its spec so ",
                        ~"that the builder reads it."
                    ]
            end;
        rejected ->
            [Flow, ~" was rejected."];
        failed ->
            [
                Flow,
                ~" failed: ",
                failure_text(maps:get(reason, Info, none)),
                ~". Tell the operator what went wrong.",
                case Again of
                    true ->
                        [
                            ~" After your next turn the proposal goes back to the operator's ",
                            ~"gate: write it again first if it has to change."
                        ];
                    false ->
                        []
                end
            ];
        _ ->
            [Flow, ~" is ", atom_to_binary(State), ~"."]
    end.

%% The plan an approved plan flow wrote last, by its path.
plan_file(#{kind := plan, home := Home, files := Files}) when is_binary(Home), is_list(Files) ->
    case lists:reverse([Name || <<"plan-", _/binary>> = Name <- Files]) of
        [Last | _] when is_binary(Last) -> shikisha_flow_file:path(Home, Last);
        _ -> none
    end;
plan_file(_Info) ->
    none.

failure_text(not_a_repo) -> ~"its directory is not in a git repository";
failure_text(fetch_failed) -> ~"git fetch origin failed in its repository";
failure_text(no_default_branch) -> ~"its repository has no main or master branch";
failure_text(step_dropped) -> ~"an agent dropped its prompt twice";
failure_text(session_gone) -> ~"a session it opened was closed";
failure_text(no_pr) -> ~"its author wrote no pull request's URL";
failure_text(Reason) -> reason_text(Reason).

reason_text(accepted) ->
    ~"the reviewer accepted it";
reason_text(round_limit) ->
    ~"out of rounds";
reason_text(ready) ->
    ~"the author is done, the diff is in its files";
reason_text(green) ->
    ~"its pull request's checks passed";
reason_text(no_checks) ->
    ~"no check reported on its pull request";
reason_text(red) ->
    ~"a check of its pull request failed";
reason_text(conflict) ->
    ~"its pull request does not merge cleanly";
reason_text(merge_failed) ->
    ~"gh could not merge its pull request";
reason_text(unwatched) ->
    ~"gh gave no answer about its pull request";
reason_text(no_changes) ->
    ~"its author changed nothing";
reason_text(quota_exhausted) ->
    ~"provider quota is exhausted and automatic failover cannot continue; manual review is required";
reason_text(stale_report) ->
    ~"the fallback left its earlier report unchanged";
reason_text(manual_review) ->
    ~"manual review and shipping are required";
reason_text(push_failed) ->
    ~"its branch could not be pushed or its pull request opened";
reason_text(commit_failed) ->
    ~"the author's changes could not be committed";
reason_text(Reason) when is_atom(Reason) -> atom_to_binary(Reason);
reason_text(Reason) ->
    text(Reason).

spent_text(#{turns := Turns, cost := Cost, tokens := Tokens}) when
    is_integer(Turns), is_number(Cost), is_integer(Tokens)
->
    io_lib:format(", ~b turns, ~ts tokens, $~.2f", [
        Turns, shikisha_screen:kilo(Tokens), float(Cost)
    ]);
spent_text(_Info) ->
    <<>>.

callback_mode() ->
    handle_event_function.

%% A flow the last daemon saved goes on in the state it was saved in. A step
%% that was at work is looked at once its session is back.
init({Id, #{resume := #{id := Id, state := State} = Entry}}) ->
    ok = pg:join(shikisha, watchers, self()),
    Given = maps:merge(
        #{
            spec => none,
            fallback => none,
            fallback_seen => none,
            ended => none,
            held => none,
            kept => Entry,
            quiet => 0,
            shown => none,
            order => held,
            nonce => none,
            root => none,
            promoted => false,
            parent => none
        },
        maps:without([state], Entry)
    ),
    resume(Id, State, homed(Given));
init({Id, Opts}) ->
    Kind = kind(Opts),
    maybe
        {ok, Cwd, From} ?= source(Kind, Opts),
        {ok, #{author := Author, reviewer := Reviewer}} ?= roles(Opts),
        ok ?= pg:join(shikisha, watchers, self()),
        Data = #{
            id => Id,
            kind => Kind,
            cwd => Cwd,
            dir => <<>>,
            home => <<>>,
            task => maps:get(task, Opts, <<>>),
            spec => spec(Opts),
            since => since_of(Opts),
            from => From,
            round => 1,
            rounds => rounds(),
            reason => none,
            fallback => none,
            fallback_seen => none,
            agents => #{author => maps:get(agent, Author), reviewer => maps:get(agent, Reviewer)},
            models => #{author => maps:get(model, Author), reviewer => maps:get(model, Reviewer)},
            modes => modes(#{author => Author, reviewer => Reviewer}),
            size => size(Kind, Opts),
            sessions => #{},
            step => none,
            base => none,
            branch => none,
            pr => none,
            shown => none,
            files => [],
            started => erlang:system_time(second),
            ended => none,
            spent => #{},
            held => none,
            kept => none,
            seen => none,
            proposal => none,
            children => #{},
            quiet => 0,
            order => none,
            nonce => none,
            root => root(Kind, Cwd),
            promoted => maps:get(promoted, Opts, false) =:= true,
            parent => parent(Opts)
        },
        initial(started(Kind, Data))
    else
        {error, Reason} -> {stop, {shutdown, Reason}}
    end.

resume(Id, State, {ok, Data}) ->
    case restored(State, Data) of
        ok ->
            ?LOG_INFO(#{msg => flow_resumed, flow => Id, state => State}),
            {ok, State, Data, resume_actions(State)};
        {error, Reason} ->
            ?LOG_WARNING(#{
                msg => flow_restore_refused, flow => Id, state => State, reason => Reason
            }),
            Manual = resume_manual(Reason, Data),
            {ok, at_gate, Manual, []}
    end;
resume(_Id, _State, {error, Reason}) ->
    {stop, {shutdown, Reason}}.

resume_actions(waiting) -> slot();
resume_actions(landing) -> [{next_event, internal, land}];
resume_actions(pushing) -> [{next_event, internal, push}];
resume_actions(State) when ?WORKING(State) -> [{next_event, internal, resumed} | poll()];
resume_actions(_State) -> [].

restored(State, _Data) when State =:= done; State =:= rejected; State =:= failed ->
    ok;
restored(State, Data) ->
    case marked(Data) of
        true ->
            case exact_fallback(Data) of
                true -> marked_restore(State, Data);
                false -> {error, manual_review}
            end;
        false ->
            ordinary_restore(State, Data)
    end.

ordinary_restore(State, Data) ->
    case lists:member(maps:get(reason, Data, none), manual_reasons()) of
        true -> closed_manual(State, Data);
        false -> ok
    end.

marked_restore(at_gate, Data) ->
    case lists:member(maps:get(reason, Data, none), manual_reasons()) of
        true -> closed_manual(at_gate, Data);
        false -> {error, manual_review}
    end;
marked_restore(State, Data) when
    State =:= briefing; State =:= talking; State =:= authoring; State =:= reviewing
->
    marked_working(State, Data);
marked_restore(_State, _Data) ->
    {error, manual_review}.

exact_fallback(#{agents := Agents, models := Models}) ->
    Agents =:= #{author => vibe, reviewer => vibe} andalso
        Models =:= #{author => ~"mistral-5-0-flash", reviewer => ~"mistral-5-0-flash"};
exact_fallback(_Data) ->
    false.

marked_working(State, Data) ->
    Role =
        case State of
            reviewing -> reviewer;
            _ -> author
        end,
    case Data of
        #{
            reason := none,
            held := none,
            fallback_seen := Seen,
            step := #{role := Role, session := Session},
            sessions := Sessions
        } when is_binary(Seen), is_integer(Session), Session > 0, is_map(Sessions) ->
            Valid =
                maps:get(order, Data, held) =:= held andalso
                    maps:get(Role, Sessions, none) =:= Session andalso
                    lists:all(
                        fun(One) -> One =:= author orelse One =:= reviewer end,
                        maps:keys(Sessions)
                    ),
            case Valid of
                true -> ok;
                false -> {error, manual_review}
            end;
        _ ->
            {error, manual_review}
    end.

closed_manual(at_gate, Data) ->
    case Data of
        #{sessions := Sessions, step := none, held := none} when map_size(Sessions) =:= 0 ->
            case maps:get(order, Data, held) of
                held -> ok;
                _ -> {error, manual_review}
            end;
        _ ->
            {error, manual_review}
    end;
closed_manual(_State, _Data) ->
    {error, manual_review}.

manual_reasons() ->
    [quota_exhausted, stale_report, manual_review].

resume_manual(Reason, Data) ->
    Manual = manual_data(Reason, Data),
    case maps:get(kept, Manual, none) of
        none -> Manual;
        _ -> kept(at_gate, Manual)
    end.

initial({ok, State, Data}) -> {ok, State, kept(State, Data)};
initial({ok, State, Data, Actions}) -> {ok, State, kept(State, Data), Actions};
initial(Stop) -> Stop.

modes(Roles) ->
    maps:fold(
        fun
            (Role, #{mode := Chosen}, Modes) -> Modes#{Role => Chosen};
            (_Role, _Given, Modes) -> Modes
        end,
        #{},
        Roles
    ).

kind(#{kind := build}) -> build;
kind(#{kind := task}) -> task;
kind(#{kind := conduct}) -> conduct;
kind(#{}) -> plan.

%% A build or task is of the size it was started with; a plan learns its
%% size from what its author and reviewer write.
size(Kind, Opts) when Kind =:= build; Kind =:= task ->
    case shikisha_config:sized(maps:get(size, Opts, medium)) of
        {ok, Size} -> Size;
        error -> medium
    end;
size(_Kind, _Opts) ->
    none.

spec(#{spec := Spec}) when is_binary(Spec) -> Spec;
spec(#{}) -> none.

since_of(#{since := Since}) when is_binary(Since) -> Since;
since_of(#{}) -> none.

%% A plan is written against the latest default branch, read in a worktree
%% of its own, as the build of it starts from. One that starts from a
%% session has that session write the spec in its own checkout first.
started(plan, #{from := none} = Data) ->
    snapshot(Data),
    {ok, preparing, Data};
started(plan, #{id := Id, cwd := Cwd, from := From} = Data) ->
    case dirs(Cwd, Id, <<>>) of
        {ok, Dir, Home} ->
            Started = Data#{dir := Dir, home := Home},
            _ = event(Started, opened(Started)),
            begun(From, Started);
        {error, Reason} ->
            {stop, {shutdown, Reason}}
    end;
started(conduct, #{id := Id, cwd := Cwd, task := Task} = Data) ->
    case dirs(Cwd, Id, <<>>) of
        {ok, Dir, Home} ->
            Started = Data#{dir := Dir, home := Home},
            _ = event(Started, opened(Started)),
            Proposal = proposal_file(Dir),
            Standing = shikisha_flow_git:standing(Cwd),
            Memory = shikisha_notes:memory(),
            case
                open(author, prompt({conduct, Task, Proposal, Standing, Memory}), Proposal, Started)
            of
                {ok, #{sessions := #{author := Session}} = Opened} ->
                    _ = shikisha:title(
                        Session, <<"conductor of flow ", (integer_to_binary(Id))/binary>>
                    ),
                    {ok, talking, Opened, poll()};
                {error, Reason} ->
                    {stop, {shutdown, Reason}}
            end;
        {error, Reason} ->
            {stop, {shutdown, Reason}}
    end;
started(Kind, #{id := Id, cwd := Cwd} = Data) when Kind =:= build; Kind =:= task ->
    %% A fetch can take seconds, and nobody may wait on the flow meanwhile.
    Self = self(),
    _ = spawn_monitor(fun() -> Self ! {worktree, shikisha_flow_git:worktree(Cwd, Id)} end),
    {ok, preparing, Data}.

snapshot(#{id := Id, cwd := Cwd}) ->
    Self = self(),
    _ = spawn_monitor(fun() -> Self ! {worktree, shikisha_flow_git:snapshot(Cwd, Id)} end),
    ok.

opened(#{agents := #{author := Author, reviewer := Reviewer}, from := From} = Data) ->
    #{models := Models, size := Size} = Data,
    Opened = #{
        event => started,
        author => Author,
        reviewer => Reviewer,
        models => Models,
        size => Size,
        from => From
    },
    case Data of
        #{branch := Branch, base := Base} when is_binary(Branch) ->
            Opened#{branch => Branch, base => Base};
        #{base := Base} when is_binary(Base) ->
            Opened#{base => Base};
        #{} ->
            Opened
    end.

%% The plan's worktree is there: the agents' files go in it, the spec a
%% session wrote goes in the flow's own directory, which it keeps, and the
%% author starts. A directory in no repository is read as it is.
prepared(#{path := Path, base := Base}, #{kind := plan, id := Id, home := Was} = Data) ->
    maybe
        {ok, Dir, Home} ?= dirs(Path, Id, Was),
        Ready = Data#{cwd := Path, dir := Dir, home := Home, base := Base},
        {ok, Task, Briefed} ?= specced(Ready),
        _ =
            case Was of
                <<>> -> event(Briefed, opened(Briefed));
                _ -> event(Briefed, #{event => snapshot, cwd => Path, base => Base})
            end,
        Plan = file(Briefed, plan),
        to(authoring, author, prompt({author, Task, Plan}), Plan, Briefed#{task := Task})
    else
        {error, Reason} -> failed(Reason, Data#{cwd := Path})
    end;
%% The worktree is there: the agents' files go in it, and the author starts.
prepared(#{path := Path, branch := Branch, base := Base}, #{id := Id, kind := Kind} = Data) ->
    maybe
        {ok, Dir, Home} ?= dirs(Path, Id, <<>>),
        Ready = Data#{cwd := Path, dir := Dir, home := Home, branch := Branch, base := Base},
        {ok, Task, Briefed} ?= brief(Ready),
        _ = event(Briefed, opened(Briefed)),
        Report = file(Briefed, report),
        to(authoring, author, prompt({Kind, Branch, Task, Report}), Report, Briefed#{task := Task})
    else
        {error, Reason} -> failed(Reason, Data#{cwd := Path})
    end.

%% Where the agents write, in the worktree `Cwd`, and the flow's own
%% directory, made unless the flow has one.
dirs(Cwd, Id, Was) ->
    maybe
        {ok, Dir} ?= shikisha_flow_file:dir(Cwd, Id),
        _ = shikisha_flow_file:exclude(Cwd),
        {ok, Home} ?=
            case Was of
                <<>> -> shikisha_flow_file:home(Dir);
                _ -> {ok, Was}
            end,
        {ok, Dir, Home}
    end.

%% What the author of a plan is given: the spec a session wrote, copied
%% into the flow's own directory, or the task as it came.
specced(#{spec := none, task := Task} = Data) ->
    {ok, Task, Data};
specced(#{spec := Spec, home := Home} = Data) ->
    File = shikisha_flow_file:path(Home, ~"spec.md"),
    case file:write_file(File, Spec) of
        ok ->
            Task = <<"Plan the work described in the spec at ", File/binary, ".">>,
            {ok, Task, Data#{files := [~"spec.md"], spec := none}};
        {error, Reason} ->
            {error, Reason}
    end.

%% What the author of a build is given: the accepted plan, copied into the
%% flow's own directory, or the task as it came. A plan read on an older
%% default branch says how far it has moved since.
brief(#{spec := none, task := Task} = Data) ->
    {ok, Task, Data};
brief(#{spec := Spec, home := Home, files := Files} = Data) ->
    Plan = shikisha_flow_file:path(Home, ~"plan.md"),
    case file:write_file(Plan, Spec) of
        ok ->
            Task = iolist_to_binary([~"Implement the plan at ", Plan, ~".", since(Data)]),
            {ok, Task, Data#{files := Files ++ [~"plan.md"]}};
        {error, Reason} ->
            {error, Reason}
    end.

since(#{since := Since, base := Base, cwd := Cwd}) when is_binary(Since), Since =/= Base ->
    case shikisha_flow_git:moved(Cwd, Since, Base) of
        {ok, Count} when Count > 0 ->
            [
                ~" The default branch has ",
                integer_to_binary(Count),
                ~" commits that the plan was not written against: check that it still fits ",
                ~"the code before you change anything."
            ];
        _ ->
            []
    end;
since(_Data) ->
    [].

%% Where the flow works and what it starts from: a directory and a task, or
%% a session the operator talked the work through with, which writes the
%% spec first, in its own directory.
source(Kind, #{spec := Spec, cwd := Cwd}) when
    (Kind =:= build orelse Kind =:= task), is_binary(Spec), is_binary(Cwd)
->
    case filelib:is_dir(Cwd) of
        true -> {ok, Cwd, none};
        false -> {error, {not_a_directory, Cwd}}
    end;
source(Kind, #{from := _}) when Kind =:= build; Kind =:= task ->
    {error, invalid_text};
source(conduct, #{cwd := Cwd} = Opts) when is_binary(Cwd) ->
    Task = maps:get(task, Opts, <<>>),
    maybe
        true ?= filelib:is_dir(Cwd) orelse {error, {not_a_directory, Cwd}},
        true ?= is_binary(Task) andalso shikisha_proto:valid(Task) orelse {error, invalid_text},
        {ok, Cwd, none}
    end;
source(conduct, _Opts) ->
    {error, invalid_text};
source(_Kind, #{from := From}) when is_integer(From) ->
    case shikisha:info(From) of
        #{cwd := Cwd, state := State} when State =/= exited -> {ok, Cwd, From};
        #{} -> {error, exited};
        {error, _} -> {error, not_found}
    end;
source(_Kind, #{cwd := Cwd, task := Task}) when is_binary(Cwd), is_binary(Task) ->
    maybe
        true ?= filelib:is_dir(Cwd) orelse {error, {not_a_directory, Cwd}},
        true ?= shikisha_proto:valid(Task) andalso string:trim(Task) =/= <<>> orelse
            {error, invalid_text},
        {ok, Cwd, none}
    end;
source(_Kind, _Opts) ->
    {error, invalid_text}.

begun(none, #{task := Task} = Data) ->
    Plan = file(Data, plan),
    case open(author, prompt({author, Task, Plan}), Plan, Data) of
        {ok, Opened} -> {ok, authoring, Opened, poll()};
        {error, Reason} -> {stop, {shutdown, Reason}}
    end;
begun(From, #{dir := Dir} = Data) ->
    Spec = shikisha_flow_file:path(Dir, ~"spec.md"),
    Step = #{role => sparring, session => From, turns => 0, file => Spec, nudged => false},
    case give(prompt({brief, Spec}), Data#{step := Step}) of
        {ok, Given} -> {ok, briefing, Given, poll()};
        {error, Reason} -> {stop, {shutdown, Reason}}
    end.

rounds() ->
    case application:get_env(shikisha, flow_rounds) of
        {ok, Rounds} when is_integer(Rounds), Rounds > 0 -> Rounds;
        _ -> ?ROUNDS
    end.

poll() ->
    [{{timeout, poll}, ?POLL_MS, poll}].

slot() ->
    [{{timeout, slot}, ?SLOT_MS, slot}].

%% Every event that changes what the flow is has it saved, through the
%% registry, before the next one.
handle_event(Type, Content, State, Data) ->
    persisted(State, guarded(Type, Content, State, Data)).

%% A marked fallback may keep doing local work, but no manual flow may reach
%% an outward action. A closed manual gate answers only reads and decisions;
%% stale orders, timeouts and session events stay silent.
guarded(Type, Content, State, Data) ->
    case manual_needed(Data) of
        false -> handle(Type, Content, State, Data);
        true -> guarded_manual(Type, Content, State, Data)
    end.

guarded_manual({call, _From} = Type, Content, State, Data) when
    State =:= done; State =:= rejected; State =:= failed
->
    handle(Type, Content, State, Data);
guarded_manual(internal, close, State, Data) when
    State =:= done; State =:= rejected; State =:= failed
->
    handle(internal, close, State, Data);
guarded_manual(_Type, _Content, State, _Data) when
    State =:= done; State =:= rejected; State =:= failed
->
    keep_state_and_data;
guarded_manual(Type, Content, at_gate, Data) ->
    case closed_manual(at_gate, Data) of
        ok -> manual_gate_event(Type, Content, Data);
        {error, _} -> manual(manual_review, Data)
    end;
guarded_manual(Type, Content, State, Data) ->
    case
        marked(Data) andalso maps:get(reason, Data, none) =:= none andalso
            lists:member(State, [briefing, talking, authoring, reviewing])
    of
        true -> handle(Type, Content, State, Data);
        false -> manual(manual_review, Data)
    end.

manual_gate_event({call, _From} = Type, info, Data) ->
    handle(Type, info, at_gate, Data);
manual_gate_event({call, _From} = Type, {file, _Name} = Content, Data) ->
    handle(Type, Content, at_gate, Data);
manual_gate_event({call, _From} = Type, {decide, _Decision} = Content, Data) ->
    handle(Type, Content, at_gate, Data);
manual_gate_event(_Type, _Content, _Data) ->
    keep_state_and_data.

persisted(_State, {next_state, Next, Data}) ->
    {next_state, Next, kept(Next, Data)};
persisted(_State, {next_state, Next, Data, Actions}) ->
    {next_state, Next, kept(Next, Data), Actions};
persisted(State, {keep_state, Data}) ->
    {keep_state, kept(State, Data)};
persisted(_State, Result) ->
    Result.

kept(State, #{kept := Kept, id := Id} = Data) ->
    case saved(State, Data) of
        Kept ->
            Data;
        none ->
            Data;
        gone ->
            ok = shikisha_flows:forget(Id),
            Data#{kept := gone};
        Entry ->
            ok = shikisha_flows:keep(Entry),
            Data#{kept := Entry}
    end.

%% What is saved of a flow: what it needs to go on after a restart. A flow
%% that ended is not saved, and one making its worktree not yet.
-spec saved(state(), map()) -> shikisha_flow_store:entry() | none | gone.
saved(State, _Data) when State =:= done; State =:= rejected; State =:= failed ->
    gone;
saved(preparing, _Data) ->
    none;
saved(State, Data) ->
    Keys = [
        id,
        kind,
        cwd,
        dir,
        home,
        task,
        round,
        rounds,
        reason,
        fallback,
        fallback_seen,
        agents,
        models,
        modes,
        size,
        sessions,
        from,
        step,
        base,
        shown,
        branch,
        pr,
        files,
        started,
        spent,
        held,
        seen,
        proposal,
        children,
        parent
    ],
    (maps:with(Keys, Data))#{state => stored(State)}.

%% A merge that was at work when the daemon stopped is looked at again.
-spec stored(state()) ->
    briefing | talking | authoring | reviewing | waiting | at_gate | shipping | pushing | landing.
stored(briefing) -> briefing;
stored(talking) -> talking;
stored(authoring) -> authoring;
stored(reviewing) -> reviewing;
stored(waiting) -> waiting;
stored(at_gate) -> at_gate;
stored(shipping) -> shipping;
stored(pushing) -> pushing;
stored(landing) -> landing;
stored(merging) -> landing.

handle(Type, resumed, State, #{step := #{session := Session, turns := Turns} = Step} = Data) when
    Type =:= internal orelse Type =:= {timeout, resumed}, ?WORKING(State)
->
    case shikisha:info(Session) of
        #{state := idle, ended := quota} = Info ->
            exhausted(State, spend(Session, Info, Data));
        #{state := idle, turns := Now} = Info when Now > Turns ->
            finished(State, spend(Session, Info, Data));
        #{state := idle} when State =:= talking ->
            {keep_state, Data#{step := Step#{turns := Turns}}};
        #{state := idle} ->
            case give(maps:get(prompt, Step), Data) of
                {ok, Given} -> {keep_state, Given};
                {error, Reason} -> failed(Reason, Data)
            end;
        #{state := exited} ->
            failed(session_exited, Data);
        #{} ->
            {keep_state_and_data, [{{timeout, resumed}, ?POLL_MS, resumed}]};
        {error, _} ->
            lost(Data)
    end;
handle(Type, resumed, _State, _Data) when Type =:= internal; Type =:= {timeout, resumed} ->
    keep_state_and_data;
handle({call, From}, info, State, Data) ->
    {keep_state_and_data, [{reply, From, described(State, Data)}]};
handle({call, From}, {file, Name}, _State, #{files := Files, home := Home}) ->
    Reply =
        case is_binary(Name) andalso lists:member(Name, Files) of
            true -> shikisha_flow_file:written(shikisha_flow_file:path(Home, Name));
            false -> {error, no_file}
        end,
    {keep_state_and_data, [{reply, From, Reply}]};
handle({call, From}, {decide, hold}, State, Data) when
    State =/= done, State =/= rejected, State =/= failed
->
    _ = event(Data, #{event => decision, decision => held}),
    notify(Data),
    {keep_state, Data#{order => held}, [{reply, From, ok}, {{timeout, order}, cancel}]};
handle({call, From}, {decide, Decision}, at_gate, Data) ->
    took(decided(Decision, From, Data#{order => held}));
handle({call, From}, {decide, {reject, _} = Decision}, waiting, Data) ->
    decided(Decision, From, Data);
handle({call, From}, {decide, _}, State, _Data) when
    State =:= done; State =:= rejected; State =:= failed
->
    {keep_state_and_data, [{reply, From, {error, ended}}]};
handle({call, From}, {decide, _}, _State, _Data) ->
    {keep_state_and_data, [{reply, From, {error, not_at_gate}}]};
handle(
    info, {shikisha, Session, changed}, State, #{step := #{session := Session}} = Data
) when ?WORKING(State) ->
    settled(Session),
    checked(State, Data);
handle(
    info,
    {shikisha, Session, gone},
    State,
    #{kind := conduct, sessions := #{author := Session}} = Data
) when
    State =/= done
->
    lost(Data);
handle(
    info, {shikisha_flow, Child, changed}, State, #{kind := conduct, children := Children} = Data
) when
    is_map_key(Child, Children), State =/= done
->
    heard(Child, State, Data);
handle(info, {shikisha, Session, gone}, State, #{sessions := Sessions} = Data) when
    ?WORKING(State); State =:= at_gate; State =:= waiting
->
    Step =
        case Data of
            #{step := #{session := Stepped}} -> [Stepped];
            #{} -> []
        end,
    case lists:member(Session, Step ++ maps:values(Sessions)) of
        true -> failed(session_gone, Data);
        false -> keep_state_and_data
    end;
handle(info, {worktree, {ok, #{} = Tree}}, preparing, Data) ->
    prepared(Tree, Data);
handle(info, {worktree, {error, not_a_repo}}, preparing, #{kind := plan, cwd := Cwd} = Data) ->
    prepared(#{path => Cwd, base => none}, Data);
handle(info, {worktree, {error, Reason}}, preparing, Data) ->
    failed(Reason, Data);
handle(info, {'DOWN', _Ref, process, _Pid, Reason}, preparing, Data) when
    Reason =/= normal
->
    failed(no_worktree, Data);
handle(internal, close, _State, Data) ->
    Closed = close(Data),
    notify(Closed),
    {keep_state, Closed};
handle(Type, land, landing, #{fallback := quota} = Data) when
    Type =:= internal; Type =:= {timeout, land}
->
    manual(manual_review, Data);
handle(Type, land, landing, #{pr := Pr}) when Type =:= internal; Type =:= {timeout, land} ->
    Self = self(),
    _ = spawn_monitor(fun() -> Self ! {landed, shikisha_flow:look(Pr)} end),
    keep_state_and_data;
handle(info, {landed, _Looked}, landing, #{fallback := quota} = Data) ->
    manual(manual_review, Data);
handle(info, {landed, Looked}, landing, Data) ->
    looked(Looked, Data);
handle(internal, push, pushing, #{fallback := quota} = Data) ->
    manual(manual_review, Data);
handle(internal, push, pushing, #{cwd := Cwd, branch := Branch, pr := Pr, shown := Shown}) when
    is_binary(Pr)
->
    _ = spawn_monitor(shikisha_flow, repush, [self(), Cwd, Branch, Shown]),
    keep_state_and_data;
handle(internal, push, pushing, #{cwd := Cwd, branch := Branch, shown := Shown} = Data) ->
    {Title, Body} = pull_request(Data),
    case write_pr(Body, Data) of
        {ok, File, Written} ->
            Args = [self(), Cwd, Branch, Shown, Title, File],
            _ = spawn_monitor(shikisha_flow, push, Args),
            {keep_state, Written};
        {error, Reason} ->
            pushed({error, unicode:characters_to_binary(io_lib:format("~p", [Reason]))}, Data)
    end;
handle(info, {pushed, _Pushed}, pushing, #{fallback := quota} = Data) ->
    manual(manual_review, Data);
handle(info, {pushed, Pushed}, pushing, Data) ->
    pushed(Pushed, Data);
handle(info, {'DOWN', _Ref, process, _Pid, Reason}, State, #{fallback := quota} = Data) when
    Reason =/= normal andalso
        (State =:= pushing orelse State =:= landing orelse State =:= merging)
->
    manual(manual_review, Data);
handle(info, {'DOWN', _Ref, process, _Pid, Reason}, pushing, Data) when Reason =/= normal ->
    pushed({error, ~"the push stopped before git and gh answered"}, Data);
handle(info, {merged, _Merged}, merging, #{fallback := quota} = Data) ->
    manual(manual_review, Data);
handle(info, {merged, Merged}, merging, Data) ->
    merged(Merged, Data);
handle(info, {'DOWN', _Ref, process, _Pid, Reason}, landing, _Data) when Reason =/= normal ->
    {keep_state_and_data, land()};
handle(info, {'DOWN', _Ref, process, _Pid, Reason}, merging, Data) when Reason =/= normal ->
    merged({error, ~"the merge stopped before gh answered"}, Data);
handle(info, _Other, _State, _Data) ->
    keep_state_and_data;
handle(internal, {order, _, _}, at_gate, #{fallback := quota}) ->
    keep_state_and_data;
handle(internal, {order, approve, Name}, at_gate, #{reason := accepted} = Data) ->
    _ = event(Data, #{event => decision, decision => approved, order => Name}),
    ship(Data#{order => {by, Name}});
handle(internal, {order, _, _}, _State, _Data) ->
    keep_state_and_data;
handle({timeout, order}, _, at_gate, #{fallback := quota}) ->
    keep_state_and_data;
handle({timeout, order}, {merge, Name}, at_gate, #{reason := green, pr := Pr} = Data) when
    is_binary(Pr)
->
    case {maps:get(order, Data, none), merger(Data)} of
        {{merging, Name, _}, {ok, #{name := Name}}} ->
            _ = event(Data, #{event => decision, decision => merge, order => Name}),
            merge(Data#{order => {by, Name}});
        _ ->
            keep_state_and_data
    end;
handle({timeout, order}, _, _State, _Data) ->
    keep_state_and_data;
handle({timeout, poll}, poll, State, Data) when ?WORKING(State) ->
    case checked(State, Data) of
        keep_state_and_data -> {keep_state_and_data, poll()};
        {next_state, Next, NewData} -> {next_state, Next, NewData, poll()};
        {next_state, Next, NewData, Actions} -> {next_state, Next, NewData, Actions ++ poll()}
    end;
handle({timeout, poll}, poll, _State, _Data) ->
    keep_state_and_data;
handle({timeout, slot}, slot, waiting, #{held := Held} = Data) ->
    #{state := Next, role := Role, prompt := Prompt, file := File} = Held,
    case to(Next, Role, Prompt, File, Data) of
        {next_state, waiting, _Still, _Actions} -> {keep_state_and_data, slot()};
        Moved -> Moved
    end;
handle({timeout, slot}, slot, _State, _Data) ->
    keep_state_and_data.

%% A flow of a build without the build's keys is a plan flow, and one from
%% before flows had a directory of their own gets one (`homed/1`).
code_change(_Old, State, Data, _Extra) ->
    Defaults = #{
        home => <<>>,
        kind => plan,
        spec => none,
        fallback => none,
        fallback_seen => none,
        base => none,
        branch => none,
        pr => none,
        shown => none,
        files => [],
        started => erlang:system_time(second),
        ended => none,
        spent => #{},
        held => none,
        kept => none,
        models => #{author => <<>>, reviewer => <<>>},
        modes => #{},
        size => none,
        seen => none,
        proposal => none,
        children => #{},
        quiet => 0,
        parent => none
    },
    #{spent := Spent} = Merged = maps:merge(Defaults, Data),
    case homed(Merged#{spent := #{Session => counted(Was) || Session := Was <- Spent}}) of
        {ok, Homed} ->
            case restored(State, Homed) of
                ok -> {ok, State, Homed};
                {error, Reason} -> {ok, at_gate, resume_manual(Reason, Homed)}
            end;
        {error, Reason} ->
            Reason
    end.

%% A flow whose own directory is not one of the flows' own, as one from
%% before there were any, wrote where an agent writes: it gets a directory
%% now, and what it showed at its gate is not trusted, so it shows and
%% pushes nothing until a round makes them again.
homed(#{home := Home} = Data) when is_binary(Home), Home =/= <<>> ->
    case shikisha_flow_file:owned(Home) of
        true -> {ok, Data};
        false -> rehomed(Data)
    end;
homed(Data) ->
    rehomed(Data).

rehomed(#{dir := <<>>} = Data) ->
    {ok, Data#{home => <<>>}};
rehomed(#{dir := Dir} = Data) when is_binary(Dir) ->
    case shikisha_flow_file:home(Dir) of
        {ok, Home} -> {ok, Data#{home => Home, files => [], shown => none}};
        {error, Reason} -> {error, Reason}
    end;
rehomed(Data) ->
    {ok, Data#{home => <<>>}}.

%% What a session spent before tokens were counted took none.
counted({Turns, Cost}) -> {Turns, Cost, 0};
counted(Spent) -> Spent.

%% A session says it changed for every line its CLI writes. One look covers
%% all that already came.
settled(Session) ->
    receive
        {shikisha, Session, changed} -> settled(Session)
    after 0 -> ok
    end.

%% Only a confirmed Berget quota ending starts the marked handoff. Any other
%% quota ending, including one from Vibe itself, closes the flow for manual review.
exhausted(State, #{step := #{role := Role, prompt := Prompt, file := File}} = Data) ->
    case marked(Data) of
        true ->
            manual(quota_exhausted, Data);
        false ->
            Fallback = shikisha_config:fallback(),
            Exact = #{agent => vibe, model => ~"mistral-5-0-flash"},
            case berget(Role, Data) andalso Fallback =:= Exact of
                true -> handoff(State, Role, Prompt, File, Data);
                false -> manual(quota_exhausted, Data)
            end
    end;
exhausted(_State, Data) ->
    manual(quota_exhausted, Data).

berget(Role, #{agents := Agents, models := Models}) ->
    maps:get(Role, Agents, none) =:= pi andalso
        case maps:get(Role, Models, <<>>) of
            <<"berget/", _/binary>> -> true;
            _ -> false
        end.

handoff(State, Role, Prompt, File, Data) ->
    case lists:member(State, [briefing, talking, authoring, reviewing]) of
        true -> handoff_open(State, Role, Prompt, File, Data);
        false -> manual(manual_review, Data)
    end.

handoff_open(State, Role, Prompt, File, Data) ->
    Model = ~"mistral-5-0-flash",
    case shikisha_driver:model(vibe, Model) of
        Model ->
            Closed = close(Data),
            Marked = Closed#{
                reason := none,
                fallback := quota,
                fallback_seen := none,
                agents := #{author => vibe, reviewer => vibe},
                models := #{author => Model, reviewer => Model},
                modes := #{},
                held := none,
                order := held
            },
            case open(Role, Prompt, File, Marked) of
                {ok, Opened} ->
                    notify(Opened),
                    {next_state, State, Opened, poll()};
                {error, Why} ->
                    _ = event(Marked, #{event => fallback_failed, reason => text(Why)}),
                    manual(quota_exhausted, Marked)
            end;
        _ ->
            manual(quota_exhausted, Data)
    end.

%% A step is done when its session is idle after a turn it had not had when
%% the step was given to it.
checked(State, #{step := #{session := Session, turns := Turns}} = Data) ->
    case shikisha:info(Session) of
        #{state := idle, ended := quota} = Info ->
            exhausted(State, spend(Session, Info, Data));
        #{state := idle, turns := Now} = Info when Now > Turns ->
            finished(State, spend(Session, Info, Data));
        #{state := idle, ended := dropped} when State =/= talking ->
            dropped(Data);
        #{state := exited} ->
            failed(session_exited, Data);
        #{} ->
            keep_state_and_data;
        {error, _} ->
            lost(Data)
    end.

%% A step whose prompt the session dropped before it ran, as when the agent
%% would not take the model picked, is given once more: the session asks
%% for the model again first. Dropped again, the flow fails.
dropped(#{step := #{nudged := false, prompt := Prompt}} = Data) ->
    case give(Prompt, Data) of
        {ok, #{step := Step} = Given} -> {keep_state, Given#{step := Step#{nudged := true}}};
        {error, Why} -> failed(Why, Data)
    end;
dropped(Data) ->
    failed(step_dropped, Data).

%% A step's session that is no longer there fails the flow, but a
%% conductor's ends it: the operator closed it. A marked fallback always
%% goes to the notified manual gate instead.
lost(#{fallback := quota} = Data) ->
    failed(session_gone, Data);
lost(#{kind := conduct} = Data) ->
    _ = event(Data, #{event => closed}),
    notify(Data),
    {next_state, done, Data#{reason := closed, step := none, ended := erlang:system_time(second)}, [
            {next_event, internal, close}
        ]};
lost(Data) ->
    failed(session_gone, Data).

%% What a session of the flow spent, as it last said. The operator's own
%% session is not counted.
spend(
    Session, #{turns := Turns, cost := Cost} = Info, #{sessions := Sessions, spent := Spent} = Data
) ->
    case lists:member(Session, maps:values(Sessions)) of
        true -> Data#{spent := Spent#{Session => {Turns, Cost, maps:get(tokens, Info, 0)}}};
        false -> Data
    end;
spend(_Session, _Info, Data) ->
    Data.

finished(talking, #{step := #{file := File, session := Session} = Step, spent := Spent} = Given) ->
    {Turns, _Cost, _Tokens} = maps:get(Session, Spent, {0, 0, 0}),
    Data = Given#{step := Step#{turns := Turns}},
    case shikisha_flow_file:written(File) of
        {ok, Bin} ->
            Sha = shikisha_flow_file:sha256(Bin),
            case unchanged(Bin, Data) of
                true ->
                    again(talking, stale_report, File, Data);
                false ->
                    case maps:get(seen, Data) of
                        Sha -> {keep_state, Data};
                        _ -> proposed(Bin, Sha, File, Data)
                    end
            end;
        {error, _} ->
            {keep_state, Data}
    end;
finished(briefing, #{step := #{file := Spec}} = Data) ->
    case read(Spec, Data) of
        {ok, Bin, Read} ->
            Next = Read#{spec := Bin, step := none},
            snapshot(Next),
            notify(Next),
            {next_state, preparing, Next};
        {error, Reason} ->
            again(briefing, Reason, Spec, Data)
    end;
finished(authoring, #{kind := Kind, step := #{file := Authored}} = Data) when
    Kind =:= build; Kind =:= task
->
    case read(Authored, Data) of
        {ok, _Bin, Read} ->
            case commit(Read) of
                ok -> authored(Authored, Read);
                {error, Out} -> gate(commit_failed, kept(commit, Out, Read))
            end;
        {error, Reason} ->
            again(authoring, Reason, Authored, Data)
    end;
finished(authoring, #{step := #{file := Authored}} = Data) ->
    case read(Authored, Data) of
        {ok, Bin, Read} ->
            reviewer(Authored, diffed(planned(Bin, Read)));
        {error, Reason} ->
            again(authoring, Reason, Authored, Data)
    end;
finished(reviewing, #{step := #{file := Review}} = Given) ->
    case read(Review, Given) of
        {ok, Bin, #{round := Round, rounds := Rounds} = Read} ->
            Verdict = verdict(Bin),
            Data = planned(Bin, Read),
            _ = event(Data, #{
                event => verdict, round => Round, verdict => Verdict, size => maps:get(size, Data)
            }),
            case Verdict of
                accept ->
                    gate(accepted, Data);
                revise when Round < Rounds ->
                    Next = Data#{round := Round + 1},
                    File = authored(Next),
                    to(authoring, author, revise_prompt(Review, File, Next), File, Next);
                revise ->
                    gate(round_limit, Data);
                none ->
                    again(reviewing, no_verdict, Review, Data)
            end;
        {error, Reason} ->
            again(reviewing, Reason, Review, Given)
    end;
finished(shipping, Data) ->
    case manual_needed(Data) of
        true -> manual(manual_review, Data);
        false -> shipping(Data)
    end.

shipping(#{step := #{file := Pr}} = Data) ->
    case read(Pr, Data) of
        {ok, Bin, Read} ->
            Url = first_line(Bin),
            _ = event(Read, #{event => shipped, pr => Url}),
            case shikisha_flow_gh:pr(Url) of
                {ok, Github} -> land(Read#{reason := shipped, pr := Github});
                error -> failed(no_pr, Read)
            end;
        {error, Reason} ->
            again(shipping, Reason, Pr, Data)
    end.

%% A send-back of an open pull request comes to the gate with its diff,
%% and is pushed only on approve; a first round goes to the reviewer, or to
%% the gate for a task.
authored(_Authored, #{pr := Pr} = Data) when is_binary(Pr) ->
    gate(ready, diffed(Data));
authored(_Authored, #{kind := task} = Data) ->
    case changed(Data) of
        true -> gate(ready, diffed(Data));
        false -> gate(no_changes, Data)
    end;
authored(Authored, Data) ->
    case changed(Data) of
        true ->
            reviewer(Authored, diffed(Data));
        false ->
            gate(no_changes, Data)
    end.

%% What the author left in the worktree, committed by the flow with the
%% pull request's title: an author whose commands run in a box cannot write
%% the repository.
commit(#{cwd := Cwd} = Data) when is_binary(Cwd) ->
    {Title, _Body} = pull_request(Data),
    case shikisha_flow_git:commit(Cwd, Title) of
        {error, Out} -> {error, Out};
        _ -> ok
    end;
commit(_Data) ->
    ok.

%% A proposal the conductor wrote goes to the gate; one that cannot be read
%% is sent back once, and the same text is not read twice.
proposed(Bin, Sha, File, #{cwd := Cwd} = Data) ->
    case proposal(Bin) of
        {ok, #{kind := Kind, size := Size, title := Title, repo := Named}} ->
            case shikisha_flow_git:repository(Cwd, Named) of
                {ok, Repo} ->
                    case known(File, Bin, Data) of
                        {ok, Read} ->
                            Header = #{kind => Kind, size => Size, title => Title, repo => Repo},
                            _ = event(Read, Header#{event => proposed}),
                            gate(proposed, Read#{seen := Sha, proposal := Header, size := Size});
                        {error, _} ->
                            {keep_state, Data}
                    end;
                {error, Why} ->
                    unreadable(prompt({unreadable, repo_text(Why, Named, Cwd), File}), Sha, Data)
            end;
        {error, Why} ->
            unreadable(prompt({unreadable, Why, File}), Sha, Data)
    end.

unreadable(Prompt, Sha, Data) ->
    case tell(Prompt, Data) of
        {ok, Given} -> {keep_state, Given#{seen := Sha}};
        {error, Why} -> unreadable_error(Why, Sha, Data)
    end.

unreadable_error(Why, _Sha, #{fallback := quota} = Data) ->
    failed(Why, Data);
unreadable_error(_Why, Sha, Data) ->
    {keep_state, Data#{seen := Sha}}.

repo_text(not_a_repo, none, Cwd) ->
    <<Cwd/binary, " is not in a git repository, and a proposal made here names its ",
        "repository with a line REPO: and its path relative to ", Cwd/binary>>;
repo_text(not_a_repo, Named, _Cwd) ->
    <<"REPO ", Named/binary, " is not in a git repository">>;
repo_text(not_a_directory, Named, _Cwd) ->
    <<"REPO ", Named/binary, " is not a directory">>;
repo_text(outside, Named, Cwd) ->
    <<"REPO ", Named/binary, " is not under ", Cwd/binary>>;
repo_text(no_git, _Named, _Cwd) ->
    ~"git is not installed where shikisha looks for it".

%% What an agent wrote, as it was read, kept in the flow's own directory and
%% named among the files that can be read back, as the last of them.
known(File, Bin, #{files := Files, home := Home} = Data) ->
    <<_/binary>> = Name = filename:basename(File),
    _ = event(Data, #{
        event => written,
        file => Name,
        sha256 => shikisha_flow_file:sha256(Bin),
        bytes => byte_size(Bin)
    }),
    case shikisha_flow_file:keep(Home, Name, Bin) of
        ok -> {ok, Data#{files := (Files -- [Name]) ++ [Name]}};
        {error, _} -> {error, not_kept}
    end.

%% Sends a line of shikisha to the conductor. A conductor at work has it
%% after its turn.
tell(Text, #{fallback := quota, step := #{session := _}} = Data) ->
    give(Text, Data);
tell(Text, #{sessions := #{author := Session}} = Data) ->
    case shikisha:send(Session, Text) of
        ok -> {ok, Data};
        {error, _} = Error -> Error
    end;
tell(_Text, _Data) ->
    {error, no_session}.

%% Back to talking, watching for the conductor's next turn.
talk(#{sessions := #{author := Session}, dir := Dir} = Data) ->
    Turns =
        case shikisha:info(Session) of
            #{turns := Now} -> Now;
            _ -> 0
        end,
    Step = #{
        role => author,
        session => Session,
        turns => Turns,
        file => proposal_file(Dir),
        nudged => true,
        prompt => <<>>
    },
    notify(Data),
    {next_state, talking, Data#{step := Step, reason := none, proposal := none}, poll()}.

proposal_file(Dir) ->
    shikisha_flow_file:path(Dir, ~"proposal.md").

%% The flow a proposal asks for, from the text the operator read at the
%% gate: a proposal written again since is refused, and read when the
%% conductor's turn ends. A plan is given the spec in its task, a build in
%% its own directory, so neither reads the proposal file again.
begin_proposed(#{id := Parent, dir := Dir, cwd := Cwd, size := Size, seen := Seen}) ->
    File = proposal_file(Dir),
    maybe
        {ok, Bin} ?= shikisha_flow_file:written(File),
        true ?= shikisha_flow_file:sha256(Bin) =:= Seen orelse {error, proposal_changed},
        {ok, #{kind := Proposed, title := Title, repo := Named, spec := Spec}} ?=
            case proposal(Bin) of
                {ok, Given} -> {ok, Given};
                {error, _} -> {error, invalid_proposal}
            end,
        {ok, Repo} ?= shikisha_flow_git:repository(Cwd, Named),
        Task = <<Title/binary, "\n\n", Spec/binary>>,
        true ?= byte_size(Task) =< ?TASK_BYTES orelse {error, proposal_too_long},
        Sized =
            case Size of
                none -> medium;
                _ -> Size
            end,
        Kind = reviewed_kind(Proposed, Repo, Sized),
        {ok, Child} ?=
            case Kind of
                plan ->
                    shikisha_flows:child(#{
                        kind => plan, cwd => Repo, task => Task, parent => Parent
                    });
                _ ->
                    shikisha_flows:child(#{
                        parent => Parent,
                        kind => Kind,
                        cwd => Repo,
                        spec => Spec,
                        size => Sized,
                        task => Title,
                        promoted => Kind =/= Proposed
                    })
            end,
        {ok, Child, Kind, Repo}
    end.

%% A task a standing order covers starts as a build: an order acts only on
%% reviewed work.
reviewed_kind(task, Repo, Size) ->
    Orders = shikisha_orders:current(),
    Covered =
        case shikisha_flow_git:main(Repo) of
            {ok, Main} ->
                shikisha_orders:covers(
                    Orders, #{kind => task, size => Size, repo => Main}, erlang:system_time(second)
                );
            {error, _} ->
                []
        end,
    case Covered of
        [_ | _] -> build;
        [] -> task
    end;
reviewed_kind(Kind, _Repo, _Size) ->
    Kind.

%% A flow a conductor proposed tells the conductor when it waits on the
%% operator or ends. When one fails while the conductor talks, the proposal
%% is read again after the conductor's next turn, so that it comes back to
%% the gate whether or not it was written again.
heard(Child, State, #{children := Children} = Data) ->
    case shikisha_flows:pid(Child) of
        {ok, Pid} ->
            case info(Pid, 5000) of
                #{state := Now} = Info ->
                    case maps:get(Child, Children) of
                        Now ->
                            keep_state_and_data;
                        _ ->
                            Again = Now =:= failed andalso State =:= talking,
                            Sent =
                                case
                                    lists:member(Now, [at_gate, waiting, done, rejected, failed])
                                of
                                    true -> tell(prompt({child, Info, Again}), Data);
                                    false -> {ok, Data}
                                end,
                            heard_result(Sent, Data, Child, Now, Again)
                    end;
                {error, _} ->
                    keep_state_and_data
            end;
        error ->
            keep_state_and_data
    end.

heard_result({ok, Given}, _Data, Child, Now, Again) ->
    #{children := Children} = Given,
    Seen =
        case Again of
            true -> none;
            false -> maps:get(seen, Given)
        end,
    {keep_state, Given#{children := Children#{Child => Now}, seen := Seen}};
heard_result({error, Why}, #{fallback := quota} = Data, _Child, _Now, _Again) ->
    failed(Why, Data);
heard_result({error, _}, Data, Child, Now, Again) ->
    heard_result({ok, Data}, Data, Child, Now, Again).

%% A plan's size is what its author last wrote, or its reviewer where the
%% reviewer wrote one. A build keeps the size it started with.
planned(Bin, #{kind := plan} = Data) ->
    case sized(Bin) of
        none -> Data;
        Size -> Data#{size := Size}
    end;
planned(_Bin, Data) ->
    Data.

%% Whether the author committed anything on the branch. Where git cannot
%% say, the work goes on as if it had.
changed(#{cwd := Cwd, base := Base}) when is_binary(Base) ->
    shikisha_flow_git:moved(Cwd, Base, ~"HEAD") =/= {ok, 0};
changed(_Data) ->
    true.

%% Approved work is pushed and its pull request opened by the flow itself:
%% no agent turn, and nothing an agent is allowed to push.
ship(Data) ->
    case manual_needed(Data) of
        true ->
            manual(manual_review, Data);
        false ->
            notify(Data),
            {next_state, pushing, Data#{step := none}, [{next_event, internal, push}]}
    end.

%% Run in a process of its own: both reach the network.
%% gh runs outside the worktree, told the repository by name, so that no
%% git of its own reads what an author left there.
-spec push(pid(), binary(), binary(), binary(), binary(), binary()) -> ok.
push(Flow, Cwd, Branch, Shown, Title, File) ->
    Pushed =
        maybe
            {ok, Repo} ?= github(Cwd),
            ok ?= shikisha_flow_git:push(Cwd, Branch, Shown),
            shikisha_flow_gh:open(Repo, Branch, Title, File)
        end,
    Flow ! {pushed, Pushed},
    ok.

github(Cwd) ->
    maybe
        {ok, Url} ?= shikisha_flow_git:origin(Cwd),
        {ok, Repo} ?= shikisha_flow_gh:repo(Url),
        {ok, Repo}
    else
        _ -> {error, ~"origin is not a repository of github.com"}
    end.

%% A branch whose pull request is open, pushed again after a send-back.
-spec repush(pid(), binary(), binary(), binary()) -> ok.
repush(Flow, Cwd, Branch, Shown) ->
    Flow ! {pushed, {again, shikisha_flow_git:push(Cwd, Branch, Shown)}},
    ok.

pushed({again, ok}, Data) ->
    land(Data);
pushed({again, {error, Out}}, Data) ->
    pushed({error, Out}, Data);
pushed({ok, Url}, Data) ->
    _ = event(Data, #{event => shipped, pr => Url}),
    land(Data#{reason := shipped, pr := Url});
pushed({error, Out}, Data) ->
    gate(push_failed, kept(push, Out, Data)).

%% What git said, kept in a file of the flow for the gate.
kept(Kind, Out, #{files := Files} = Data) ->
    File = own(Data, Kind),
    case file:write_file(File, Out) of
        ok ->
            Name = filename:basename(File),
            Data#{files := (Files -- [Name]) ++ [Name]};
        {error, _} ->
            Data
    end.

%% The pull request's title and body: the PR line of the newest report that
%% has one, else the newest commit's subject, else the task; the body is
%% the reports in order, without their PR lines.
pull_request(#{home := Home, files := Files, cwd := Cwd, task := Task}) ->
    Reports = reports(Home, Files),
    Title =
        case newest_title(Reports, none) of
            none -> fallback(Cwd, Task);
            Newest -> Newest
        end,
    {Title, joined([unlined(Bin) || Bin <- Reports])}.

-spec joined([binary()]) -> binary().
joined([First | Rest]) -> iolist_to_binary([First | [[~"\n\n---\n\n", Bin] || Bin <- Rest]]);
joined([]) -> <<>>.

-spec reports(binary(), [binary()]) -> [binary()].
reports(Dir, [<<"report-", _/binary>> = Name | Names]) ->
    case shikisha_flow_file:written(shikisha_flow_file:path(Dir, Name)) of
        {ok, Bin} when is_binary(Bin) -> [Bin | reports(Dir, Names)];
        _ -> reports(Dir, Names)
    end;
reports(Dir, [_Name | Names]) ->
    reports(Dir, Names);
reports(_Dir, []) ->
    [].

-spec newest_title([binary()], binary() | none) -> binary() | none.
newest_title([Bin | Reports], Found) ->
    case pr_line(Bin) of
        {ok, Title} -> newest_title(Reports, Title);
        error -> newest_title(Reports, Found)
    end;
newest_title([], Found) ->
    Found.

-spec pr_line(binary()) -> {ok, binary()} | error.
pr_line(Bin) ->
    case first_line(Bin) of
        <<"PR:", Rest/binary>> -> pr_title(Rest);
        _ -> error
    end.

-spec pr_title(binary()) -> {ok, binary()} | error.
pr_title(Given) ->
    case string:trim(Given) of
        <<C, _/binary>> = Title when C =/= $- ->
            case titled(Title) of
                {ok, Titled} -> {ok, Titled};
                {error, _} -> error
            end;
        _ ->
            error
    end.

fallback(Cwd, Task) ->
    Subject =
        case shikisha_flow_git:subject(Cwd) of
            {ok, Line} -> pr_title(Line);
            {error, _} -> error
        end,
    case Subject of
        {ok, Title} ->
            Title;
        error ->
            case pr_title(sliced(first_line(Task), 120)) of
                {ok, Title} -> Title;
                error -> ~"Work of a shikisha flow"
            end
    end.

-spec unlined(binary()) -> binary().
unlined(Bin) ->
    case pr_line(Bin) of
        {ok, _} ->
            case binary:split(Bin, [~"\n"]) of
                [_, Rest] -> sliced(string:trim(Rest), 60000);
                [_] -> <<>>
            end;
        error ->
            sliced(string:trim(Bin), 60000)
    end.

%% At most `Count` characters of text, cut between characters.
-spec sliced(unicode:chardata(), non_neg_integer()) -> binary().
sliced(Text, Count) ->
    case unicode:characters_to_binary(string:slice(Text, 0, Count)) of
        Cut when is_binary(Cut) -> Cut;
        _ -> <<>>
    end.

%% The body goes to gh as a file, kept among the flow's files so that the
%% operator reads what was sent. GitHub takes at most 65536 characters.
write_pr(Body, #{home := Home, files := Files} = Data) ->
    File = shikisha_flow_file:path(Home, ~"pr.md"),
    Cut = sliced(Body, 60000),
    case file:write_file(File, Cut) of
        ok -> {ok, File, Data#{files := (Files -- [~"pr.md"]) ++ [~"pr.md"]}};
        {error, Reason} -> {error, Reason}
    end.

%% A shipped pull request is watched until its checks end: the flow's
%% sessions are closed meanwhile, and the operator decides at the gate.
land(Data) ->
    case manual_needed(Data) of
        true ->
            manual(manual_review, Data);
        false ->
            Closed = close(Data),
            _ = event(Closed, #{event => landing, pr => maps:get(pr, Closed)}),
            notify(Closed),
            {next_state, landing, Closed#{quiet := 0, reason := shipped}, [
                {next_event, internal, land}
            ]}
    end.

land() ->
    Ms =
        case application:get_env(shikisha, flow_land_ms) of
            {ok, Given} when is_integer(Given), Given > 0 -> Given;
            _ -> ?LAND_MS
        end,
    [{{timeout, land}, Ms, land}].

%% How a pull request stands: its checks, and once they end, whether it is
%% open and merges. Run in a process of its own: `gh` reaches the network.
-spec look(binary()) ->
    {ok, shikisha_flow_gh:checks(), binary(), shikisha_flow_gh:state() | none}
    | {error, term()}.
look(Pr) ->
    case shikisha_flow_gh:checks(Pr) of
        {ok, pending, Table} ->
            {ok, pending, Table, none};
        {ok, Checks, Table} ->
            case shikisha_flow_gh:state(Pr) of
                {ok, State} -> {ok, Checks, Table, State};
                {error, Reason} -> {error, Reason}
            end;
        {error, Reason} ->
            {error, Reason}
    end.

looked({ok, _Checks, _Table, #{state := merged}}, Data) ->
    _ = event(Data, #{event => merged, by => github}),
    {next_state, done, Data#{reason := merged, ended := erlang:system_time(second)}, [
        {next_event, internal, close}
    ]};
looked({ok, _Checks, _Table, #{state := closed}}, Data) ->
    _ = event(Data, #{event => pr_closed}),
    {next_state, done, Data#{reason := pr_closed, ended := erlang:system_time(second)}, [
        {next_event, internal, close}
    ]};
looked({ok, pending, _Table, _State}, Data) ->
    {keep_state, Data#{quiet := 0}, land()};
looked({ok, none, _Table, _State}, #{quiet := Quiet} = Data) when Quiet + 1 < ?QUIET_LOOKS ->
    {keep_state, Data#{quiet := Quiet + 1}, land()};
looked({ok, Checks, Table, #{mergeable := Mergeable}}, Data) ->
    Ready = checked_file(Table, Data),
    case {Checks, Mergeable} of
        {{fail, Failed}, _} ->
            _ = event(Ready, #{event => checks, failed => Failed}),
            gate(red, Ready);
        {_, unknown} ->
            {keep_state, Ready, land()};
        {_, no} ->
            gate(conflict, Ready);
        {pass, yes} ->
            gate(green, Ready);
        {none, yes} ->
            gate(no_checks, Ready)
    end;
looked({error, Reason}, #{id := Id, quiet := Quiet} = Data) ->
    ?LOG_WARNING(#{msg => flow_landing, flow => Id, reason => Reason}),
    case Quiet + 1 < ?QUIET_LOOKS of
        true -> {keep_state, Data#{quiet := Quiet + 1}, land()};
        false -> gate(unwatched, Data)
    end.

%% The checks as `gh` printed them, in the flow's files for the operator and
%% for an author sent back to fix them.
checked_file(<<>>, Data) ->
    Data;
checked_file(Table, #{files := Files} = Data) ->
    File = own(Data, checks),
    case file:write_file(File, Table) of
        ok ->
            Name = filename:basename(File),
            Data#{files := (Files -- [Name]) ++ [Name]};
        {error, _} ->
            Data
    end.

checks_file(#{files := Files} = Data) ->
    File = own(Data, checks),
    case lists:member(filename:basename(File), Files) of
        true -> File;
        false -> none
    end.

merge(Data) ->
    case manual_needed(Data) of
        true -> manual(manual_review, Data);
        false -> ordinary_merge(Data)
    end.

ordinary_merge(#{pr := Pr} = Data) ->
    Self = self(),
    Head =
        case Data of
            #{order := {by, _}, shown := Shown} when is_binary(Shown) -> Shown;
            _ -> none
        end,
    _ = spawn_monitor(fun() -> Self ! {merged, shikisha_flow_gh:merge(Pr, Head)} end),
    notify(Data),
    {next_state, merging, Data#{step := none}, []}.

merged(ok, Data) ->
    _ = event(Data, #{event => merged, by => shikisha}),
    {next_state, done, Data#{reason := merged, ended := erlang:system_time(second)}, [
        {next_event, internal, close}
    ]};
merged({error, Out}, #{files := Files} = Data) ->
    File = own(Data, merge),
    Kept =
        case file:write_file(File, Out) of
            ok ->
                Name = filename:basename(File),
                Data#{files := (Files -- [Name]) ++ [Name]};
            {error, _} ->
                Data
        end,
    gate(merge_failed, Kept).

first_line(Bin) ->
    [Line | _] = binary:split(Bin, [~"\n", ~"\r\n"]),
    string:trim(Line).

%% The file the author writes in the current round.
authored(#{kind := plan} = Data) -> file(Data, plan);
authored(#{kind := _} = Data) -> file(Data, report).

%% The reviewer's step. A review left from before is deleted, and the
%% prompt carries a nonce the review's severity line must repeat: a review
%% another agent wrote never clears a standing order.
reviewer(Authored, Data) ->
    Review = file(Data, review),
    _ =
        case file:read_link_info(Review) of
            {ok, #file_info{type = regular}} -> file:delete(Review);
            _ -> ok
        end,
    Next = Data#{nonce => binary:encode_hex(crypto:strong_rand_bytes(8), lowercase)},
    to(reviewing, reviewer, review_prompt(Authored, Review, Next), Review, Next).

review_prompt(Plan, Review, #{kind := plan, task := Task}) ->
    prompt({reviewer, Task, Plan, Review});
review_prompt(Report, Review, #{kind := build, task := Task} = Data) ->
    prompt({build_reviewer, Task, Report, own(Data, diff), Review, maps:get(nonce, Data, <<>>)}).

revise_prompt(Review, Plan, #{kind := plan}) -> prompt({revise, Review, Plan});
revise_prompt(Review, Report, #{kind := build}) -> prompt({fix, Review, Report}).

back_prompt(Note, Plan, #{kind := plan}) -> prompt({back, Note, Plan});
back_prompt(Note, Report, #{kind := _}) -> prompt({back_build, Note, Report}).

%% The diff of the branch for the reviewer to read, written by the flow so
%% that the reviewer runs nothing.
diffed(#{kind := plan} = Data) ->
    Data;
diffed(#{round := Round, files := Files} = Data) ->
    Diff = own(Data, diff),
    Name = filename:basename(Diff),
    Shown = diff(Diff, Data),
    _ = event(Data, #{event => diff, round => Round, file => Name}),
    Data#{files := (Files -- [Name]) ++ [Name], shown := Shown}.

%% The commit whose diff was written, which is the only one the flow will
%% push; none where the diff could not be made, written, or read back as
%% the gate shows it, and then nothing is pushed.
diff(Diff, #{cwd := Cwd, base := Base}) when is_binary(Base) ->
    maybe
        {ok, Head} ?= shikisha_flow_git:head(Cwd),
        {ok, Patch} ?= shikisha_flow_git:diff(Cwd, Base, Head),
        ok ?= file:write_file(Diff, Patch),
        {ok, Patch} ?= shikisha_flow_file:written(Diff),
        Head
    else
        _ -> unshown(Diff)
    end;
diff(Diff, _Data) ->
    unshown(Diff).

unshown(Diff) ->
    _ = file:write_file(Diff, ~"The diff could not be made, so this flow cannot push.\n"),
    none.

%% A step that did not leave what it was asked for is asked once more, and
%% then goes to the gate as it is.
again(State, Reason, File, #{step := #{nudged := false}} = Data) ->
    Prompt =
        case Reason of
            no_verdict -> {no_verdict, File};
            stale_report -> {stale_report, File};
            _ -> {missing, File}
        end,
    case give(prompt(Prompt), Data) of
        {ok, Given} ->
            {next_state, State, Given#{step := (maps:get(step, Given))#{nudged := true}}};
        {error, Why} ->
            failed(Why, Data)
    end;
again(_State, Reason, _File, Data) ->
    gate(Reason, Data).

decided(Decision, From, Data) ->
    case manual_needed(Data) of
        true -> manual_decided(Decision, From, Data);
        false -> ordinary_decided(Decision, From, Data)
    end.

manual_decided({reject, Reason}, From, Data) when is_binary(Reason) ->
    case shikisha_proto:valid(Reason) of
        true -> ended(rejected, rejected, #{note => Reason}, From, Data);
        false -> {keep_state_and_data, [{reply, From, {error, invalid_text}}]}
    end;
manual_decided(_Decision, From, _Data) ->
    {keep_state_and_data, [{reply, From, {error, manual_review}}]}.

ordinary_decided(approve, From, #{kind := conduct, children := Children} = Data) ->
    case begin_proposed(Data) of
        {ok, Child, Kind, Repo} ->
            _ = event(Data, #{event => decision, decision => approved, flow => Child}),
            _ = tell(prompt({started, Child, Kind, Repo}), Data),
            replied(From, talk(Data#{children := Children#{Child => started}}));
        {error, proposal_changed} ->
            reread(From, Data);
        {error, Reason} ->
            {keep_state_and_data, [{reply, From, {error, reason_atom(Reason)}}]}
    end;
ordinary_decided({reject, Reason}, From, #{kind := conduct} = Data) when is_binary(Reason) ->
    case shikisha_proto:valid(Reason) of
        true ->
            _ = event(Data, #{event => decision, decision => dropped, note => Reason}),
            _ = tell(prompt({dropped, Reason}), Data),
            replied(From, talk(Data));
        false ->
            {keep_state_and_data, [{reply, From, {error, invalid_text}}]}
    end;
ordinary_decided({back, Note}, From, #{kind := conduct} = Data) when
    is_binary(Note), Note =/= <<>>
->
    case shikisha_proto:valid(Note) of
        true ->
            _ = event(Data, #{event => decision, decision => back, note => Note}),
            _ = tell(prompt({answered, Note}), Data),
            replied(From, talk(Data));
        false ->
            {keep_state_and_data, [{reply, From, {error, invalid_text}}]}
    end;
ordinary_decided({size, Name}, From, #{kind := conduct, proposal := #{} = Proposal} = Data) ->
    case shikisha_config:sized(Name) of
        {ok, Size} ->
            _ = event(Data, #{event => decision, decision => size, size => Size}),
            {keep_state, Data#{size := Size, proposal := Proposal#{size := Size}}, [
                {reply, From, ok}
            ]};
        error ->
            {keep_state_and_data, [{reply, From, {error, invalid_size}}]}
    end;
ordinary_decided(merge, From, #{pr := Pr, reason := Reason} = Data) when
    is_binary(Pr), (Reason =:= green orelse Reason =:= no_checks orelse Reason =:= merge_failed)
->
    _ = event(Data, #{event => decision, decision => merge}),
    replied(From, merge(Data));
ordinary_decided(merge, From, _Data) ->
    {keep_state_and_data, [{reply, From, {error, not_green}}]};
ordinary_decided(approve, From, #{pr := Pr, reason := ready, shown := Shown} = Data) when
    is_binary(Pr), is_binary(Shown)
->
    _ = event(Data, #{event => decision, decision => approved}),
    replied(From, ship(Data));
ordinary_decided(approve, From, #{pr := Pr}) when is_binary(Pr) ->
    {keep_state_and_data, [{reply, From, {error, use_merge}}]};
ordinary_decided({back, Note}, From, #{pr := Pr, round := Round, branch := Branch} = Data) when
    is_binary(Pr), is_binary(Note), Note =/= <<>>
->
    case shikisha_proto:valid(Note) of
        true ->
            _ = event(Data, #{event => decision, decision => back, note => Note}),
            Checks = checks_file(Data),
            Next = Data#{round := Round + 1},
            File = authored(Next),
            Prompt = prompt({land_fix, Pr, Branch, Note, Checks, File}),
            replied(From, to(authoring, author, Prompt, File, Next));
        false ->
            {keep_state_and_data, [{reply, From, {error, invalid_text}}]}
    end;
ordinary_decided(approve, From, #{kind := plan} = Data) ->
    ended(done, approved, #{}, From, Data);
ordinary_decided(approve, From, #{kind := Kind, reason := no_changes} = Data) when
    Kind =:= build; Kind =:= task
->
    ended(done, no_changes, #{}, From, Data);
ordinary_decided(approve, From, #{kind := Kind, reason := commit_failed}) when
    Kind =:= build; Kind =:= task
->
    {keep_state_and_data, [{reply, From, {error, not_committed}}]};
ordinary_decided(approve, From, #{kind := Kind, shown := Shown} = Data) when
    (Kind =:= build orelse Kind =:= task), is_binary(Shown)
->
    _ = event(Data, #{event => decision, decision => approved}),
    replied(From, ship(Data));
ordinary_decided(approve, From, #{kind := Kind}) when Kind =:= build; Kind =:= task ->
    {keep_state_and_data, [{reply, From, {error, no_diff}}]};
ordinary_decided({size, Name}, From, #{kind := plan} = Data) ->
    case shikisha_config:sized(Name) of
        {ok, Size} ->
            _ = event(Data, #{event => decision, decision => size, size => Size}),
            {keep_state, Data#{size := Size}, [{reply, From, ok}]};
        error ->
            {keep_state_and_data, [{reply, From, {error, invalid_size}}]}
    end;
ordinary_decided({size, _Name}, From, _Data) ->
    {keep_state_and_data, [{reply, From, {error, not_a_plan}}]};
ordinary_decided({reject, Reason}, From, Data) when is_binary(Reason) ->
    case shikisha_proto:valid(Reason) of
        true -> ended(rejected, rejected, #{note => Reason}, From, Data);
        false -> {keep_state_and_data, [{reply, From, {error, invalid_text}}]}
    end;
ordinary_decided({back, Note}, From, #{round := Round} = Data) when
    is_binary(Note), Note =/= <<>>
->
    case shikisha_proto:valid(Note) of
        true ->
            _ = event(Data, #{event => decision, decision => back, note => Note}),
            Next = Data#{round := Round + 1},
            File = authored(Next),
            replied(From, to(authoring, author, back_prompt(Note, File, Next), File, Next));
        false ->
            {keep_state_and_data, [{reply, From, {error, invalid_text}}]}
    end;
ordinary_decided(_Decision, From, _Data) ->
    {keep_state_and_data, [{reply, From, {error, invalid_text}}]}.

%% The proposal the operator would have started is not the one on disk:
%% the gate shows the new one, and the operator reads it before starting.
reread(From, #{dir := Dir} = Data) ->
    File = proposal_file(Dir),
    Reply = {reply, From, {error, proposal_changed}},
    case shikisha_flow_file:written(File) of
        {ok, Bin} ->
            case proposed(Bin, shikisha_flow_file:sha256(Bin), File, Data) of
                {next_state, State, Next, Actions} -> {next_state, State, Next, [Reply | Actions]};
                {keep_state, Next} -> {keep_state, Next, [Reply]}
            end;
        {error, _} ->
            {keep_state_and_data, [Reply]}
    end.

reason_atom(Reason) when is_atom(Reason) -> Reason;
reason_atom({Reason, _}) when is_atom(Reason) -> Reason;
reason_atom(_Reason) -> invalid_proposal.

replied(From, {next_state, failed, Failed}) ->
    {next_state, failed, Failed, [{reply, From, {error, failed}}]};
replied(From, {next_state, State, Moved, Actions}) ->
    {next_state, State, Moved, [{reply, From, ok} | Actions]}.

%% The operator is answered before the sessions are closed: stopping one
%% can take seconds. The close is the next event, before any other.
ended(State, Decision, Extra, From, Data) ->
    _ = event(Data, Extra#{event => decision, decision => Decision}),
    {next_state, State, Data#{reason := Decision, ended := erlang:system_time(second)}, [
        {reply, From, ok}, {next_event, internal, close}
    ]}.

marked(#{fallback := quota}) -> true;
marked(_Data) -> false.

manual_needed(Data) ->
    marked(Data) orelse
        lists:member(maps:get(reason, Data, none), [quota_exhausted, stale_report, manual_review]).

manual(Reason, Data) ->
    {next_state, at_gate, manual_data(Reason, Data), [{{timeout, order}, cancel}]}.

manual_data(Reason, Data) ->
    _ = event(Data, #{event => gate, reason => Reason, manual => true}),
    Closed = close(Data),
    Held = Closed#{
        reason => manual_reason(Reason),
        held => none,
        order => held
    },
    notify(Held),
    Held.

manual_reason(quota_exhausted) -> quota_exhausted;
manual_reason(stale_report) -> stale_report;
manual_reason(manual_review) -> manual_review;
manual_reason(_Reason) -> manual_review.

gate(Reason, Data) ->
    case manual_needed(Data) of
        true ->
            manual(Reason, Data);
        false ->
            _ = event(Data, #{event => gate, reason => Reason}),
            Gated = Data#{reason := Reason, step := none},
            {Next, Actions} = standing(Gated),
            notify(Next),
            {next_state, at_gate, Next, Actions}
    end.

%% What a standing order does at this gate (`shikisha_orders`): approve an
%% accepted build at once, or merge a green pull request it shipped after the
%% veto window. Nothing for a flow the operator held, or no order covers.
standing(#{fallback := quota} = Data) ->
    {Data#{order => held}, []};
standing(#{reason := accepted, kind := build, shown := Shown, pr := none} = Data) when
    is_binary(Shown)
->
    case maps:get(order, Data, none) of
        held ->
            {Data, []};
        _ ->
            case ordered(Data) of
                {ok, Name} -> {Data, [{next_event, internal, {order, approve, Name}}]};
                {no, Why} -> {unordered(Why, Data), []}
            end
    end;
standing(#{reason := green} = Data) ->
    case {maps:get(order, Data, none), merger(Data)} of
        {{by, Name}, {ok, #{name := Name} = Order}} ->
            Veto = veto(Order),
            At = erlang:system_time(second) + Veto div 1000,
            _ = event(Data, #{event => ordered, act => merge, order => Name, at => At}),
            {Data#{order => {merging, Name, At}}, [{{timeout, order}, Veto, {merge, Name}}]};
        _ ->
            {Data, []}
    end;
standing(Data) ->
    {Data, []}.

%% A decision of the operator's at a gate takes the flow over: no order acts
%% on it after that, and a merge an order had timed is called off.
took({next_state, State, Data, Actions}) ->
    {next_state, State, Data, [{{timeout, order}, cancel} | Actions]};
took({keep_state, Data, Actions}) ->
    {keep_state, Data, [{{timeout, order}, cancel} | Actions]};
took(Other) ->
    Other.

unordered(none, Data) ->
    Data;
unordered(Why, Data) ->
    _ = event(Data, #{event => unordered, reason => Why}),
    Data.

%% An order covers the build, its review clears it, and its diff is small,
%% inside the order's `only` and touches no protected path. The first order
%% of the config that takes it acts; when none does, the reason the first
%% one gave is logged.
ordered(#{cwd := Cwd, base := Base, shown := Shown, nonce := Nonce} = Data) when
    is_binary(Base), is_binary(Nonce)
->
    maybe
        [_ | _] =
            Orders ?=
                case covering(Data) of
                    [] -> {no, none};
                    Covering -> Covering
                end,
        {ok, Review} ?= reviewed(Data),
        true ?=
            shikisha_orders:cleared(shikisha_orders:highest(Review, Nonce)) orelse {no, severity},
        {ok, Paths} ?=
            case shikisha_flow_git:names(Cwd, Base, Shown) of
                {ok, P} -> {ok, P};
                {error, _} -> {no, no_paths}
            end,
        true ?=
            shikisha_orders:small(Paths, filelib:file_size(own(Data, diff))) orelse
            {no, too_large},
        taken(Paths, Orders, none)
    end;
ordered(_Data) ->
    {no, no_base}.

taken(_Paths, [], First) ->
    {no, First};
taken(Paths, [#{name := Name} = Order | Rest], First) ->
    Why =
        case {shikisha_orders:inside(Paths, Order), shikisha_orders:protected(Paths, Order)} of
            {false, _} -> outside;
            {true, {ok, _}} -> protected;
            {true, none} -> taken
        end,
    case {Why, First} of
        {taken, _} -> {ok, Name};
        {_, none} -> taken(Paths, Rest, Why);
        _ -> taken(Paths, Rest, First)
    end.

%% The orders that cover this build now: of its repository, kind and size,
%% not run out, in the config's order.
covering(#{root := Repo, size := Size} = Data) when is_binary(Repo) ->
    Kind =
        case maps:get(promoted, Data, false) of
            true -> task;
            false -> build
        end,
    shikisha_orders:covers(
        shikisha_orders:current(),
        #{kind => Kind, size => Size, repo => Repo},
        erlang:system_time(second)
    );
covering(_Data) ->
    [].

%% The order that shipped this flow, if it still covers it and may merge.
merger(#{order := {by, Name}} = Data) ->
    merger(Name, Data);
merger(#{order := {merging, Name, _}} = Data) ->
    merger(Name, Data);
merger(_Data) ->
    none.

merger(Name, Data) ->
    case
        [
            O
         || #{name := N, acts := Acts} = O <- covering(Data), N =:= Name, lists:member(merge, Acts)
        ]
    of
        [Order | _] -> {ok, Order};
        [] -> none
    end.

%% The main checkout of the repository a build or task starts in, read
%% once, before any agent has written in it.
root(Kind, Cwd) when (Kind =:= build orelse Kind =:= task), is_binary(Cwd) ->
    case shikisha_flow_git:main(Cwd) of
        {ok, Main} -> Main;
        {error, _} -> none
    end;
root(_Kind, _Cwd) ->
    none.

%% The review as the flow kept it when it read the verdict, not the file in
%% the worktree, which an agent can write since.
reviewed(Data) ->
    case shikisha_flow_file:written(own(Data, review)) of
        {ok, Bin} -> {ok, Bin};
        {error, _} -> {no, no_review}
    end.

%% The order's veto window; `order_veto_ms` shortens it for the suites.
veto(#{veto := Veto}) ->
    case application:get_env(shikisha, order_veto_ms) of
        {ok, Ms} when is_integer(Ms), Ms >= 0 -> Ms;
        _ -> Veto
    end.

failed(Reason, Data) ->
    ?LOG_WARNING(#{msg => flow_failed, flow => maps:get(id, Data), reason => Reason}),
    _ = event(Data, #{event => failed, reason => text(Reason)}),
    case manual_needed(Data) of
        true ->
            manual(Reason, Data);
        false ->
            Closed = close(Data#{ended := erlang:system_time(second)}),
            notify(Data),
            {next_state, failed, Closed#{reason := Reason, step := none}}
    end.

%% Hands the next step to the session of `Role`, opening it the first time.
%% A session the daemon has no room for is waited for: the step is held and
%% tried again until there is.
to(State, Role, Prompt, File, #{sessions := Sessions} = Data) ->
    Given =
        case Sessions of
            #{Role := Session} -> sent(Role, Session, Prompt, File, Data);
            #{} -> open(Role, Prompt, File, Data)
        end,
    case Given of
        {ok, #{held := none} = Next} ->
            notify(Next),
            {next_state, State, Next, poll()};
        {ok, Next} ->
            notify(Next),
            {next_state, State, Next#{held := none, reason := none}, poll()};
        {error, {Full, _}} when Full =:= at_capacity; Full =:= low_memory ->
            case marked(Data) of
                true -> manual(Full, Data);
                false -> held(State, Role, Prompt, File, Full, Data)
            end;
        {error, Reason} ->
            failed(Reason, Data)
    end.

held(State, Role, Prompt, File, Full, Data) ->
    case Data of
        #{held := none} ->
            _ = event(Data, #{event => waiting, role => Role, reason => Full}),
            notify(Data);
        #{} ->
            ok
    end,
    Held = #{state => State, role => Role, prompt => Prompt, file => File},
    {next_state, waiting, Data#{held := Held, reason := Full, step := none}, slot()}.

open(Role, Prompt, File, #{sessions := Sessions, cwd := Cwd} = Data) ->
    case opened(Role, Data) of
        {ok, #{agent := Agent, model := Model} = Checked} ->
            Mode =
                case Checked of
                    #{mode := Chosen} -> Chosen;
                    #{} -> default_mode(Role, Agent, maps:get(kind, Data))
                end,
            Given = capture(File, Data),
            Outgoing = outgoing(Prompt, Data),
            Opts = maps:merge(
                #{agent => Agent, cwd => Cwd, prompt => Outgoing},
                maps:from_list(
                    [{mode, Mode} || Mode =/= none] ++
                        [{inputs, Home} || Home <- [maps:get(home, Data)], Home =/= <<>>] ++
                        [{model, Model} || Model =/= <<>>] ++
                        [
                            {conductor, maps:get(id, Data)}
                         || {author, conduct} =:= {Role, maps:get(kind, Data)}
                        ]
                )
            ),
            case shikisha:start_session(Opts) of
                {ok, Session} ->
                    _ = event(Given, #{
                        event => step,
                        role => Role,
                        agent => Agent,
                        model => Model,
                        session => Session
                    }),
                    Step = #{
                        role => Role,
                        session => Session,
                        turns => 0,
                        file => File,
                        nudged => false,
                        prompt => Prompt
                    },
                    {ok, Given#{sessions := Sessions#{Role => Session}, step := Step}};
                {error, Reason} ->
                    {error, Reason}
            end;
        {error, Reason} ->
            {error, Reason}
    end.

opened(Role, Data) ->
    Kind = maps:get(kind, Data),
    case maps:get(modes, Data, #{}) of
        #{} = Modes ->
            case modes_ok(Modes) of
                true -> opened_roles(Role, Kind, Data);
                false -> {error, invalid_mode}
            end;
        _ ->
            {error, invalid_mode}
    end.

opened_roles(Role, task, Data) ->
    validate(Role, task, Data);
opened_roles(Role, Kind, Data) ->
    case [validate(author, Kind, Data), validate(reviewer, Kind, Data)] of
        [{ok, Author}, {ok, Reviewer}] ->
            {ok, maps:get(Role, #{author => Author, reviewer => Reviewer})};
        [Author, Reviewer] ->
            {error, refused_role([Author, Reviewer])}
    end.

modes_ok(Modes) ->
    lists:all(
        fun({Key, Chosen}) ->
            (Key =:= author orelse Key =:= reviewer) andalso is_binary(Chosen)
        end,
        maps:to_list(Modes)
    ).

refused_role([{error, Reason} | _]) -> Reason;
refused_role([{ok, _Role}, {error, Reason}]) -> Reason.

validate(Role, Kind, Data) ->
    Agent = maps:get(Role, maps:get(agents, Data)),
    Model = maps:get(Role, maps:get(models, Data, #{})),
    Mode =
        case maps:get(Role, maps:get(modes, Data, #{}), absent) of
            absent -> absent;
            Chosen -> {present, Chosen}
        end,
    case shikisha_config:check(placement(Role, Kind), Agent, Model, Mode) of
        {ok, Checked} ->
            case listed(Checked) of
                ok -> {ok, Checked};
                {error, Reason} -> {error, Reason}
            end;
        {error, Reason} ->
            {error, Reason}
    end.

placement(_Role, conduct) -> conduct;
placement(Role, _Kind) -> Role.

default_mode(reviewer, Agent, _Kind) -> mode(Agent);
default_mode(author, Agent, conduct) -> mode(Agent);
default_mode(author, _Agent, _Kind) -> none.

sent(Role, Session, Prompt, File, Data) ->
    Step = #{role => Role, session => Session, turns => 0, file => File, nudged => false},
    case give(Prompt, Data#{step := Step}) of
        {ok, Given} ->
            _ = event(Data, #{event => step, role => Role, session => Session}),
            {ok, Given};
        {error, Reason} ->
            {error, Reason}
    end.

%% Sends to the session of the current step, counting its turns first.
give(Prompt, #{step := #{session := Session, file := File} = Step} = Data) ->
    case shikisha:info(Session) of
        #{turns := Turns} ->
            Given = capture(File, Data),
            case shikisha:send(Session, outgoing(Prompt, Data)) of
                ok -> {ok, Given#{step := Step#{turns => Turns, prompt => Prompt}}};
                {error, Reason} -> {error, Reason}
            end;
        {error, Reason} ->
            {error, Reason}
    end.

outgoing(Prompt, #{fallback := quota}) ->
    iolist_to_binary([
        ~"Berget quota is exhausted. Continue the same task in the same worktree with Mistral. ",
        ~"The author and reviewer now use the same model family, so review is degraded. ",
        ~"Do not push, open a pull request or merge one. The operator must review and ship ",
        ~"the work manually.\n\n",
        Prompt
    ]);
outgoing(Prompt, _Data) ->
    Prompt.

read(File, Data) ->
    read(File, Data, keep).

capture(File, #{fallback := quota} = Data) ->
    case read(File, Data, capture) of
        {ok, Bin, _} -> Data#{fallback_seen := sha(Bin)};
        {error, _} -> Data#{fallback_seen := <<>>}
    end;
capture(_File, Data) ->
    Data.

sha(Bin) ->
    binary:encode_hex(crypto:hash(sha256, Bin), lowercase).

unchanged(Bin, #{fallback := quota, fallback_seen := Seen}) when is_binary(Seen) ->
    sha(Bin) =:= Seen;
unchanged(_Bin, #{fallback := quota}) ->
    true;
unchanged(_Bin, _Data) ->
    false.

read(File, Data, Mode) ->
    case shikisha_flow_file:written(File) of
        {ok, Bin} ->
            case Mode of
                capture ->
                    {ok, Bin, Data};
                keep ->
                    case unchanged(Bin, Data) of
                        true ->
                            {error, stale_report};
                        false ->
                            case known(File, Bin, Data) of
                                {ok, Read} -> {ok, Bin, Read};
                                {error, Reason} -> {error, Reason}
                            end
                    end
            end;
        {error, Reason} ->
            {error, Reason}
    end.

%% What the sessions spent is kept before they are stopped, and written to
%% the events with the time the flow took.
close(#{sessions := Sessions} = Data) when map_size(Sessions) =:= 0 ->
    Data#{step := none};
close(#{sessions := Sessions} = Data) ->
    #{spent := BySession} = Spent = spent_now(maps:values(Sessions), Data),
    Roles =
        #{
            Role => Tokens
         || Role := Session <- Sessions, {_, _, Tokens} <- [maps:get(Session, BySession, {0, 0, 0})]
        },
    _ = event(Spent, (maps:remove(id, metrics(Spent)))#{event => spent, roles => Roles}),
    _ = [shikisha:stop_session(Session) || Session <- maps:values(Sessions)],
    Spent#{sessions := #{}, step := none}.

spent_now([Session | Sessions], Data) ->
    spent_now(Sessions, spend(Session, shikisha:info(Session), Data));
spent_now([], Data) ->
    Data.

%% The turns and the cost of the flow's sessions, and the seconds it has run
%% or ran.
metrics(#{id := Id, spent := Spent, started := Started, ended := Ended}) ->
    Until =
        case Ended of
            none -> erlang:system_time(second);
            _ -> Ended
        end,
    #{
        id => Id,
        turns => lists:sum([Turns || _ := {Turns, _, _} <- Spent]),
        cost => lists:sum([Cost || _ := {_, Cost, _} <- Spent]),
        tokens => lists:sum([Tokens || _ := {_, _, Tokens} <- Spent]),
        seconds => max(0, Until - Started)
    }.

%% A file an agent writes this round, in the worktree.
file(#{dir := Dir} = Data, Kind) ->
    shikisha_flow_file:path(Dir, named(Data, Kind)).

%% A file the flow writes this round, in its own directory.
own(#{home := Home} = Data, Kind) ->
    shikisha_flow_file:path(Home, named(Data, Kind)).

named(#{round := Round}, Kind) ->
    iolist_to_binary([atom_to_binary(Kind), $-, integer_to_binary(Round), ~".md"]).

event(#{home := <<>>}, _Event) ->
    ok;
event(#{home := Home, id := Id}, Event) ->
    shikisha_flow_file:event(Home, Event#{flow => Id}).

text(Reason) when is_atom(Reason) -> Reason;
text(Reason) -> iolist_to_binary(io_lib:format("~0p", [Reason])).

notify(#{id := Id}) ->
    _ = [Watcher ! {shikisha_flow, Id, changed} || Watcher <- pg:get_members(shikisha, watchers)],
    ok.

described(State, #{id := Id, round := Round, reason := Reason, cwd := Cwd, dir := Dir} = Data) ->
    Home = maps:get(home, Data),
    #{agents := #{author := Author, reviewer := Reviewer}, sessions := Sessions, from := From} =
        Data,
    #{kind := Kind, branch := Branch, pr := Pr, files := Files, models := Models, size := Size} =
        Data,
    #{turns := Turns, cost := Cost, tokens := Tokens, seconds := Seconds} = metrics(Data),
    #{
        id => Id,
        turns => Turns,
        cost => Cost,
        tokens => Tokens,
        seconds => Seconds,
        kind => Kind,
        branch => Branch,
        base => maps:get(base, Data),
        pr => Pr,
        files => Files,
        state => State,
        round => Round,
        reason => Reason,
        fallback => maps:get(fallback, Data, none),
        cwd => Cwd,
        dir => Dir,
        home => Home,
        author => Author,
        reviewer => Reviewer,
        models => Models,
        size => Size,
        builds => builds(Kind, Size, maps:get(proposal, Data)),
        proposal => maps:get(proposal, Data),
        sessions => Sessions,
        from => From,
        order => shown_order(maps:get(order, Data, none)),
        parent => parent(Data)
    }.

%% The conductor whose proposal started the flow, or that of the plan a
%% build carries out.
parent(#{parent := P}) when is_integer(P), P > 0 -> P;
parent(_) -> none.

shown_order(held) -> held;
shown_order({by, Name}) -> {by, Name};
shown_order({merging, Name, At}) -> {merging, Name, At};
shown_order(_) -> none.

%% The agents and models a build of the plan would run, or the flow a
%% conductor's proposal would start.
builds(plan, none, _Proposal) ->
    shown_pair(medium);
builds(plan, Size, _Proposal) ->
    shown_pair(Size);
builds(conduct, _Size, #{kind := plan}) ->
    shown_pair(plan);
builds(conduct, Size, #{kind := Kind}) when Kind =:= build; Kind =:= task ->
    shown_pair(Size);
builds(_Kind, _Size, _Proposal) ->
    none.

shown_pair(Key) ->
    case shikisha_config:pair(Key) of
        #{author := _, reviewer := _} = Pair -> Pair;
        {error, _Reasons} -> none
    end.
