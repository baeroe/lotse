#!/bin/sh
# Deterministic demo die for the bench: sides / 2 + 1.
sides="${LOTSE_ARG_SIDES:-6}"
echo "Rolled a d$sides: $((sides / 2 + 1))"
