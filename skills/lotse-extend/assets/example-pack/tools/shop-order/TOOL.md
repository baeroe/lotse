---
name: shop-order
description: "Looks up an order in the SHOP demo store: status, delivery date and, if asked, the items. Use it when the user asks where an order is or what is in it."
args:
  order: {type: string, description: "Order number, e.g. SHOP-1001", required: true}
  detail: {type: enum, values: [short, items], default: short, description: "short = status only, items = also list the items"}
confirm: never
timeout: 10
readonly: true
---
Reads orders.csv next to the script; no network, writes nothing.
