-module(shikisha_log).

-export([file/1, terse/2]).

-define(LIST_MAX, 16).

-spec file(file:filename_all()) -> logger:handler_config().
file(File) ->
    #{config => #{file => File}, filters => [{terse, {fun ?MODULE:terse/2, []}}]}.

-spec terse(logger:log_event(), term()) -> logger:filter_return().
terse(
    #{msg := {report, #{label := {Behaviour, terminate}, name := Name, reason := Reason}}} = Event,
    _Extra
) ->
    brief(Event, #{crashed => Behaviour, name => shape(Name), reason => shape(Reason)});
terse(#{msg := {report, #{label := {proc_lib, crash}, report := [Info | _]}}} = Event, _Extra) when
    is_list(Info)
->
    brief(Event, #{
        crashed => process,
        pid => proplists:get_value(pid, Info),
        initial_call => shape(proplists:get_value(initial_call, Info)),
        reason => shape(proplists:get_value(error_info, Info))
    });
terse(#{msg := {report, #{label := {supervisor, Context}, report := Report}}} = Event, _Extra) when
    is_list(Report)
->
    brief(Event, #{
        supervisor => shape(proplists:get_value(supervisor, Report)),
        context => Context,
        child => child(proplists:get_value(offender, Report)),
        reason => shape(proplists:get_value(reason, Report))
    });
terse(Event, _Extra) ->
    Event.

brief(#{meta := Meta} = Event, Report) ->
    Event#{msg := {report, Report}, meta := maps:remove(report_cb, Meta)}.

child(Offender) when is_list(Offender) ->
    {proplists:get_value(id, Offender), proplists:get_value(pid, Offender)};
child(_Offender) ->
    undefined.

%% Keeps what names an error (atoms, numbers, printable names and paths) and
%% drops what can hold session text: binaries, maps and long lists.
shape(Term) when is_atom(Term); is_number(Term); is_pid(Term); is_port(Term); is_reference(Term) ->
    Term;
shape(Term) when is_tuple(Term) ->
    list_to_tuple([shape(Part) || Part <- tuple_to_list(Term)]);
shape(Term) when is_list(Term) ->
    case io_lib:printable_list(Term) of
        true -> Term;
        false -> items(Term)
    end;
shape(_Term) ->
    '_'.

items(List) ->
    try length(List) =< ?LIST_MAX of
        true -> [shape(Item) || Item <- List];
        false -> '_'
    catch
        error:badarg -> '_'
    end.
