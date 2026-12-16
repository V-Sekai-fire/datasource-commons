#!/usr/bin/env bash
# Step 2 gate: a hand drags cube 5 at 3 m/s through a tower of 5 (scene "drag"); no pair or floor may interpenetrate
# more than 1 mm. Usage: drag_gate.sh <bench> [kernel=1]
B=${1:?bench}; K=${2:-1}; D=$(cd $(dirname $0) && pwd); T=$(mktemp -d)
(cd $T && python3 $D/../differential/scenes.py >/dev/null)
AVBD_START=$T/drag.start AVBD_DRAG=5,3000,0,0 AVBD_TRACE=$T/drag.trace "$B" 1 0 $(cat $T/drag.ticks) 0 0 $K >/dev/null 2>&1
python3 $D/penetration.py $T/drag.trace; r=$?; rm -rf $T; exit $r
