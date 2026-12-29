# Hosting checklist

What a fresh deployment gets, and what to set before it faces the internet.

| Setting | Default | State | What to do |
| --- | --- | --- | --- |
| `SECRET_KEY_BASE` | Generated at first boot (128 hex characters) into `docuseal.env`, mode 0600. There is no built-in value. | Safe | Keep the file and the volume it lives on. Losing it logs everyone out and makes encrypted settings unreadable, so also set `ENCRYPTION_SECRET` and back it up. |
| Administrator account | None. The first visitor to `/setup` creates it. | Safe once set up | On a public host, set `SETUP_TOKEN` before the first start: the setup form then also asks for it. |
| Sign-up | None. Accounts are created by an administrator's invitation. | Safe | Nothing to do. |
| Debug and development routes | Mounted only when `RAILS_ENV=development` (mail preview, debugger). | Safe | Never run production with `RAILS_ENV=development`. |
| CORS | No CORS middleware: browsers cannot read responses cross-origin. | Safe | Call the API from a server, or put a proxy that adds CORS in front. |
| HTTPS | `FORCE_SSL` unset means plain HTTP, session cookies without the Secure flag and no HSTS. | **Opt in** | Set `FORCE_SSL` to your public host name (the bundled `docker-compose.yml` does). The app logs a warning at boot when it is unset. |
| Cookie flags | Session cookie is HttpOnly and SameSite=Lax; Secure is added by `FORCE_SSL`. | Safe with `FORCE_SSL` | Set `FORCE_SSL`. |
| Host header | Any host is accepted unless `ALLOWED_HOSTS` is set. Absolute links in e-mails and shared forms are built from `HOST`/the stored app URL, never from the request. | **Opt in** | Set `ALLOWED_HOSTS` to a comma separated list (wildcards such as `*.example.org` work). `/up` stays reachable for health checks. |
| `HOST` | `localhost`. | Set it | Links in e-mails point to this host. |
| Notice for signers | None. | **Opt in** | `SIGNING_NOTICE_TEXT` (plain text), `SIGNING_NOTICE_LINK_URL` (https) and `SIGNING_NOTICE_LINK_LABEL` show your own notice at the top of every signing page, for example what is recorded and who receives it. |
| Notice for senders and before deleting | None. | **Opt in** | `SENDER_NOTICE_TEXT`, `SENDER_NOTICE_LINK_URL`, `SENDER_NOTICE_LINK_LABEL` show a note beside the send buttons; `DELETE_NOTICE_*` adds one to the confirmation of a permanent delete. Plain text, https link. |
| Footer links | None. | **Opt in** | `FOOTER_LINK_1_LABEL` and `FOOTER_LINK_1_URL` (https), up to `_3_`, at the foot of signed-in pages. |
| Accept step | None. | **Opt in** | `TERMS_VERSION` (with `TERMS_TEXT`, `TERMS_URL`, `TERMS_PRIVACY_URL`; the app does not start without an https `TERMS_URL`) makes signed-in people tick one box before they upload, create or send, in the app, the API and MCP (error code `terms_acceptance_required`). A new version asks again. Signers without an account are never asked. |
| Signature reason | `Signed with DocuSeal.com` inside each PDF signature. | **Opt in** | `SIGNATURE_REASON` (plain text, up to 200 characters) applies to files signed from then on. |
| `ASCII_DOWNLOAD_NAMES` | `false`: download links carry the file name as it is. | **Opt in** | Set `true` when a gateway in front of the app refuses percent-escapes in a path. Links then use a plain name; the downloaded file keeps its real one. |
| Help links | The upstream support address, Discord and AI assistant links, and a newsletter step after setup. | **Opt in** | `SUPPORT_EMAIL`, `DISCORD_URL`, `CHATGPT_URL` and `NEWSLETTER_URL` replace them. An empty value hides the link; an empty `NEWSLETTER_URL` also removes the newsletter page, so no address can be sent. |
| Permanent deletions | Recorded in the database (ids and times only) for at least 90 days; older records go with the next deletion or export. | **Opt in** | `DELETION_LIST_FILE` keeps a restored backup closed until its deletions are applied again, see [below](#restoring-a-backup). Set `DELETION_RECORD_DAYS` if you keep backups longer than 90 days. |
| Database password | The sample `docker-compose.yml` uses `postgres` and does not publish the database port. | Change for real use | Use your own password and keep the port private. |

`bin/rails runner 'puts ProductionDefaultsCheck.warnings(ENV)'` prints the weak
settings of the current environment.

## Restoring a backup

A backup still holds what was deleted after it was made. The app records every permanent
deletion of a document, a template, a user or an account: the kind, the id, when the row was
created and when it was deleted. Keep a copy of that list outside the database, and a restored
backup cannot bring a deleted document back.

Run the commands below in the app's folder (`/app` in the container image).

**Set up**

1. Create the list: `NEW_LIST=true bin/rails 'deletions:export[/data/deletions/list.txt]'`.
   Write down the day: the list covers deletions from then on. The list and the database now share
   a random number, so the list of another installation is refused.
2. Repeat `bin/rails 'deletions:export[/data/deletions/list.txt]'` every few minutes, also when
   nothing was deleted, one at a time, and copy the file to another machine each time. Raise an
   alarm when the copy gets old. An old list never stops the app.
3. Mount the folder read-only in the app and the worker: the folder, not the file, because each
   export replaces the file. Only the export may write there: the checksum in the list finds
   damage, not a person who changes it.
4. Set `DELETION_LIST_FILE=/data/deletions/list.txt` for the app and the worker. From now on they do
   not start when the list is missing, damaged or from another installation, or names a deletion
   that the database does not know. Use the same `DELETION_RECORD_DAYS` for the app, the worker
   and the export.

Deletions made directly in the database are not recorded. If you bring a wrongly deleted document
back from a backup, its record stays, and the next restore deletes it again.

**After a restore**

1. Keep the app and the worker stopped, and stop the export. Start with an empty Redis.
2. Restore the newest backup of the database. A backup made before the list existed has no list:
   use only the newest one, never an older one.
3. Put the newest copy of the list in place, and collect the app's log lines with
   `record_removed_for_good` from the last minutes before the loss. The list says until when it is
   complete (`complete-until`); the log lines cover the time after that. Write that time down next
   to the time of the loss: any older list of the same installation can open a restored database,
   and the app cannot tell. Take the copy from the other machine, not one lying on the restored one.
   **If both are missing, do not open the app before the person responsible for privacy has
   decided.**
4. Always run this, even if the app would start: `bin/rails 'deletions:apply[/data/deletions/list.txt,/data/last-lines.log]'` (the log file is
   optional; plain and JSON log lines both work). It deletes again what is on the list, removes
   files without a document, sends nothing, and can be repeated. The app stays closed until it has
   finished. Read what it prints:
   - `KEPT` names something on the list with content that is not on the list. Decide for every kept
     item and run the command again with all decisions: `KEEP=user:3` leaves an item,
     `DELETE=template:12` deletes it with everything in it.
   - An empty list, or the list of another installation, is refused, and so is every list for a
     backup made before the list existed. Look for the right one first. `ACCEPT_LIST=true` is your
     word that this is the right list.
   - `deleted=0` with many `already_gone` can mean that it is the wrong list.
   - `complete_until` must be the time you wrote down.
   - `other_log_lines` counts lines with the event's name that the command did not use. If it is not
     0, look at them: a deletion that another log tool wrapped in its own format is only counted,
     not applied.
   - If the command can never finish, because an old file storage cannot be reached any more or
     every copy of the list was lost on the way, the app opens only without `DELETION_LIST_FILE`.
     The person responsible for privacy decides that.
     Exports of the list then stay blocked until the unfinished run is cleared by hand:
     `DELETE FROM deleted_records WHERE record_type = 'replay'`.
5. Restore only the files that still belong to something. This query names them:
   `SELECT key FROM active_storage_blobs WHERE id IN (SELECT blob_id FROM active_storage_attachments)`.
6. The database gives out ids again that were used after the backup. If other systems keep ids of
   documents, raise the id counters first.
7. Run the export once, then start the app, the worker and the regular export.
