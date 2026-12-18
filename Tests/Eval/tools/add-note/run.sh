#!/bin/sh
# Demo note: one line in $HOME/Notes/notes.txt (on the bench, HOME is a folder in the sandbox).
set -e
mkdir -p "$HOME/Notes"
mark=""
[ "$LOTSE_ARG_IMPORTANT" = true ] && mark="[important] "
printf '%s%s\n' "$mark" "$LOTSE_ARG_TEXT" >> "$HOME/Notes/notes.txt"
echo "Note added: $mark$LOTSE_ARG_TEXT"
