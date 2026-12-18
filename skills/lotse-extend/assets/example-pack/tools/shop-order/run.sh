#!/bin/sh
# Lotse passes the checked arguments as LOTSE_ARG_ORDER / LOTSE_ARG_DETAIL (and as --order … --detail …).
# Result on stdout + exit 0; a problem and what to do on stderr + exit 1.
order=$(printf '%s' "$LOTSE_ARG_ORDER" | tr '[:lower:]' '[:upper:]' | tr -d ' ')
case "$order" in
  SHOP-[0-9]*) ;;
  *) echo "\"$LOTSE_ARG_ORDER\" is not an order number. Ask the user for the number, it looks like SHOP-1001." >&2; exit 1 ;;
esac
awk -F';' -v id="$order" -v detail="${LOTSE_ARG_DETAIL:-short}" '
  $1 == id {
    found = 1
    line = "Order " $1 " for " $2 ": " $3
    if ($4 != "") line = line ", delivery " $4
    print line "."
    if (detail == "items") print "Items: " $5 "."
  }
  END { if (!found) { print "No order " id ". Ask the user to repeat the order number." > "/dev/stderr"; exit 1 } }
' orders.csv
