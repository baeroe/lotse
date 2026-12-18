#!/bin/sh
# Erzeugt die synthetischen Proben für den Prüfstand der Spracherkennung (`make stt-demo`): je Zeile in <ordner>/sentences.tsv
# (name, Stimme, Tempo, Text; Tab-getrennt) <name>.wav (16 kHz, 16 Bit, mono, per `say`) und <name>.txt (Sollwert).
# Vorher erzeugte .wav/.txt im Ordner werden gelöscht. Fehlt eine Stimme, bricht das Skript ab.
set -eu
dir=${1:?Ordner fehlt}
tsv="$dir/sentences.tsv"
[ -f "$tsv" ] || { echo "$tsv fehlt" >&2; exit 1; }
rm -f "$dir"/*.wav "$dir"/*.txt
tab=$(printf '\t')
n=0
while IFS="$tab" read -r name voice rate text; do
	case "$name" in ''|'#'*) continue ;; esac
	say -v "$voice" -r "$rate" --file-format=WAVE --data-format=LEI16@16000 -o "$dir/$name.wav" "$text"
	printf '%s\n' "$text" > "$dir/$name.txt"
	n=$((n + 1))
done < "$tsv"
echo "$n Proben in $dir"
