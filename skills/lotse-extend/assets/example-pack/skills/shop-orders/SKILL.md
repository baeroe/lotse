---
name: shop-orders
description: How to answer questions about orders in the SHOP demo store. Use it whenever the user asks about an order, a delivery or a SHOP order number.
---

# Orders in the SHOP demo store

- Order numbers look like SHOP-1001. If the user says only the digits ("order ten oh one"), use SHOP-1001.
- Call `shop-order` with the number. Use `detail: items` only when the user asks what is in the order.
- Answer in one sentence: status and, if there is one, the delivery date as a weekday ("Thursday"), not as a date string.
- If the tool says there is no such order, ask the user to repeat the number. Never guess another number.
