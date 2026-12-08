#!/bin/sh
# Run every test. Needs wish, tclsh and xvfb-run (for a headless display).
#   tests/run.sh
here=$(cd "$(dirname "$0")" && pwd)
# The tests find ssh, df and zpool through PATH; some archives (and checkouts made on a
# system that does not keep Unix modes) drop the executable bit from these mocks.
chmod +x "$here"/mock/ssh "$here"/mock/df "$here"/mock/zpool \
         "$here"/mock/tclsh_tokyo 2>/dev/null || true
for f in ssh df zpool tclsh_tokyo; do
    if [ ! -x "$here/mock/$f" ]; then
        echo "FAIL  test mock $f is not executable"
        exit 1
    fi
done
tmp=$(mktemp -d "${TMPDIR:-/tmp}/tkrellm-tests.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT INT TERM
fail=0
for t in t_remote t_failures t_data t_locale t_fs_zfs t_cores t_lifecycle t_async t_errors t_settings t_icon t_chart; do
    echo "################ $t"
    home=$(mktemp -d "$tmp/home.XXXXXX")
    log=$tmp/$t.log
    HOME=$home timeout 180 xvfb-run -a -s "-screen 0 700x900x24" wish "$here/$t.tcl" 2>&1 \
        | tee "$log" | grep -E "^(FAIL|==|skip)"
    rm -rf "$home"
    if ! grep -q "^== all" "$log"; then
        fail=1
        echo "---- $t failed; last 25 lines of its log:"
        tail -25 "$log"
    fi
done
echo "################ t_parent_death"
sh "$here/t_parent_death.sh" || fail=1
if [ $fail = 0 ]; then echo "ALL TESTS PASSED"; else echo "SOME TESTS FAILED"; fi
exit $fail
