#!/bin/sh
# If the display dies without a chance to clean up (kill -9), the agent must not linger: its
# stdin closes, and it exits by itself and kills its background commands.
here=$(cd "$(dirname "$0")" && pwd)
tclsh "$here/agent_harness.tcl" 60 >/dev/null 2>&1 &
harness=$!
sleep 3
agent=$(pgrep -P $harness tclsh | head -1)
if [ -z "$agent" ]; then echo "FAIL  could not find the agent process"; exit 1; fi
echo "agent pid $agent is running under harness $harness"
kill -9 $harness
i=0
while [ $i -lt 40 ]; do
    kill -0 $agent 2>/dev/null || { echo "ok    agent exited by itself after its parent was killed"; exit 0; }
    sleep 0.1; i=$((i+1))
done
echo "FAIL  agent still running 4 s after its parent died"; kill -9 $agent; exit 1
