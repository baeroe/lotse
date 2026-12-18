---
name: add-note
description: Adds a note to the user's notes file. Use it when the user wants to take a note.
args:
  text: {type: string, description: Content of the note, required: true}
  important: {type: boolean, description: Mark the note as important, default: false}
confirm: ask
---
Demo tool of the bench: appends to $HOME/Notes/notes.txt (on the bench, HOME is a folder in the sandbox).
