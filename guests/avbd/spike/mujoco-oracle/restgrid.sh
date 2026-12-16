#!/bin/bash
# Rest depth and stabilisation candidates through the frontier harness (defects 0-3), one core each.
cd $(dirname $0)
run() { core=$1; tag=$2; shift 2; env "$@" taskset -c $core ./frontier9.sh 0 1 2 3 > rg_$tag.txt 2>/dev/null; }
run 2 base AVBD_REST_UM=2000 &
run 3 r0a990 AVBD_REST_UM=0 &
run 4 r0a900 AVBD_REST_UM=0 AVBD_ALPHA_MILLI=900 &
run 5 r0a800 AVBD_REST_UM=0 AVBD_ALPHA_MILLI=800 &
run 6 r0a700 AVBD_REST_UM=0 AVBD_ALPHA_MILLI=700 &
run 7 r500a900 AVBD_REST_UM=500 AVBD_ALPHA_MILLI=900 &
wait
echo done
