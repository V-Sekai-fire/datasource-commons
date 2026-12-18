#!/bin/bash
# Iterations x shock propagation x Chebyshev rho: 9 levels x 8 seeds clean, 3 planted defects; clean levels passing
# 8/8, defect cells caught, and the 125 block's ms.
cd "$(dirname "$0")"
for cfg in "3 0 0" "2 0 0" "2 0 300" "2 0 500" "2 0 700" "3 0 300" "3 0 500" "1 0 500"; do
	set -- $cfg
	AVBD_ITERATIONS=$1 AVBD_SHOCK=$2 AVBD_RHO=$3 ./frontier9.sh 0 1 2 3 2>/dev/null > fr_$1_$2_$3.txt
	f=fr_$1_$2_$3.txt
	echo "it=$1 shock=$2 rho=$3 clean $(awk '$1=="defect=0" && $4=="pass=8/8"' $f | wc -l)/9 caught $(awk '$1!="defect=0" && $4=="pass=0/8"' $f | wc -l)/27 | $(awk '$1=="defect=0"{printf "%s%s %s %s  ", $2, $3, $4, $5}' $f)"
done
