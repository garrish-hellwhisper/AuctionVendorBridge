# Commands

`/avb` and `/auctionvendorbridge` are the same. `<item>` is a shift-clicked item
link or an item ID. Most settings are also on the settings page.

Amounts of money need a unit: `1g 2s 3c`, `50s`, `25c`.

## Selling

| Command | Effect |
| --- | --- |
| `/avb window` | Open the review window, like the **AVB** button |
| `/avb preview` | List in chat what would sell and what is held, with reasons |
| `/avb sell` | List the batch in chat, then ask Yes or No (merchant open) |
| `/avb confirm` | Answer Yes when no popup is available |
| `/avb next` | List the next batch at the same merchant; it needs its own Yes |
| `/avb stop` | Stop the current sale |
| `/avb log` | Recent sales, skips and stops since login |

## Protecting items

| Command | Effect |
| --- | --- |
| `/avb keep <item>`, `/avb unkeep <item>`, `/avb keeplist` | Never offer an item, on any character |
| `/avb exclude <item>` | Untick every stack of an item, for this character |
| `/avb include <item>` | Tick it again and forget it |
| `/avb include all` | Tick everything listed; asks first if remembered items would be forgotten |
| `/avb excluded` | List what is unticked |
| `/avb allow <item>`, `/avb unallow <item>`, `/avb allowlist` | Let one item sell although the craft guard would hold it |

## Explaining

| Command | Effect |
| --- | --- |
| `/avb status` | Version, settings, and which other addons were found |
| `/avb why <item>` | Explain the decision for an item in your bags |
| `/avb upgrade [item]` | How a piece of gear compares |
| `/avb gearinfo <item>` | Technical details of a piece of gear |
| `/avb verbose on\|off` | Extra chat output |

## Settings

| Command | Effect |
| --- | --- |
| `/avb config` | Open the settings page |
| `/avb mode preview\|off` | Show the button and chat hint at merchants, or stay quiet. Neither sells by itself |
| `/avb set max <1-12>` | Stacks in one batch (default 10) |
| `/avb set age <0-7>` | Oldest accepted price in scan days (new install 7; 0 is today's scan day) |
| `/avb set bait <0-100>` | Lowest accepted auction price, as a percentage of the vendor price (default 50) |
| `/avb quality common[,uncommon]` | Qualities that may sell |
| `/avb category tradegoods[,reagent,misc]` | Item types that may sell |

## Per-stack limit

The most estimated auction money, after the 5% cut, that one stack may give up.

| Command | Effect |
| --- | --- |
| `/avb limit` | Show the limit and how it was worked out |
| `/avb limit cash [percent]` | A share of the gold you carry (default 0.20%) |
| `/avb limit level [amount]` | An amount for each character level |
| `/avb limit fixed [amount]` | One fixed amount |
| `/avb limit min <amount>`, `/avb limit max <amount>` | Bounds for `cash` and `level` (default 1s and 50s) |
| `/avb limit relative <percent>\|off` | Also cap the share of the auction value given up |
| `/avb limit reset` | Default limit settings |

## Food, potions, recipes and gear

| Command | Effect |
| --- | --- |
| `/avb food on\|off` | Plain food and drink |
| `/avb mana on\|off` | Mana potions, for this character |
| `/avb recipes on\|off` | Recipes, learned or not |
| `/avb gear on\|off` | Unbound common and uncommon armor and weapons |
| `/avb gear suffix on\|off` | Also gear with random suffixes, at that suffix's own price |
| `/avb gear age <0-7>` | Last-quote age limit for plain gear (default 2); 0 requires today's gear prices and disables history |
| `/avb gear history on\|off` | Use sufficient exact-item or exact-suffix history for older gear (default on) |
| `/avb soulbound on\|off` | Soulbound gear that Forever Leveling BiS scores as worse than yours |
| `/avb soulbound max <1-12>` | Soulbound items in one batch |
| `/avb soulbound rare on\|off` | Also rare soulbound gear |
| `/avb soulbound effects on\|off` | Also gear with effects a score may miss |
| `/avb soulbound unusable on\|off` | Also types your class can never use, not scored |
| `/avb soulbound future on\|off` | Also gear for 5 or more levels later, not scored; it may be an upgrade then |
| `/avb soulbound enchants on\|off` | Compare enchanted gear without its enchant, which is lost if sold |
| `/avb soulbound weapons on\|off` | Show unchecked manual review rows for lower-scoring one-handers against a worn two-hander (off by default) |
| `/avb soulbound disenchant keep\|sell` | Keep green and rare soulbound gear if this character can disenchant (default), or let it sell |

## Craft guard

Holds materials of the recipes your characters have **learned**. Materials for
recipes you have not learned yet are not protected: use `/avb keep`.

| Command | Effect |
| --- | --- |
| `/avb craft status` | What is recorded, what is missing, and whose recipes count |
| `/avb craft alts on\|off` | Include other characters' recipes when reviewing this character's items (default on). Does not delete scans |
| `/avb craft none` | This character has no professions |
| `/avb craft auto` | Detect professions (default) |
| `/avb craft professions <names>` | Name the professions yourself |
| `/avb craft scan` | Record the open profession window again |
| `/avb craft learned` | Learned recipes still waiting for a scan |
| `/avb craft forget <name>`, `/avb craft prune`, `/avb craft reset` | Remove recorded data |
| `/avb craft on\|off` | Turn the guard on or off. **Off removes this protection** |
| `/avb material` | Your recorded materials: active, outgrown or unconfirmed |
| `/avb material on\|off` | Let outgrown materials sell within a tighter limit, or hold them all |
| `/avb material limit <percent>`, `floor <amount>`, `ceiling <amount>` | That limit (default 10%, 50c to 2s) |
| `/avb material active hold\|<amount>` | Hold active materials (default), or allow a small loss |
| `/avb material list`, `/avb material reset` | List them, or go back to the defaults |
| `/avb polestar on\|off` | Ask Polestar whether a quest still needs an item |
