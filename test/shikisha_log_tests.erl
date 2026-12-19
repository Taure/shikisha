-module(shikisha_log_tests).

-include_lib("eunit/include/eunit.hrl").

event(Report) ->
    #{level => error, msg => {report, Report}, meta => #{report_cb => fun gen_statem:format_log/2}}.

statem_test() ->
    Stack = [{shikisha_session, add, [[~"secret"], #{log => [~"secret"]}], [{file, "s.erl"}]}],
    #{msg := {report, Report}, meta := Meta} = shikisha_log:terse(
        event(#{
            label => {gen_statem, terminate},
            name => self(),
            queue => [{{call, from}, {send, ~"secret"}}],
            state => {idle, #{log => [~"secret"]}},
            reason => {error, function_clause, Stack}
        }),
        []
    ),
    ?assertEqual(
        #{
            crashed => gen_statem,
            name => self(),
            reason =>
                {error, function_clause, [{shikisha_session, add, [['_'], '_'], [{file, "s.erl"}]}]}
        },
        Report
    ),
    ?assertEqual(#{}, Meta).

server_test() ->
    #{msg := {report, Report}} = shikisha_log:terse(
        event(#{
            label => {gen_server, terminate},
            name => shikisha_fleet,
            last_message => {start, #{prompt => ~"secret"}},
            state => #{},
            reason => {{badmatch, ~"secret"}, []}
        }),
        []
    ),
    ?assertEqual(
        #{crashed => gen_server, name => shikisha_fleet, reason => {{badmatch, '_'}, []}}, Report
    ).

process_test() ->
    Info = [
        {initial_call, {shikisha_conn, init, ['Argument__1']}},
        {pid, self()},
        {error_info, {exit, {accept, emfile}, []}},
        {messages, [{tcp, port, ~"secret"}]},
        {dictionary, [{secret, ~"secret"}]}
    ],
    #{msg := {report, Report}} = shikisha_log:terse(
        event(#{label => {proc_lib, crash}, report => [Info, []]}), []
    ),
    ?assertEqual(
        #{
            crashed => process,
            pid => self(),
            initial_call => {shikisha_conn, init, ['Argument__1']},
            reason => {exit, {accept, emfile}, []}
        },
        Report
    ).

supervisor_test() ->
    Offender = [{pid, self()}, {id, shikisha_session}, {mfargs, {m, f, [#{prompt => ~"secret"}]}}],
    #{msg := {report, Report}} = shikisha_log:terse(
        event(#{
            label => {supervisor, child_terminated},
            report => [
                {supervisor, {local, shikisha_session_sup}},
                {errorContext, child_terminated},
                {reason, {not_a_socket, "/tmp/notes"}},
                {offender, Offender}
            ]
        }),
        []
    ),
    ?assertEqual(
        #{
            supervisor => {local, shikisha_session_sup},
            context => child_terminated,
            child => {shikisha_session, self()},
            reason => {not_a_socket, "/tmp/notes"}
        },
        Report
    ).

shape_test() ->
    Long = lists:duplicate(17, a),
    #{msg := {report, #{reason := Reason}}} = shikisha_log:terse(
        event(#{
            label => {gen_server, terminate},
            name => x,
            reason => {~"b", #{}, Long, [a | tail()], fun() -> ok end, 1.5, [a, {~"b"}]}
        }),
        []
    ),
    ?assertEqual({'_', '_', '_', '_', '_', 1.5, [a, {'_'}]}, Reason).

other_test() ->
    Own = #{level => info, msg => {report, #{msg => session_started, id => 1}}, meta => #{}},
    ?assertEqual(Own, shikisha_log:terse(Own, [])),
    Text = #{level => info, msg => {string, "hello"}, meta => #{}},
    ?assertEqual(Text, shikisha_log:terse(Text, [])).

%% Untyped, so the improper list it ends is not a type error.
tail() ->
    b.
