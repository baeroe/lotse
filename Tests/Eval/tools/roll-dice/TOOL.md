---
name: roll-dice
description: Rolls a die with the given number of sides. Use it when the user wants to roll a die.
args:
  sides: {type: integer, description: "Number of sides (d6 = 6, d20 = 20)", default: 6, minimum: 2, maximum: 100}
confirm: never
readonly: true
---
Demo tool of the bench: deterministic (result = sides / 2 + 1), so the answer can be checked.
