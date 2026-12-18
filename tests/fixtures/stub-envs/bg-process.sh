# Test fixture stub-env that spawns a background process leaving fd 3 closed.
# shellcheck disable=SC2217 # detach stdin for the backgrounded sleep process
sleep 30 </dev/null >/dev/null 2>&1 3>&- &
echo $! >"$PWD/bg.pid"
export FIXTURE_MINIMAL=1
