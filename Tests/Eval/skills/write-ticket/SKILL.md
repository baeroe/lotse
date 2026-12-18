---
name: write-ticket
description: >
  What a new ticket in the tracker looks like: title and description with fixed
  sections. For every new ticket, bug and task in the tracker.
---

# Write a ticket

This is how you create a ticket in the tracker:

1. Title in the imperative, short and concrete, e.g. "Fix the cart total" instead of "Cart shows the wrong total".
2. The description (field `description`, Markdown) always has exactly these two sections, in this order:

   ```
   ## Problem
   What is wrong or missing, in one to three sentences, the way the user described it.

   ## Acceptance
   - How to tell that it is done (one to three points).
   ```

3. Do not make anything up: leave out what the user did not say (cause, solution, priority).
4. The project is the key the user named (e.g. SHOP). Afterwards tell the user the key of the new ticket.
