# Apple Account sign-in (Settings ▸ Accounts)

Scope: signing in to an Apple Account from Settings ▸ Accounts, the
account's team list, and the developer-services calls that automatic
signing makes with the account's token. The Accounts pane itself (its
list, + and −, the App Store Connect API key sheet) is described in
`specs/ide/settings.md` §Accounts and `specs/ide/signing.md` §9; this
spec adds the Apple Account kind to it. Implementation:
`ycode/Sources/YcodeAppleID` (both platforms), the macOS sheet
`ycode/Sources/YcodeUI/App/AppleIDAccountSheets.swift`, the Linux sheet
`ycode/Sources/ycode-ide/AppleIDSignInSheet.swift`.

## 1. Accounts pane

1. **+** shows a chooser first: "Choose the type of account to add:"
   with two radio choices, *Apple Account* ("Sign in to use your teams
   for automatic signing.") and *App Store Connect API Key* ("Use a
   team's API key to download provisioning profiles."), and Cancel /
   Continue. App Store Connect API Key continues to the existing key
   sheet unchanged.
2. A signed-in account is a list row titled "Apple Account" with the
   account's address as its detail. Apple Account rows come after the
   API key rows.
3. Selecting an Apple Account row shows a card under the list: the
   account's name and address, and a note saying where the token is kept
   ("The account's token is kept in <store>. The password is not
   stored.") or "Session expired. Remove the account and sign in again."
   when the token has expired. The card is hidden while no Apple Account
   row is selected. The account's teams are listed in the teams card
   under it (`automatic-provisioning.md`, Settings ▸ Accounts), the same
   list an API key's teams use: Team (a personal team's title ends in
   "(Personal Team)") and Team ID. There is one teams list for both
   account kinds. Refresh, Download Manual Profiles and Manage
   Certificates' create items work through the account's
   `ProvisioningService` (§6), as for a key.
4. **−** on an Apple Account row signs the account out: its row, its
   stored token and its team list are removed. Certificates and profiles
   made with it stay.

## 2. Sign-in sheet

Stages, in order. Each stage replaces the sheet's content; a red line
under the content says why the last step failed.

| Stage | Content | Buttons |
|---|---|---|
| Credentials | "Sign in with your Apple Account"; *Account email:* field (placeholder "Email or Phone Number"); *Password:* secure field ("Required"); a note that the password is sent only to Apple as a cryptographic proof and never stored; a note that Apple can change or restrict these private services and that a separate Apple Account should be used for development; the "Anisette Server" heading, disclosure text, *Server:* field (it starts with `http://127.0.0.1:6971`, §4), a warning line under it for a known Android-based server (§4.1), and the acknowledgement checkbox (§4). | Cancel, Sign In (default) |
| Code | "Two-Factor Authentication"; "Enter the verification code from a device signed in to this Apple Account." (or "…to your trusted phone number." after a text message); a centred code field ("6-digit code"); a "Send Code by Text Message" link while the code went to devices. | Cancel, Continue (default) |
| Working | a small spinner and "Signing in…", "Verifying…" or "Reading your teams…". | Cancel |

Rules:

- The Apple Account is trimmed and lower-cased before use.
- Sign In is refused with a reason while the Apple Account or password
  is empty, or while the server address is empty, not an
  `https` URL (plain `http` is accepted only for `localhost`/loopback),
  or the acknowledgement is not checked.
- The password leaves the sheet's model as soon as Sign In is pressed;
  it is held in memory by the sign-in session only until the session
  finishes, fails or is cancelled, and is never written to disk, logs
  or the account list.
- The code: whitespace is removed; anything but six digits is refused
  without a request. A wrong code keeps the Code stage with "The
  verification code is incorrect." A wrong password returns to
  Credentials with Apple's message.
- After the code is accepted the sheet reads the account's name and
  teams, adds the account, and closes. When the teams can't be read, the
  account is still added, with no teams, and the sign-in log says why
  ("teams not read: …"). `ycode appleid teams [--account <Apple ID>]`
  reads them again and saves them; it exits non-zero with a short reason
  when Apple's answer can't be read.
- A successful trusted-device HTTP response does not prove that a
  notification appeared on another device. The Code stage asks for a
  verification code **from** a trusted device, without claiming one was sent.
  When Apple refuses to notify the devices (§3.4), the Code stage says
  so instead of "…sent to your other devices": "Apple didn't send a code
  to your other devices (<Apple's reason>). Get a verification code on a
  device signed in to this Apple Account (in Settings, under Sign-In &
  Security), or send one by text message." The code field and the text
  message link stay.
- A refused text message keeps the Code stage (the sign-in stays open,
  a code from a device still works) with "Apple didn't send a text
  message (<Apple's reason>)." under it. A refused code check (403, 429)
  keeps the Code stage with Apple's reason.
- After the code is accepted, each request is made once; a failure
  returns to Credentials with a short message (a new sign-in needs a new
  code). When the password exchange after an accepted code still answers
  409, the message is "Apple accepted the code, then asked for two-factor
  authentication again." with the line "The anisette device profile or
  saved state may be incompatible. A freshly provisioned server with a
  current macOS client profile may help." A text message refused with 403
  shows the same possible-cause line even when the selected server already
  runs macOS anisette. The one-click suggestion of §4.1 appears only when
  the selected server is different from the suggested one.
- Messages are short and name the host: "Can't find the server
  <host>. Check the address.", "Can't connect to <host>. Check that the
  server is running and the address is right.", "<host> didn't answer
  in time. Try again.", "Apple's server answered 503 (busy or refused).
  Try again later.", "Apple's server refused the request (<status>).",
  "<host> answered <status>." Never an error dump. A provisioning
  refusal with −29003 adds a line: "Apple refused the anisette server's
  device data. Try a different anisette server."; −80046 adds "Apple may
  be refusing the anisette server's device data for sign-in. Try a
  different anisette server."
- After an anisette-related failure (§4.1) with another server selected,
  the problem ends with the line "Try mac-ani.jkcoxson.com, a
  macOS-based anisette server." and a link button "Use
  mac-ani.jkcoxson.com" sits under it. The button ends the sign-in,
  puts `https://mac-ani.jkcoxson.com` in the Server field, unticks the
  acknowledgement (another third party), clears the password and the
  code, and shows Credentials without a problem. Neither the line nor
  the button appears when the field already holds that server. After
  Sign In, when Apple asked for a text message, refused it with 403 and
  the devices were asked instead, the Code stage shows "Apple refused to
  send a text message (403)." with the two-factor line and the
  suggestion.
- The sheet's height follows its content. On Linux, when the window
  can't grow to it, the content scrolls and Cancel and the primary
  button stay at the bottom, inside the window.
- The sign-in log (standard error; `YCODE_APPLEID_LOG=0` turns it off)
  has one line per request: method, host and path, the GrandSlam
  operation, the HTTP status, a property-list answer's `Status` (`ec`,
  `au`, `em`), else a refusal's reason, else for a 2xx the answer's type
  and size, and the time. Each password exchange adds its decrypted
  `status-code` and `url`, and whether the device stayed the same (init
  against complete, and the exchange after the code against the first),
  per value as "same" or "changed", compared by digests held in memory.
  The last line of a failed sign-in is its short message. Never a header
  value, body, password, code, token or anisette value.

## 3. Protocol (interop facts)

All requests are HTTPS. Requests to `gsa.apple.com` carry the anisette
headers (§4) and the client headers `X-Mme-Client-Info`,
`X-Xcode-Version`, `X-Apple-App-Info: com.apple.gs.xcode.auth`.

1. **Endpoints**: `GET https://gsa.apple.com/grandslam/GsService2/lookup`
   returns a property list whose `urls` dictionary names `gsService`,
   `secondaryAuth`, `trustedDeviceSecondaryAuth`, `validateCode`,
   `midStartProvisioning`, `midFinishProvisioning`.
2. **Operations** are XML property lists posted to `gsService`:
   `{Header: {Version: "1.0.1"}, Request: {o: <operation>, cpd: {…}, …}}`;
   the answer's `Response.Status.ec` is 0 on success, otherwise `em` is
   the message to show.
3. **SRP-6a** with the RFC 5054 2048-bit group, g = 2, SHA-256 (k =
   H(N | PAD(g)), u = H(PAD(A) | PAD(B)), K = H(S)).
   - `init`: `A2k` = A, `u` = account, `ps` = [`s2k`, `s2k_fo`]; answer
     `sp` (protocol), `s` (salt), `i` (iterations), `B`, `c` (cookie).
   - Password key: PBKDF2-HMAC-SHA256 over SHA-256(password) (`s2k`) or
     over its lower-case hex text (`s2k_fo`), 32 bytes; x = H(s |
     H(":" | key)) (the identity is not in x).
   - `complete`: `M1` = H(H(N) xor H(PAD g) | H(account) | s | A | B | K),
     `c`; answer `M2` (= H(A | M1 | K), checked), `np` (HMAC-SHA256 with
     key HMAC(K, "HMAC key:") over H of the negotiation transcript,
     checked), `spd`.
   - `spd` is AES-256-CBC (PKCS#7) with key HMAC(K, "extra data key:")
     and IV the first 16 bytes of HMAC(K, "extra data iv:"); it holds
     `adsid`, `GsIdmsToken`, `sk`, `c` and, when a second factor is
     needed, `status-code` 409 with `url`.
4. **Second factor** (headers add `X-Apple-Identity-Token` = base64 of
   "adsid:GsIdmsToken"; `Accept: application/x-buddyml`, `Content-Type:
   application/x-plist`, the akd `User-Agent`, the anisette headers).
   The decrypted answer's `status-code` 409 asks for one; its `url` names
   the mode (`trustedDeviceSecondaryAuth`, `secondaryAuth`, `repair`).
   - Trusted devices: `GET trustedDeviceSecondaryAuth` right after the
     password exchange; Apple shows the code on the devices only when
     asked, so Ycode asks for any 409 whose `url` is not `secondaryAuth`
     or `repair` (also no `url`, a URL, or a name it doesn't know). A 2xx
     without a `Status` error means sent; a 403 (often an `xmlui`
     document with `<alert message="…">`) or a `Status` error means not
     sent, and a code generated on a device still works. Then `GET
     validateCode` with header `security-code`.
   - Text message: `GET https://gsa.apple.com/auth` (`Accept` and
     `Content-Type: application/json`) lists `trustedPhoneNumbers`
     (`id`, `pushMode`); then `PUT
     https://gsa.apple.com/auth/verify/phone` (no trailing slash: that is
     a 405) with `{"phoneNumber":{"id":<the first listed, else 1>},"mode":"sms"}`.
     A 412 answers with the account's `trustedPhoneNumbers`; Ycode asks
     once more with the first of them. Then `POST
     …/auth/verify/phone/securitycode` with
     `{"securityCode":{"code":"…"},"phoneNumber":{"id":…},"mode":"sms"}`.
   - A wrong code is `ec` −21669 (property list or a JSON
     `service_errors` code), or HTTP 400, 401 or 412; a 403 or 429 is a
     refusal with Apple's reason; a 5xx is an HTTP error.
   - After a code is accepted the SRP exchange is repeated once, then the
     app token; no request is retried.
   - Every GrandSlam request (and the anisette server's `get_headers`) has
     a 30-second limit (Ycode's choice). The anisette data is fetched
     last, just before each request goes out.
5. **App token**: operation `apptokens` with `u` = adsid, `app` =
   [`com.apple.gs.xcode.auth`], `c`, `t` = GsIdmsToken, `checksum` =
   HMAC-SHA256(sk, "apptokens" | adsid | app names); the answer's `et` is
   "XYZ" (also the AAD) | 16-byte nonce | ciphertext | 16-byte tag,
   AES-GCM with `sk`, holding `t[app] = {token, expiry (ms)}`.
6. **Developer services** use headers `X-Apple-I-Identity-Id` = adsid and
   `X-Apple-GS-Token` = the app token. Teams and the developer's name come
   from the property-list service
   `https://developerservices2.apple.com/services/QH65B2/<action>.action?clientId=XABBG36SBA`
   (`listTeams`, `viewDeveloper`). The `listTeams` answer is a property
   list whose `teams` array holds one dictionary per team: `teamId`,
   `name`, `type` (for example "Individual" or "Company/Organization"),
   `status` and the membership details. Ycode keeps every entry that has
   a `teamId` (a number is turned into text), uses the ID as the name when
   `name` is missing, and keeps `status`; an entry without a `teamId` is
   skipped. Apple may send this answer compressed (`Content-Encoding:
   gzip`): every request to Apple's hosts asks for and accepts a
   compressed answer and decodes it before parsing, on macOS and on Linux.
   Everything else uses App Store Connect
   API resources under `https://developerservices2.apple.com/services/v1/`
   (`bundleIds`, `bundleIdCapabilities`, `certificates`, `devices`,
   `profiles`), always sent as POST: a GET or DELETE carries
   `X-HTTP-Method-Override` and a JSON body
   `{"urlEncodedQueryParams": "<query>&teamId=<team>"}`; a POST or PATCH
   carries `data.attributes.teamId`.

## 4. Anisette data

GrandSlam requires device data ("anisette": `X-Apple-I-MD`,
`X-Apple-I-MD-M`, `X-Apple-I-MD-RINFO`, `X-Apple-I-MD-LU`,
`X-Mme-Device-Id`, client time, locale, time zone) that only Apple's
software computes.

- **macOS and Linux**: the user names an anisette server (protocol v3:
  `GET /v3/client_info`; a WebSocket `/v3/provisioning_session` that
  relays GrandSlam's `midStartProvisioning`/`midFinishProvisioning`;
  `POST /v3/get_headers`). The Server field starts with
  `http://127.0.0.1:6971`, the address of the self-run macOS-backed
  server in `docs/APPLE-ACCOUNT-LINUX.md` (owner decision, 2026-12-15:
  that setup completed sign-in where the public server did not); a
  server saved by an earlier sign-in is shown instead. When nothing
  answers there, Sign In fails with the usual "Can't connect to
  127.0.0.1…" message. `https://mac-ani.jkcoxson.com`, a public server
  that runs macOS anisette (xtool's default), stays the one-click
  suggestion of §2. The acknowledgement starts unticked
  and Sign In is refused until it is ticked, so nothing is sent to any
  server before that. The sheet discloses that the server is a third
  party that sees the device data of every request (not the password or
  codes) and requires the acknowledgement. A server the user runs (for
  example anisette-v3-server in Docker on `http://127.0.0.1:6969`) is
  typed in the same field. (The earlier automatic fill of
  `http://127.0.0.1:6969` when a server answers there applies only to an
  empty field, so it no longer happens by default.) The device's provisioning (`adi_pb`) is kept with
  the account secrets and forgotten when the server changes. A new sign-in
  sheet starts with the third-party acknowledgement unticked, even if a
  previously saved server was acknowledged. Editing the Server address
  clears that acknowledgement until the user ticks it for the new address.
- No route through the system's own frameworks is used.

### 4.1 Android-based and macOS-based servers

Reports associate GrandSlam two-factor refusals with anisette data computed
with Android's libraries. The same symptoms can also occur with a
macOS-derived server whose client profile is old. These failures suggest
checking the selected server and profile; they do not identify the backend. A server run by the user with a macOS backend, a
current macOS client profile and fresh provisioning state completed the
whole sign-in (two-factor authentication, app tokens, teams) on ARM64 Linux
where the public mac-ani server gave the second 409. The failures:

| Failure | Where |
|---|---|
| `finishMachineProvisioning` refused with −29003 ("possible environment mismatch") | provisioning, before the password |
| a 403 on a text-message request (`GET /auth` or `PUT /auth/verify/phone`) while the text isn't sent | Send Code by Text Message, or Sign In when Apple asked for a text message |
| the password exchange after an accepted code answers 409 again | after Continue on the Code stage |
| −80046 ("This action cannot be completed at this time") | after the code (Ycode's addition: the error xtool #378 reports, same cause) |

Each of these shows the suggestion of §2 when a different server is
selected. Hosts that public lists name
as Android-based get the warning "Two-factor authentication may fail
with this server: it computes the device data with Android's libraries,
which have been associated with refused two-factor steps. A macOS-based server such as
mac-ani.jkcoxson.com is suggested." under the Server field while the
typed address's host is on the list (case-insensitive, with or without
a scheme, port or path; a subdomain such as `new.ani.sidestore.io` is a
different host). It is a warning only: Sign In stays available.

The list: `ani.sidestore.io`, `ani.stikstore.app`, `ani.sidestore.app`,
`ani.sidestore.zip`, `ani.846969.xyz`, `ani.neoarz.xyz`, `ani.xu30.top`,
`anisette.wedotstud.io`.

## 5. Stored data

| What | Where |
|---|---|
| Account list (address, name, teams, token expiry) | `AppleAccounts/AppleAccounts.json` next to the signing store (`~/Library/Application Support/Ycode/AppleAccounts` on macOS, `~/.local/share/Ycode/AppleAccounts` on Linux; `YCODE_APPLE_ACCOUNTS` overrides). No secrets. |
| Token (adsid, app token, expiry) and anisette provisioning | macOS: the login keychain, generic passwords of service "Ycode Apple Accounts". Linux: `AppleAccounts/Secrets/*.sealed`, AES-GCM under the identity store's key (Secret Service or a 0600 key file). |
| Password, verification codes | Nowhere. |

## 6. Automatic provisioning with an account

For a bundle identifier, team, platform, entitlements and devices:
register missing devices (a 409 means already registered); find the App
ID by exact identifier or create it; add each capability the
entitlements need (a personal team skips paid capabilities and reports
them); reuse a development certificate whose private key is in Ycode's
identity store, otherwise create a key pair and CSR (RSA-2048, SHA-256)
and request a `DEVELOPMENT` certificate — on a personal team, only after
the user agrees to revoke the existing development certificates; delete
profiles named "Ycode Development: <bundle id>" and create a new one with
the certificate and devices; write it to the profiles folder as
`<UUID>.mobileprovision` (`.provisionprofile` for macOS).

## Evidence

| Claim | Level |
|---|---|
| §3 endpoints, operations, SRP parameters, spd/np, second factor, app tokens, developer-services rewriting | 1 (xtool, MIT, read at a6373094: `GrandSlam/*`, `DeveloperServices/*`) |
| §3 SRP-6a arithmetic | 1 (RFC 5054, tested with its Appendix B vectors) |
| §4 anisette fields and the v3 server protocol | 1 (xtool `Anisette/*`) |
| §3.4 the trusted-device answer (403, `xmlui` alert), `GET /auth` and its `trustedPhoneNumbers`, the 412 list, the JSON text-message requests, no trailing slash | 1 (xtool, MIT: pull request #405 (live-tested request sequence), issues #283, #345, #424 (quoted answers), `GrandSlamTwoFactorAuthenticateOperation` at a6373094) |
| §3.4 Apple refuses two-factor steps for anisette data from Android-derived servers (−80046); GSA's edge answers 503 to inconsistent client identification | 1 (xtool issues #378, #404, #510; pull requests #380, #406) |
| §4.1 the list of Android-based hosts | 1 (iloader, MIT, https://github.com/nab138/iloader: `src/pages/Settings.tsx` at commit 0464ab04 (2026-12-03), the list headed "Old android servers"; read 2026-12-15) |
| §4 `mac-ani.jkcoxson.com` runs macOS anisette and is xtool's default | 1 (xtool, MIT: `Sources/XKit/GrandSlam/Anisette/OmnisetteADIProvider.swift` on main, read 2026-12-15; pull request #380, release 1.23.0 (2026-10-22); iloader's current list at 0464ab04 puts it first among "new mac/windows servers") |
| §4.1 the failures that point to an Android-based server (−29003, 403 on text messages, a second 409 after the code, −80046) | 1 (xtool issues #345, #378 and pull request #380); the owner's live tries of 2026-12-14 and 2026-12-15 (`docs/beta7/b7-f15-appleid.md`) |
| §2, §4.1 macOS-derived servers can give the same 403 and second 409; an old client profile may be a cause; the neutral error text and consent reset | 3 (owner's 2026-12-15 live Ycode trace with public mac-ani and UI observation); external black-box comparison in [iloader #1304](https://github.com/nab138/iloader/issues/1304) |
| §4.1 a self-run macOS-backed server with a current client profile and fresh state completes sign-in on ARM64 Linux | 3 (owner's 2026-12-15 18:33 live Ycode trace on the Thor: second password exchange 200, `apptokens` 200, `listTeams.action` 200; server anisette-server-rs, GPL-2.0, `--backend macos`) |
| §2 the account is kept with no teams when they can't be read, the "teams not read" log line, `ycode appleid teams` | Ycode's own (orchestrator's decision 2026-12-15, after a live sign-in on the Thor stored an account with no teams) |
| §3 the `listTeams` entry keys and the lenient reading | 1 (xtool, MIT: `DeveloperServicesTeam` at 27c3022a) |
| §3 the `listTeams` answer can arrive gzip-compressed, and Linux didn't decode it | 3 (Ycode's own log on the Thor, 2026-12-15: `listTeams.action` 200, `text/x-xml-plist`, 1206 bytes that began with the gzip signature, so the property-list parser refused them) |
| §2, §4, §4.1 the default Server text, the suggestion with its fill button, and the warning (never a block) | the owner's decisions of 2026-12-15 (`docs/beta7/b7-f15-appleid.md`, "Owner decisions of 2026-12-15") |
| §2, §4 the default Server text `http://127.0.0.1:6971` (replacing mac-ani as the starting text) | the owner's decision of 2026-12-15 evening, after the live results |
| §3.4 the two-factor request headers, exactly (15 names, values and formats) and the second exchange after the code | 1 (xtool `GrandSlamTwoFactorRequest`, `GrandSlamClient`, `AnisetteData`, `DeviceInfo`, `GrandSlamAuthenticateOperation` at a6373094) |
| §2 asking the devices for an unknown mode, the 30-second limit, the short messages, the sign-in log, the sheet's scrolling | Ycode's own (B7-F15-APPLEID, `docs/beta7/b7-f15-appleid.md`) |
| §4 a user-chosen server on both platforms | orchestrator's decision 2026-12-11 (`docs/beta7/b7-appleid.md`) |
| §6 provisioning order, capability table, free-team limits | 1 (xtool `ProvisioningOperation`, `AddAppOperation`, `FetchCertificateOperation`, `FetchProfileOperation`) |
| §1–§2 sheet layout and texts | Ycode's own design (HIG); Xcode's sheet was not observed for this spec — a parity observation is pending |
