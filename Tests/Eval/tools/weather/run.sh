#!/bin/sh
# Demo weather from data.csv (no network). Arguments also come as --city etc.; here through LOTSE_ARG_*.
city=$(printf '%s' "$LOTSE_ARG_CITY" | tr '[:upper:]' '[:lower:]')
days="${LOTSE_ARG_DAYS:-1}"
unit="${LOTSE_ARG_UNIT:-celsius}"
LC_ALL=C awk -F';' -v city="$city" -v days="$days" -v unit="$unit" '
  $1 == city {
    found = 1
    split("today|tomorrow|the day after tomorrow", names, "|")
    out = "Weather in " $2 ":"
    for (i = 1; i <= days; i++) {
      t = $(2 * i + 2)
      if (unit == "fahrenheit") { t = t * 9 / 5 + 32; u = "°F" } else { u = "°C" }
      out = out (i > 1 ? ";" : "") " " names[i] " " $(2 * i + 1) ", " t " " u
    }
    print out "."
    if ($9 != "") print $9
  }
  END { if (!found) { print "City not found: " city > "/dev/stderr"; exit 1 } }
' data.csv
