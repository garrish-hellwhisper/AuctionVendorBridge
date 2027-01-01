# Auction Vendor Bridge

A World of Warcraft: Forever addon that finds cheap stacks in your bags which the
auction house would barely pay more for than a merchant does. You review the
list, untick what you want to keep, and confirm. **Nothing sells without your
Yes.**

> **Testing status.** Version 1.22.0 passes its automated tests in a simulated
> game client. It has not been tested in the live game yet, and other recent
> features have no recorded live test either. Installing it through WowUp has not
> been tested. Read every list before you say Yes, and start with small batches
> (`/avb set max 3`).

## Install with WowUp

1. Exit the game completely. [Back up your settings](#back-up-and-go-back) if you
   already use the addon.
2. If you installed Auction Vendor Bridge by hand, delete
   `Interface/AddOns/AuctionVendorBridge`. Do not delete the `WTF` folder: your
   settings are there.
3. In WowUp, select your **WoW Forever** installation.
4. Open **Get Addons**, then **Install from URL**, and paste:

   ```
   https://github.com/garrish-hellwhisper/AuctionVendorBridge
   ```

5. Install it. Also install Auctionator (see [Other addons](#other-addons)).
6. Start the game and check that both are enabled in the AddOns list.

### Install by hand

Download `AuctionVendorBridge-v1.22.0-forever.zip` from the release's **Assets**
and extract it into `Interface/AddOns`. You should then have
`Interface/AddOns/AuctionVendorBridge/AuctionVendorBridge.toc`.

**Do not use "Source code (zip)".** GitHub makes that file from the whole
repository. Its folders are nested differently, so the game will not find the
addon.

## Other addons

None of these is included, and Auction Vendor Bridge is not affiliated with them.
WowUp does not install them for you.

| Addon | Needed? | What it does here |
| --- | --- | --- |
| Auctionator | **Yes, for prices** | Without its prices, no unbound item is offered |
| Forever Leveling BiS | For soulbound gear (API version 6 or later) | Compares it with what you wear. Without it almost all soulbound gear is held |
| Polestar | Optional | Can sell gray junk and repair separately; AVB can also check its quest API |
| Dejunk | Optional, not required with Polestar | When installed, items Dejunk calls junk are left to Dejunk |

AVB skips gray-quality junk; Polestar can sell it if its junk-selling option is
enabled. Polestar's sales and repairs are separate from AVB's reviewed sales and
use the same limited merchant buyback list. Configure and test Polestar's options
before relying on them.

If you use Dejunk instead, its own exclusion lists cannot be read by AVB.
Protect such items here too, with `/avb keep <item>`.

## First use

1. **Run a full Auctionator scan** at the auction house.
2. **Open each of your profession windows once** on every character, or type
   `/avb craft none` if a character has none. Until then almost everything is
   held.
3. **Protect what you are saving**, with `/avb keep` and a shift-clicked item.
   See [what is not protected](#what-is-not-protected).
4. Open a merchant and click **AVB** below the merchant window.

A new install lists a lot from the start: common and uncommon goods, plain food,
recipes and gear, including soulbound gear. Turn off what you do not want in
`/avb config`. Updating keeps your saved choices.

## Selling

1. Click **AVB**. The list shows the exact stacks of this batch: 10 by default,
   never more than 12. Hover over a row for the reasons.
2. **Untick what you want to keep.** It stays unticked for this character, also
   after a relog, until you tick it again.
3. Click **Sell reviewed...** and read the question.
4. Choose **Yes** or **No**.

There is no automatic selling. Every batch needs its own review and its own Yes.
Each stack is checked again just before it sells, and is skipped if it moved or
its price changed.

A stack is offered when selling it to the merchant gives up at most a small
estimated amount: 0.20% of the gold you carry, between 1s and 50s per stack.
`/avb limit` changes that.

All commands: [docs/COMMANDS.md](docs/COMMANDS.md).

### Manual weapon review

If you wield a two-hander, AVB can show lower-scoring soulbound one-handers
as **[REVIEW]**. Enable it in **Gear** or with `/avb soulbound weapons on`.
It is off by default and requires soulbound gear selling to be enabled.

A lower score does not prove a downgrade against a full one-hand plus off-hand
setup. To sell one, tick its exact row and confirm. **Include all** and
`/avb sell` do not select it. Existing protections still apply.

### Prices are estimates

- They come from **your own Auctionator scans**, not from live listings. The item
  may not sell at that price, or may not be listed at all.
- Age counts in Auctionator scan days, not hours. "Today" can be up to about 24
  hours old. Scan again before you sell.
- A new install accepts prices up to 7 scan days old for ordinary goods. Such rows
  are marked, for example `[3d]`. `/avb set age 0` accepts today's only.
- Unbound plain gear can use its last price up to 2 scan days old by default
  (`/avb gear age <0-7>`). This limit is separate from `/avb set age`. Suffix
  gear needs today's price to use the last quote directly.
- Older gear quotes can use Auctionator history for the exact item or suffix.
  AVB uses the higher of the last quote and the recency-weighted average.
  It needs at least 3 distinct observations within 30 scan days and enough
  recent weight. These are listings seen, not sales. Rows are marked `[HIST]`.
  `/avb why <item>` explains the estimate. `/avb gear history off` disables
  history, and `/avb gear age 0` requires today's price for all gear.
- Recipes and recorded crafting materials still need today's price. A verified
  direct AH quote of 1c is not treated as bait when the vendor also pays 1c.
- The 5% auction cut is taken off. Deposits and undercutting are not counted.

### Buyback is small

**Expect to be able to buy back only the last 12 items sold.** That one list is
shared by all merchants, all addons and your own clicks. Check it after each batch:
a second batch or any other sale can push items out for good. The addon does not
read the list, and its size in WoW Forever has not been confirmed.

## What is not protected

- **Materials for recipes you have not learned yet.** If you are saving materials
  to level a profession, use `/avb keep <item>`.
- **Your other characters' needs**, if you never opened their profession windows
  with this addon or if you turn off **Include other characters' recipes** in
  `/avb config` → **Crafting & lists**. The setting is on by default and applies
  only to the character you are playing. `/avb craft alts off` does the same
  without deleting scans. Materials only those characters use still need today's
  price and must pass the tighter material limit. Gear other characters could
  use is not protected by the craft guard.
- **Recipe items.** They can be offered whether or not you have learned them.
- **Gear you plan to wear later, or for another role.** Rows say when an item was
  not scored or may be an upgrade later. Read them.

`/avb keep <item>` is the full protection: a kept item is never offered on any
character. Unticking is only for this character.

Items that are quest items, epic or better, or cannot be read are never offered.
Recognizing food, mana potions and soulbound effects needs an English game client;
in other languages those items are held.

## Your data

The addon saves its data only on your computer, in `AuctionVendorBridgeDB`:

- your settings, keep list and allow list;
- for each character, under its character and realm name: professions, learned
  recipes and their materials, a short log of learned recipes, unticked items,
  the choice to count other characters' recipes, and the money, experience and
  skill levels it last saw.

It sends nothing: no network access, no addon messages, no chat to other players.
The list of recent sales is forgotten at logout.

**The saved file contains your character and realm names. Do not post it in a
public issue.**

## Back up and go back

The game writes settings only at logout or `/reload`. After a crash, changes since
your last login are lost.

**Back up**, with the game closed, this file:

```
WTF/Account/<your account>/SavedVariables/AuctionVendorBridge.lua
```

**Go back to an older version:**

1. Exit the game completely.
2. Replace the `Interface/AddOns/AuctionVendorBridge` folder with the older one.
3. Put back the settings file you saved while using that version.

Versions before 1.19.0 count all characters' recipes again. Versions before
1.18.0 do not know the unticked items and drop them.

## Problems and contributions

Open an issue with the addon version, what you did, what you expected and any Lua
error. `/avb why <item>` explains a decision. Remove character, realm and account
names first.

Please open an issue before you write code. There is no license yet, so a change
can be merged only after its author and the maintainer have agreed on the terms.
Opening an issue or a pull request does not give anyone a license, in either
direction. Do not submit code from other addons.

For maintainers: [docs/RELEASING.md](docs/RELEASING.md).

## Author and license

Made by garrish-hellwhisper, the author named in the
[TOC file](AuctionVendorBridge/AuctionVendorBridge.toc).

**No license has been chosen, so all rights are reserved.** You can read the code
here and install the released addon for your own use. Nothing here gives
permission to redistribute it or to publish changed versions.

World of Warcraft belongs to Blizzard Entertainment. This is an unofficial fan
project. Other addons named here belong to their authors.
