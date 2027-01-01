# Changelog

## [1.20.0] - 2027-01-01

- Added opt-in **Manual weapon review** for lower-scoring plain soulbound
  one-handers when a two-hander is equipped. The row starts unchecked and is
  not a proven downgrade.
- **Include all** and `/avb sell` do not select these rows. Tick one yourself,
  then confirm. AVB rechecks the item, safeguards, and scores before selling.
- Tested in a simulated client. WoW Forever and WowUp were not tested live.

## [1.19.0] - 2026-12-31

- Added **Include other characters' recipes** under **Crafting & lists**. It is
  on by default. Turn it off for one character with `/avb craft alts off`.
- Turning it off keeps the current character's recipe protection and all saved
  scans. Materials only other characters use still need today's price and are
  subject to the tighter outgrown-material limit. Unclear sources still hold.
- Any change invalidates an open sale review. Every batch still requires
  confirmation. `/avb why <item>` explains which recipes count.
- Tested in a simulated client. WoW Forever and WowUp were not tested live.

## [1.18.0] - 2026-12-29

The first public release. Tested in a simulated game client only, not yet in the
live game.

- **Items you untick stay unticked**, for this character, at the next merchant and
  after a relog, until you tick them again.
- They stay visible in the window, after the stacks that may sell, and take no
  place in a batch. Long lists have pages.
- `/avb exclude <item>` unticks every stack of an item. `/avb include <item>`
  forgets it, and `/avb excluded` lists what is remembered.
- **Include all** asks first when it would forget items from earlier visits.
- If the saved list cannot be read, stacks start unticked, never ticked.
- Updating from an older version keeps your settings and starts with nothing
  unticked. Versions before 1.18.0 drop the remembered list, so back up your
  settings first.
