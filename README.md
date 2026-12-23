# railsdav-app

Self-hosted [CardDAV](https://datatracker.ietf.org/doc/html/rfc6352) server with a web UI for address books and contacts.

- **Stack:** Rails 8.1, Ruby 3.4.13, SQLite
- **CardDAV** is implemented in-tree (`app/middleware/card_dav`). This application does **not** use the `nicolasacchi/railsdav` gem.
- **Source:** [github.com/nicolasacchi/railsdav-app](https://github.com/nicolasacchi/railsdav-app)

## Requirements

- Ruby 3.4.13 and Bundler (development)
- SQLite 3
- Docker and Docker Compose (optional, production-like)

## Quick start (development)

```sh
git clone https://github.com/nicolasacchi/railsdav-app.git
cd railsdav-app
cp .env.example .env
```

Edit `.env`:

- `SECRET_KEY_BASE` — generate with `bin/rails secret`
- `ADMIN_PASSWORD` — required to seed the first admin (minimum 8 characters)
- `ADMIN_EMAIL` — defaults to `admin@example.com`

Then:

```sh
bin/setup
bin/rails server
```

The web UI is at [http://localhost:3000](http://localhost:3000).

`bin/setup` installs gems and runs `db:prepare`. Seeding creates the first admin when both `ADMIN_EMAIL` and `ADMIN_PASSWORD` (min 8 characters) are set; an ordinary account that already has that email becomes the admin and gets that password. The Docker image seeds at every start, but once any admin exists the seed does nothing: a password or email changed in the app stays, and changing the variables has no effect.

To reset a lost admin password, set a new one from the console. It asks for the password twice and does not show it:

```sh
bin/rails runner 'require "io/console"; User.find_by!(email: "admin@example.com").update!(password: $stdin.getpass("New password: "), password_confirmation: $stdin.getpass("Again: "))'
```

With Docker, put `docker compose exec app` in front.

Public registration is **off** by default (`ALLOW_REGISTRATION=false`). Set it to `true` only if you want anyone to create an account.

## Production-like (Docker)

The in-repo [`docker-compose.yml`](docker-compose.yml) builds the image, publishes **port 3000**, mounts SQLite data under `storage`, and sets `SOLID_QUEUE_IN_PUMA=true` so Solid Queue runs inside Puma (single container). That flag is compose-only — do not put it in `.env`.

```sh
cp .env.example .env
# set SECRET_KEY_BASE and ADMIN_PASSWORD
docker compose up --build
```

Then open [http://localhost:3000](http://localhost:3000).

## Searching contacts

`GET /contacts?q=...` searches every contact you can see (owned address books plus accepted shares) across all pages. Matching is accent- and case-insensitive, ANDs whitespace-separated tokens, and also matches organization, nickname, all email addresses, vCard categories and phone digits (formatted numbers are folded to digits).

- Encrypted (E2EE) contacts and vCard notes/URLs/addresses are **not** searchable from the web.
- The query runs server-side, so results are correct beyond the first page; pagination, address-book and group filters preserve `q`.

## Maintenance

Display names, search projections, phone numbers and groups are derived from the stored vCards on every contact write (web, CardDAV PUT, encryption change). After deploying a new version, or after restoring a backup made by an older one, rebuild them for the contacts already stored:

```sh
bin/rails contacts:after_upgrade
```

It is safe to run more than once, changes no vCard and causes no client to re-sync. It prints what it did, including the ids of stored cards over the 1 MB limit.

### Upgrading together with callscreen

- Deploy this application **before** callscreen: the new callscreen sends and reads fields that an older version here does not know. Database migrations run when the container starts.
- An older callscreen does not know the choice `voicemail` and screens those calls. Use it once both are up to date.
- `AUTO_CALLER_GROUP_NAME` and `FAMILY_GROUP_NAME` can be changed only before the first caller or family copy is saved. The server finds these groups by their configured name; contacts filed under an earlier name stay in that group, also after they are kept.

## CardDAV

Point a CardDAV client at:

```
/dav/<username>/contacts/<book-uri>/
```

Example (local):

```
http://localhost:3000/dav/alice/contacts/default/
```

`/.well-known/carddav` redirects to `/dav/`.

### Authentication

HTTP Basic auth:

| Field | Value |
| --- | --- |
| Username | Account **username** or **email** |
| Password | The **per-address-book DAV password**, not the account login password |

Each address book has its own DAV password. Create or regenerate it from that book’s page in the web UI, then copy it immediately — it is not shown again. Existing clients must be updated after a regenerate.

### Connect your phone

The page **Connect your phone** (`/phone_setup`, linked from Profile, Family and every address book) creates the DAV password and takes the user through the setup:

- **iPhone, iPad:** a configuration profile (`.mobileconfig`) adds the CardDAV account with server and username filled in. It holds no password — the device asks for it — and it is not signed, which iOS points out during installation. Installing it again updates the account instead of adding a second one. The server address comes from `SITE_URL`.
- **Android:** the steps for DAVx⁵, with the server address and username to copy.

## Languages

The web UI and the mails are available in English and Italian. Users choose a language in their profile; on **Automatic** the browser's language applies, and `DEFAULT_LOCALE` when the browser asks for neither. Text the server writes into a contact without the user being there, such as the note on a captured caller, uses the user's choice or else `DEFAULT_LOCALE`.

## Call automation

When a call screener (callscreen) is connected through the internal API, it asks this server what to do with each caller and reports the calls it handles.

### What happens when a contact calls

| Choice | API value | Effect |
| --- | --- | --- |
| **Let through** | `allow` | The phone rings; a caller who is not answered can leave a message, without questions |
| **Screen** | `screen` | The assistant asks who it is and why they are calling |
| **Voicemail** | `voicemail` | Straight to a message; the phone does not ring |
| **Block** | `block` | The call is rejected |

It can be made in three places, and the first one that has a choice decides:

1. the **contact**, on its page (**Same as the address book**, `inherit` in the API, takes the choice back)
2. its **groups**, on the address book page; with several groups the order is block, let through, voicemail, screen
3. the **address book**, under Edit; it always has one, `screen` at first

An auto contact (see below) without a choice of its own is screened whatever its address book says, but a group the user puts it in decides at once. The two groups the server manages (Unknown callers, Shared by family) cannot have a choice, and neither can encrypted contacts, whose numbers the server cannot read.

When several contacts of a user have the same number, a choice made for a contact or a group goes before the default of an address book: a block first, then the latest choice made for a contact.

The Contacts page can be filtered by these choices.

**Lists for the phone.** A button on the address book page creates the groups `☎ Let through`, `☎ Voicemail` and `☎ Block` (named in the user's language), each with its choice and a group card, so that iPhone Contacts shows them as lists. Putting a person in one of them on the phone decides their calls. The button can be pressed again: a list that exists is left alone, even when it was renamed. Encrypted address books have no lists.

**Call history.** The page of a contact shows its last 20 calls with outcome, summary and a link to the call in callscreen. Only the owner of the address book sees them, and the latest 50 calls of a contact are kept.

Two more things can happen with a reported call: the caller is saved as a new contact, or a family member's contact is copied to the person who was called. Both produce an **auto contact** — a contact the server created by itself — which stays in a review queue until the user keeps or deletes it.

### Auto-captured callers

When someone calls a user from a number that is in none of that user's address books, the server creates a contact for it in the **Unknown callers** group. The contact is named after what the caller said (name and organization, when they gave them) or, failing that, the number itself, and the screener's summary of the call is stored with it. A name nobody has verified is written with a leading `? ` (`? Mario Rossi`), so a phone that syncs the contact does not show a caller's claim as a saved name.

- A caller is captured only when the call ended with status `legit`, `completed` or `voicemail`. A call classified `spam` is **never** captured, and any other status captures nothing either.
- The contact goes into the address book the user chose on the Profile page, else into their `default` one, or their first other book when the default one cannot be used. Books shared with another user (an open invitation counts) or through a public link are never used — a captured caller would become visible to those people. A user with no other book gets no auto contacts.
- A user who has **any** encrypted address book gets no auto contacts, neither captured callers nor family copies, until they choose a book for them on the Profile page: the server cannot see who is already in the encrypted book, so it cannot tell whether a caller is new. The Callers, Family and Profile pages say so, and also when every book is shared or public.
- Nothing is captured for a number that is already in an address book another user shares with them.
- It is always created with screening policy `screen`, set on the contact itself, so an address book whose default is `allow` cannot let a captured number ring straight through. A captured caller is **unverified** until the user keeps it: the name is the caller's own claim. The Callers page also shows what the number itself says (landline and city, mobile, country), without any online lookup.
- Further calls from the same number update the existing entry (call count, last call) instead of creating another contact.
- A captured caller whose name the user has corrected, on the web or on a phone, shows as **Edited by you** instead of Unverified. Its calls are still screened until it is kept or the user makes a choice for them.
- Keeping the contact turns it into an ordinary one: it leaves the Unknown callers group and the `? ` is dropped from its name. The Callers page offers **Keep and let through** and **Keep and screen**. Choosing let through or voicemail on the contact's own page keeps it too, and the forced `screen` policy is gone.
- **Block** rejects the caller's calls from now on; the contact stays in the queue until it is kept or removed. **Remove** deletes it from the server and from every synced device.
- When the screener later reports a call from the number as `spam` (the operator marked it), a captured caller that was neither kept, edited nor put in a group, and for whom the user made no choice, is deleted again, from the server and from every synced device.

### Online lookup

A captured caller can be filled in from the public web. The lookup runs in the background, once per captured caller, and only when the operator has set `OPENROUTER_API_KEY` and the user has not switched it off.

- **What is sent:** the caller's phone number and, when the caller gave one, the name they stated. Nothing about the user, their account or their other contacts is included.
- **To whom:** OpenRouter's Responses API (`https://openrouter.ai/api/v1/responses`), which runs the model in `ENRICHMENT_MODEL` with OpenRouter's web-search tool on the Exa engine. The model is asked who publicly owns the number (a business listing, a professional, a public body).
- **When it changes the contact:** only when the lookup found an owner with confidence ≥ 0.6 **and** the contact has not been edited — in the web UI or by a CardDAV client — since the server last wrote it. Then the name, organization, website and a note with the address and sources are written to the contact. Below that confidence, or after an edit, the result is stored for review, the Callers page says why it was not applied, and the contact is left alone.
- The lookup never changes a screening policy, and never runs for contacts in encrypted address books.
- **Cost:** every lookup is one billed OpenRouter request (model tokens plus at most two web searches). `ENRICHMENT_DAILY_LIMIT` caps the number of lookups across the whole server per day, repeats and failed attempts included; callers captured after the cap is reached are saved without a lookup.

A lookup that fails is retried twice and then marked as failed; the user can start it again from the Callers page, up to five times an hour. One that has not finished within an hour can be started again too. A repeat that finds nothing does not replace an earlier result.

When OpenRouter answers HTTP 402 (no credit left), the Callers page says that the lookup is paused. These lookups resume by themselves, after the next lookup that is answered and once a day, at most 20 per run and within the daily limit.

Lookups are background jobs, so Solid Queue must be running (it is in the bundled Docker setup).

### Family sharing

Users can form a **family**. A user belongs to at most one family, a family has at most 10 members (open invitations count), and nobody is added silently. The owner invites in one of two ways:

- **By username or email**, an existing account; the invitation takes effect only once the invited user accepts it.
- **With a link**, for people without an account too. Whoever opens it creates an account with an email address and a password — also when `ALLOW_REGISTRATION` is `false` — and joins with the same button; somebody with an account logs in and confirms. The Family page shows the link as a QR code too. The link is valid for 7 days, for as many people as the family has room for, and is shown only once. Creating a new link replaces it, and removing a member turns it off; the owner can also turn it off by hand.

A copy is made when a number calls a user who does not have it, and another member of the same family does. The matching contact is copied into the called user's address book, in the **Shared by family** group, with a note saying whose contacts it came from. It is a one-time copy and it also waits in the review queue. Turning off auto-capture does not stop family copies; leaving the family does.

- Like a captured caller, a copy is made only for a call that ended `legit`, `completed` or `voicemail`, and it is created with screening policy `screen`: the number keeps being screened until the user keeps the copy or makes a choice for it or for a group it is in, whatever either address book allows.
- The copy contains everything on the card except the note and groups, so also the address, birthday, photo and other numbers.
- A copy never goes into an address book that is shared or has a public link at that moment; if the user shares that book later, the copy is visible there too. At most 20 copies per day are made for one user.
- No copy is made when the called user already has one of the contact's other numbers.

What is never shared:

- contacts in encrypted address books
- contacts in address books that have family sharing switched off
- blocked contacts — screening policy `block`, set on the contact or coming from a group or its address book
- the source contact's private note and its groups — the copy carries neither
- contact groups, and contacts that are themselves auto contacts (nothing is shared onward)
- anything, when the call was classified `spam`

A family match only identifies the caller. The first time, the call is screened like any unknown caller — the family member's `allow` is not inherited. The copy itself keeps being screened until the receiving user keeps it, and from then on follows that user's own groups and address book; a choice that user makes for the copy applies at once and stays.

### Where users control it

| Page | Setting |
| --- | --- |
| **Profile** | Change the email address, the password or the language; switch auto-capture of unknown callers on or off; switch the online lookup on or off (both on by default) |
| **Contact** | Choose what happens when this contact calls; see its last calls |
| **Address book** | Choose what happens when a member of a group calls; create the lists for the phone |
| **Address book → Edit** | Choose what happens when anyone in that book calls; switch family sharing on or off for it (on by default) |
| **Family** | Create, rename or delete a family, invite with a link or QR code, or by username or email, remove members, accept an invitation, leave |
| **Callers** | Review auto contacts: keep and let through, keep and screen, block, remove, or repeat the online lookup |

### Internal API

The screener talks to `/api/*` with `Authorization: Bearer <token>` — either the shared `CALLSCREEN_API_TOKEN`, with the user named in a `username` parameter, or a per-user API token, which pins the user.

`POST /api/call_events` reports a finished call. JSON parameters:

| Parameter | Required | Meaning |
| --- | --- | --- |
| `phone` | yes | Caller's number |
| `status` | yes | Call outcome, lowercase (`legit`, `completed`, `voicemail`, `spam`, …) |
| `call_id` | no | Screener's id for the call (max 100 characters); a repeated report with the same id is not counted twice |
| `summary` | no | Short summary of the call |
| `caller_name` | no | Name the caller stated |
| `caller_organization` | no | Organization the caller stated |
| `occurred_at` | no | ISO 8601 time of the call; defaults to now |
| `call_url` | no | Address of the call in the screener, linked from the call history (`http` or `https`, max 500 characters; anything else is ignored) |
| `username` | no | User the call was for, when the shared token is used |

Whatever the `action`, the call is added to the history of every contact of the user that has the number; a repeated report updates its entry.

It answers `200` with `{ "ok": true, "action": …, "contact_id": …, "reason": … }`, where `action` is one of:

| `action` | Meaning |
| --- | --- |
| `captured` | A new contact was created in the Unknown callers group |
| `shared` | A family member's contact was copied to this user |
| `touched` | The number already belongs to an auto contact; the call was counted on it |
| `known` | The number is in the user's own contacts; the call was only added to their history |
| `removed` | The call was reported as `spam` and the unreviewed contact captured for the number was deleted |
| `skipped` | No contact was created or changed; `reason` says why (see below) |

| `reason` | Meaning |
| --- | --- |
| `spam` | The call was classified as spam |
| `status` | The call did not end `legit`, `completed` or `voicemail` |
| `capture_disabled` | The user switched auto-capture off |
| `in_shared_addressbook` | The number is in an address book another user shares with this one |
| `already_have_contact` | A family member has the contact, but this user already holds it under another number |
| `encrypted_addressbook` | The user has an encrypted address book and has not chosen where to save new callers |
| `no_target_addressbook` | Every address book of the user is shared or public |
| `family_limit` | The user already received 20 family copies that day |
| `contact_too_large` | A family member has the contact, but the card is too large to copy, and the user switched auto-capture off (with it on, the caller is captured as unknown instead) |

A number that cannot be normalized or a malformed status answers `422` with `{ "ok": false, "error": "invalid_phone" }` or `"invalid_status"`.

`DELETE /api/call_events` takes a deleted call back out: from the history of the user's contacts (deleted ones that can be restored included), and its summary from the auto contact. It needs the `call_id` the call was reported with, and `username` as above; `phone` is ignored. It answers like the report, with the `action` `removed`, or `skipped` and the `reason` `not_found` when nothing is left to remove, so it can be repeated. Without a `call_id` it answers `422` with `"missing_call_id"`.

`GET /api/contact_lookup` (and `POST /api/contact_lookup/bulk`) return, among others, these keys on a match:

| Key | Value |
| --- | --- |
| `policy` | What applies to the call: `allow`, `screen`, `voicemail` or `block` |
| `policy_source` | Where that comes from: `"contact"`, `"group"`, `"addressbook"`, or `"automatic"` for the forced `screen` of an auto contact nobody has decided about |
| `policy_group` | Name of the group when `policy_source` is `"group"`, otherwise `null` |
| `contact_url` | Address of the contact's page, built from `SITE_URL`; `null` for the rare contact without a page |
| `via` | `"own"` when the number is in the user's own contacts, `"family"` when it was found in a family member's |
| `origin` | `null` for an ordinary contact, and for a captured caller whose name the user has corrected; `"caller"` or `"family"` when the matched own contact is any other auto contact that has not been kept yet |
| `family_member` | Username of the family member who has the contact when `via` is `"family"`, otherwise `null` |

On a family match `policy` is always `"screen"`, `groups` is `[]`, and `policy_source`, `policy_group`, `contact_id`, `contact_url` and `addressbook` are `null` — another user's ids, book names and group names are not exposed.

`POST /api/contacts/set_policy` stores a decision about a number. JSON parameters:

| Parameter | Required | Meaning |
| --- | --- | --- |
| `phone` | yes | The number |
| `policy` | yes | `allow`, `screen`, `voicemail`, `block`, or `inherit` to take the contact's own choice back |
| `name` | no | Name for the contact when the number is new |
| `decided_at` | no | ISO 8601 time of the decision, for one that is delivered late; defaults to now |
| `username` | no | User the decision belongs to, when the shared token is used |

A choice made for a contact counts for all of its numbers. When several contacts of the user have the number, only the one that decides about it is changed, and any other that would overrule the choice; `inherit` takes back every choice made for one of them. For an unknown number a contact is created, except with `inherit`, which creates nothing. `allow` and `voicemail` also keep an auto contact, unless the user has an ordinary contact with the same number.

It answers `200` with `ok` and these keys:

| Key | Value |
| --- | --- |
| `contact_id`, `contact_url` | The contact a lookup of the number now returns; `null` when there is none |
| `policy` | That contact's own choice, or `null` |
| `effective_policy`, `policy_source` | What applies to its calls and where that comes from, as in the lookup |
| `created` | `true` when a contact was created |
| `superseded` | `true` when the user has decided about the number after `decided_at`, for a contact or by putting it in a group that decides; nothing was changed |

A request that cannot be carried out answers `422` with `{ "ok": false, "error": … }`: `invalid_policy`, `invalid_phone`, `invalid_decided_at` or `no_addressbook`. `POST /api/contacts/upsert_allow` is the same with `policy` fixed to `allow`.

## Configuration

See [`.env.example`](.env.example) for a starting point. Notable:

| Variable | Default | Purpose |
| --- | --- | --- |
| `ALLOW_REGISTRATION` | `false` | Public sign-up |
| `ADMIN_EMAIL` / `ADMIN_PASSWORD` | — | First admin, created by `db:seed` when there is none (password min 8) |
| `APP_HOST` | `localhost` | Production `Host` allow-list and mailer host |
| `SITE_NAME` / `SITE_URL` | `Contacts` / example URL | Branding; DAV URLs shown in the UI, the server in the iPhone profile and the contact links given to callscreen |
| `DEFAULT_LOCALE` | `en` | Language when neither the user nor the browser asks for one: `en` or `it` |
| `MAILER_FROM` + `SMTP_*` | — | Outbound mail (password reset, invitations) |
| `CALLSCREEN_API_TOKEN` | — | Shared bearer token for the internal `/api/*` endpoints; unset = only per-user API tokens work |
| `CALLSCREEN_API_USERNAME` | — | Legacy single-user fallback when a request carries no `username` |
| `CALLSCREEN_WEBHOOK_URL` / `CALLSCREEN_WEBHOOK_TOKEN` | — | Where policy changes are pushed so the screener can refresh its cache, and the bearer token sent with them |
| `OPENROUTER_API_KEY` | — | Enables the online lookup of captured callers; unset = feature off |
| `ENRICHMENT_ENABLED` | `true` | `false` forces the online lookup off even when a key is set |
| `ENRICHMENT_MODEL` | `anthropic/claude-haiku-5.5` | OpenRouter model used for the lookup |
| `ENRICHMENT_DAILY_LIMIT` | `100` | Maximum lookups per rolling 24 hours, server-wide |
| `AUTO_CALLER_GROUP_NAME` | `Unknown callers` | Group that auto-captured callers are placed in; set it before the first capture |
| `FAMILY_GROUP_NAME` | `Shared by family` | Group that contacts copied from a family member are placed in; set it before the first copy |
| `TIME_ZONE` | `UTC` | Time zone of the dates shown in the web UI and written into contacts, e.g. `Europe/Rome` |

Optional keys (commented in `.env.example`): SQLite backup directory and retention, default phone-number country.

## License

MIT. See [LICENSE](LICENSE).
