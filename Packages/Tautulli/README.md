# Tautulli on iPhone

Minimum supported server: 2.18.0 (header authentication). Contract reference: [2.19.2 API implementation](https://github.com/Tautulli/Tautulli/blob/v2.19.2/plexpy/api2.py) and [commands](https://github.com/Tautulli/Tautulli/blob/v2.19.2/plexpy/webserve.py). Enter the service root including HTTP_ROOT, not the API path. Use HTTPS. HTTP exposes all headers and viewing data. We never fall back to an apikey query, follow redirects or accept an invalid certificate.

The required read is get_activity using X-Api-Key. Older query-only servers are unsupported; unknown versions are evaluated by response, not rejected by version string. server_status can report Plex disconnected; missing status support is not proof of an outage. get_stream_data is optional: keep the original activity if details disappear. get_tautulli_info, docs, docs_md and get_date_formats are optional discovery commands, not prerequisites. There is no direct Plex API or Plex token. Stopping playback requires explicit per-stream opt-in, confirmation and a fresh match of both session identifiers and playback context. Never retry a write on a lost response.

## Server writes

Keep backup and export reservations in the installation session, not a screen. Recheck the reviewed library name, type and unique numeric section before submitting. If the reply is lost, check Tautulli before requesting another export or backup. Acknowledgement clears only the checked attempt after the request returns and never retries it. Reservations are in memory and do not survive app termination. An accepted request is not evidence that a file was created.

## Alternate addresses

Plex machine identity does not identify a Tautulli database. Stock 2.19.2 does not expose a stable instance ID through the read-only information calls. Pairing therefore requires trusted HTTPS proxies that overwrite `X-Magnesium-Tautulli-ID` in the identity response with a distinct UUID for each Tautulli instance, identical across its two routes. Do not reflect client input. Without that assertion use separate installations. No QR scanner is offered because a compatible non-registering format has not been verified.

## Foreground delivery and extensions

The opt-in inbox observes activity only while the screen is active. It records transition types and times, not titles or viewers. Repeated states are coalesced. Quiet hours suppress new entries from 22:00 to 07:00 device time. Disabling clears entries immediately. A foreground pin routes only to a currently matched stream in its original installation. Leaving activity, losing the stream or replacing the installation clears the snapshot. The authenticated Shortcut reads only the selected in-memory count and timestamp, expiring after 60 seconds. It never wakes a server.

Official remote registration does not establish a Magnesium push transport. Do not register devices, send test notifications or promise background delivery. A future relay would require separate consent, revocable per-installation subscriptions, event deduplication, quiet hours, opaque routing identifiers validated after unlock, and demonstrated delivery and revocation. A WidgetKit extension needs approved provisioning and a privacy-reviewed shared snapshot store. ActivityKit also needs a supported extension and an explicit end/expiry policy; foreground updates cannot guarantee live background tracking. No lock-screen widget, Live Activity or push entitlement ships here.

The URL, key and proxy headers form a single installation-scoped Keychain record. Never put them, server errors, URLs, titles, identities, IPs, paths, session keys or history in logs, telemetry or shipped captures. Viewing data is private and memory-only. Use only the invented movie, episode, music and live TV examples in Activity.demo for demonstrations. Identifiers are local to one installation; live session_key and historical row_id are not interchangeable. Remove the installation to erase its connection. No server data is deleted.
