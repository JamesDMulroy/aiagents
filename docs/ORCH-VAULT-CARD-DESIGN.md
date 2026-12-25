# Orch vault: capped card, sign-up mailbox and browser fill (design)

Date: 2026-12-17. Status: design, nothing built. Research behind it: `.tmp\agent-card-and-login-research-20261217.md`
(web search, mostly vendor claims; items marked unverified there are still unverified).

## Goal

Any AI the owner points at the gateway can log in, sign up and pay for small business purchases, without ever
seeing a password or the card number. The loss if everything goes wrong is bounded by the card issuer, not by our code.

## 1. The card

The limit must be enforced by the issuer. Our own checks are a second layer only.

| Option | Limit control | Open to a solo owner | Notes |
|---|---|---|---|
| Privacy.com (Pro, $10/mo) | $500 per month or lifetime, edited by hand; merchant-locked cards | Self-serve. Business/LLC account: not confirmed | Available now. No per-charge approval hook. |
| Stripe Issuing, own business | Per-card limits, merchant-category lists, and a webhook where the gateway approves each charge | Needs approval; agent offering may be in preview | Strongest. Prepaid balance topped up by hand, which matches "refill when needed". |
| Slash (free tier) | Per-card limit, merchant and country lists | LLC or corporation only | Card number returned encrypted to our key. |
| Mercury agent cards | Limits only a human can change | Mercury business customers, LLC | Only if already banking there. |

Not suitable: Stripe Link wallet (one-time credentials only), Ramp ($25,000 balance), Brex, Visa/Mastercard agent
programmes and crypto wallets (no self-serve path found).

Recommended: start with Privacy.com at a $500 lifetime limit that the owner raises by hand; apply for Stripe Issuing
in parallel and move to it if approved.

## 2. Storing it

- New vault entry kind `card`: number, expiry, security code, name, billing address. All fields write-only, like passwords.
- The owner enters the card himself at a hidden prompt on the server (`python vault.py card-add`). No MCP tool accepts a
  card number and no AI types one.
- Tools return only: label, last four digits, expiry month, allowed merchants.
- Storing your own card is outside PCI DSS (the cardholder is not in scope). Not legal advice.
- Known limit, same as for passwords: an AI with a root shell on the gateway host can read the vault key. The issuer cap is what
  bounds this. Moving the vault to its own small host removes it.

## 3. Using it

Tool `card_fill(card_id, node, tab)`. The AI sends a reference; a helper with no model in it does the work:

1. Reads the tab's top-frame address and the payment field's frame address on the node's browser.
2. Refuses unless https and the host is on the card's allowed-merchant list (payment-processor frames such as
   Stripe's are a fixed, separate list).
3. Types the fields, never reads them back, and blanks them in any screenshot or page text returned afterwards.
4. Writes an audit line: card label, host, node, time. Never the number.

Policy (owner settings, defaults proposed):

- A merchant not yet on the list needs one owner approval (a link sent to the owner's phone or mail). After that it is allowed.
- Maximum fills per day: 5. Above that, approval again.
- Off switch: `vault_card_enabled` false stops all fills at once.

## 4. Sign-up mailbox

- One dedicated mailbox on the existing Stalwart server, used only for sign-ups made through the gateway.
- Tool `signup_mail(since_minutes)` returns only verification codes and confirmation links from recent messages,
  with sender and subject. No general mail reading through this tool.
- New accounts are saved to the vault with a generated password in the same step (`vault_set` with `generate_len`).

## 5. Password fill (comes first; the card reuses it)

`vault_fill(id, node, tab)`: same helper and same origin check, using the existing `host_matches`. Also planned:
a one-time-code tool, a clipboard paste that clears after 30 seconds, the `url` field in `vault_set`, and an
owner-only view for notes.

## Build order

1. `vault_fill` helper on a node, with the origin check and redaction, tested against a local page.
2. One-time codes, `url` field, owner notes view.
3. Sign-up mailbox tool.
4. Card entry kind, owner prompt, `card_fill`, approval link. Last, as asked.

## Owner decisions needed

- Which issuer (and whether the business is an LLC, which decides Slash/Mercury/Stripe eligibility).
- Whether the non-login tabs of the workbook go in the vault: APIs (exchange keys with trade rights), Recovery
  (wallet recovery phrases), Insurance, Coupons, Investments, Software Licenses. Proposed: licences, insurance and
  coupons yes; trade keys and recovery phrases no.
