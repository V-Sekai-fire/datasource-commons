# drag-launch frontier record

1. Levels, checks, planted defects and winner rule written; players live-100, cap-6, cap-10, 1.25×hand-min2. live 28/48,
   caps 21/48, hand-min2 28/48. S2 (end-of-tick distance) caught no-seedDriven 1/8: not calibrated.
2. Mutated S2 to a swept test (the held cube's path over a tick). Find rate 1/8 → 2/8: kept, still not calibrated.
3. Mutated the hand player's minimum speed 2 → 3 → 4 m/s: 28 → 38 → 37. Kept 3 m/s: frontier success rose 28 → 38.
4. Put it in the engine (`holdPoses`, the hand speed from `cube_hold_targets`): 38/48, cell for cell the same. The
   recorded live drag: worst neighbour 56.69 m → 0.34 m.
