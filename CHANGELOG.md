# Changelog

## 1.0.3 — Installer icon

- Give the mounted disk image the standard macOS drive icon with the IP State globe badge.

## 1.0.2 — Refresh and recovery reliability

- Refresh both IP addresses as soon as a probe confirms recovery during a retry wait.
- Use elapsed time for probe cooldowns, so changes to the system clock cannot delay checks.
- Reject stale address results after a network change and preserve location lookups when refreshes overlap.
- Keep alert delivery and permission requests consistent when settings change or the app quits.
- Complete interrupted history trims on startup so older entries cannot reappear when the limit rises.

## 1.0.1 — DMG download

- Add a universal DMG with a branded background, installation arrow, and Applications shortcut.
- Publish SHA-256 checksums for both the DMG and ZIP downloads.
- Keep the signed ZIP as the archive for app updates.

## 1.0.0 — First stable release

- Publish the first stable release with public IP and location display, IP-change alerts, and optional connection alerts.
- Include configurable menu bar items, automatic address-family selection, remembered locations, and optional local history.
- Offer signed app updates through the stable channel, with optional daily checks and preview releases.
- Preserve existing IP State settings when updating from 0.11.0.

## 0.11.0 — App updates

- Add Check for Updates to the menu with Sparkle's native update interface.
- Add optional daily app update checks and an opt-in preview channel.
- Verify signed update archives before extraction and require confirmation before installation.
- Generate the update feed from published releases on a separate `updates` branch.

## 0.10.6 — IP State identity

- Use IP State names for the app identity, settings, modules, tests, logging, and live-test flags.
- Start with fresh settings instead of migrating earlier app identities or display modes.
- Use current name limits when a saved layout has no explicit limits.
- Run release jobs only for new tags and skip versions that already have a release.

## 0.10.5 — VPN defaults and responsive IP checks

- Show the country flag and country code by default on new installations.
- Limit optional city names to 16 characters and country names to 20 on new installations.
- Preserve existing layouts, unlimited names, and saved preferences across upgrades.
- Document the complete default configuration and its rationale.
- Poll public addresses independently of location enrichment, preserving pending location results and one alert per change.
- Reset retry backoff after network changes and wake so a new VPN path receives prompt checks.
- Share connectivity probes across refreshes without losing results when a waiter cancels.
- Cancel queued IP alerts when their switch is disabled, and avoid permission requests from canceled test alerts.
- Keep muted or canceled IP changes silent when alerts are re-enabled before location lookup finishes.

## 0.10.4 — Faster recovery and remembered locations

- Clear the outage icon as soon as either IP address resolves, before location lookup finishes.
- Check for Internet recovery independently of IP lookup backoff during confirmed outages.
- Refresh both address families when the recovery probe succeeds. Off still disables timer retries.
- Remember locations for up to 100 IPs across restarts. Refresh day-old results and expire them after seven days.

## 0.10.3 — Initial public preview

- Show public IP, country, city, and editable city codes in the macOS menu bar.
- Choose and reorder visible components, with character limits for names.
- Track IPv4 and IPv6 independently and select the available family automatically.
- Check on a configurable interval, network changes, wake, launch, and manual refresh.
- Notify about IP changes and optional connection loss or recovery.
- Use four location providers with response validation and fallback behavior.
- Keep optional local history with a configurable retention count.
- Include a native Icon Composer icon and a fallback for older macOS versions.
