# Show unread counts in the inbox list

Steps: Triage mail: Scan the inbox
Design: #212

## What to build

Each inbox row shows an unread count badge beside the sender.

## Chosen design

Variant B (badge right of sender), chosen by the Artisan from the prototype's three variants.

```html
<ul class="inbox">
  <li class="row row--unread">
    <span class="sender">Ada Lovelace</span>
    <span class="badge">3</span>
    <span class="subject">Notes on the engine</span>
  </li>
  <li class="row">
    <span class="sender">Grace Hopper</span>
    <span class="subject">Compiler draft</span>
  </li>
</ul>
```

Build the same rows, order and states: the badge shows only on unread rows.

## Acceptance criteria

- [ ] An unread row shows its count beside the sender
- [ ] A read row shows no badge
