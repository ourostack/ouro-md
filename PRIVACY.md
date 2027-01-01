# Ouro MD Privacy

Ouro MD is a local-first Markdown editor. Your documents stay on your Mac.

## Telemetry

Direct-download release builds include optional anonymous product telemetry sent to PostHog when a PostHog project key is embedded by the release package. Telemetry is off by default (opt-in) and sends nothing until you enable it.

If you opt in, Ouro MD sends:

- App launch events.
- Update check, stage, install, defer/cancel, and failure status events.
- Document create/open events with coarse file-type flags.
- Document save/open/rename/reload success or failure events with coarse codes
  such as `manual`, `autosave`, `write_failed`, `editor_not_ready`,
  `collision`, or `keep_edits`.
- Welcome document shown, and links from one document to another opened or failed.
- Files that another app changed, deleted or restored while they were open, and
  how a conflict was resolved.
- Edits from another app or an assistant, such as Shortcuts or Siri, applied or
  refused.
- Print completed, cancelled or failed events.
- Document controls that could not be prepared.
- Folder open events.
- Writing Tools session start and end events (never the text being rewritten).
- Export success, cancel or failure events with the export format.
- Editor web-view crash recovery events.
- The time of each event, app version, bundle id, macOS version, architecture, and
  an anonymous install id stored in local preferences.

Representative dogfood events include `ouro_md_app_launched`,
`ouro_md_update_check_completed`, `ouro_md_document_opened`,
`ouro_md_document_save_completed`, `ouro_md_document_save_failed`,
`ouro_md_document_renamed`, `ouro_md_document_external_reload_completed`, and
`ouro_md_export_completed`. If the editor web view crashes, Ouro MD emits a
crash event and then a recovery-completed event after recovered text is loaded
back into the editor.

Ouro MD does not send:

- Document contents.
- Filenames.
- Folder paths.
- Search queries.
- Clipboard contents.
- Raw error messages.
- PostHog session replay or autocapture data.
- Personal profile data; events set `$process_person_profile` to `false`.
- A record of your internet address. PostHog sees it when an event arrives, as any website does; each event tells PostHog to store `0.0.0.0` instead and not to work out where you are. Versions released in 2026 or the first days of January 2027 may not ask for that, so PostHog may have stored the address with their events.

## Opt In and Opt Out

Telemetry is off by default. To opt in, open **Ouro MD -> Settings -> Telemetry** and turn on **Share anonymous usage telemetry**. Turn it off in the same place at any time.

App Store builds and local development builds without an embedded PostHog key keep telemetry strictly off.

## Notes For Maintainers

`make-app.sh` can embed telemetry configuration from `OURO_MD_POSTHOG_KEY` /
`OURO_MD_POSTHOG_HOST`, or Spoonjoy-style `VITE_POSTHOG_KEY` /
`VITE_POSTHOG_HOST`. These values are release-time inputs and are not committed
to the repository.

Runtime ambient PostHog environment variables do not enable telemetry.

To reset the local anonymous telemetry id, quit Ouro MD and run:

```sh
defaults delete bot.ouro.md ouro.telemetry.distinctID
```
