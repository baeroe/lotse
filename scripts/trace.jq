# Messprotokoll als Gespräch lesen: jq -s -r -f scripts/trace.jq trace-YYYY-MM-DD.jsonl
# Sortiert nach `seq` (Freigabe vor der Antwort darauf); ältere Zeilen ohne `seq` zuerst.
def time: .t[0:19] + "Z" | fromdate | strflocaltime("%H:%M:%S");
def short: tostring | split("\n")[0] | if length > 120 then .[0:120] + " …" else . end;
sort_by(.seq // 0) | .[] |
time + " " + (
  if .kind == "turn" then
    if .event == "start" then "──── Zug ────" else "──── Ende: \(.reason), \(.steps) Schritte ────" end
  elif .kind == "user" then "Du: \(.text)" + (if .via then " [\(.via)]" else "" end) + (if .context then "\n         \(.context)" else "" end)
  elif .kind == "assistant" and .text != "" then "Lotse: \(.text)"
  elif .kind == "approval" then
    "Freigabe (" + (if .asked then "gefragt: \(.reason)" else "angekündigt" end)
    + ({"ask": ", Modus Alles fragen", "bypass": ", Modus Bypass", "noQuestions": ", Modus Bypass", "unrestricted": ", Modus Bypass"}[.level // "auto"] // "")
    + "): \(.summary) → \(.answer)" + (if .said then " „\(.said)“" else "" end)
  elif .kind == "tool" then
    "  " + (if .ok then "✓" else "✗" end) + " \(.name) \(.arguments | tojson)"
    + " \(.ms) ms → \(.result | short)" + (if .images then " [\(.images) Bild(er)]" else "" end)
  elif .kind == "judge" then
    "  ⚖ Prüfer: \(.tool) → \(.decision)" + (if .reason != "" then " „\(.reason)“" else "" end)
    + " (\(.ms) ms" + (if .failure then ", ohne Urteil: \(.failure)" else "" end) + ")"
  elif .kind == "guard" then
    "  ⚠ Schutz: " + (if .guardKind == "lookup" then "Nachsehen „\(.claim)“ behauptet, kein Werkzeug lief" else "Aktion „\(.claim)“ behauptet, nichts ausgeführt" end)
    + " → " + (if .action == "retry" then "Hinweis ans Modell" else "Fehler" end)
  elif .kind == "watch" then
    "  ⏱ Wache „\(.title)“ (\(.id), \(.watchKind)): \(.event)"
    + (if .event == "start" then ", alle \(.interval) Min. bis \(.end)" + (if .maxCount then ", höchstens \(.maxCount)" else "" end)
       elif .event == "check" then ", \(.ms) ms, \(.steps) Schritte, \(.promptTokens)/\(.outputTokens) Tokens"
         + (if .error then ", Fehler: \(.error) (\(.failures)×)" elif .found then (if .duplicate then ", Treffer schon gemeldet" else ", Treffer" end) else ", nichts" end)
         + (if (.tools | length) > 0 then " [\(.tools | join(", "))]" else "" end)
       elif .event == "fire" then ", Erinnerung Nr. \(.count)"
       elif .event == "end" then ", Grund: \(.reason)"
       else "" end)
  elif .kind == "receipt" then
    "  ▤ Beleg: " + (if .trigger == "talk" then "Sprechtaste \(.key)" elif .trigger == "watch" then "Wache „\(.title)“ (\(.watchId))" else .trigger end)
    + " · \(.provider)/\(.model), Nachdenken \(.think) · Modus \(.level) · "
    + (if (.writes | length) == 0 then "keine Schreibzugriffe"
       else [.writes[] | "\(.tool) (\(.auth)" + (if .judge then ", Prüfer \(.judge)" else "" end) + ") " + (if .ok then "✓" else "✗" end) + (if .evidence then " \(.evidence)" else "" end)] | join(", ") end)
    + " · Ende: \(.end)"
  elif .kind == "stt" or .kind == "tts" then
    "  " + (if .kind == "stt" then "Spracherkennung" else "Vorlesen" end) + " \(.engine)" + (if .host then " @ \(.host)" else "" end)
    + ": \(.status), \(.ms) ms"
  else empty end
)
