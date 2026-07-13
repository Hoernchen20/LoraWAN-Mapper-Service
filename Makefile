.PHONY: compile test shell release run clean

compile:
	rebar3 compile

test:
	rebar3 eunit

shell:
	rebar3 shell

release:
	rebar3 as prod release

run: release
	_build/prod/rel/lorawan_mapper/bin/lorawan_mapper foreground

clean:
	rebar3 clean
	rm -rf _build
