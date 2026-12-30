# Dhruvanta Sign, powered by DocuSeal

Turn a PDF into a fillable form in your browser. Invite people to sign in order or all at once. They can sign on a phone in many languages.

[Open Dhruvanta Sign](https://sign.dhruvantasystems.com) · [How signatures work](HOW_SIGNATURES_WORK.md) · [Report a security issue privately](SECURITY.md)

![A PDF form branches out to two signers and comes back as a signed document.](docs/readme/signing.svg)

Dhruvanta Sign is an open-source, modified fork of [DocuSeal](https://github.com/docusealco/docuseal). It is not affiliated with or endorsed by DocuSeal LLC.

## From blank fields to a signed PDF

| Step | What you can do |
| --- | --- |
| Prepare the form | Add fields for text, dates, initials, signatures, checkboxes and files. |
| Choose who signs | Set a signing order or let several people sign in parallel. Send email notifications over SMTP. |
| Check the result | The app applies an electronic signature to the PDF automatically. You can verify the signature. |

Manage users and accounts in the app. Store files on disk, Amazon S3, Google Cloud Storage or Azure. Connect your own software through the REST API and webhooks.

Single sign-on and other [optional integrations](docs/integrations.md) stay off until you configure them.

## Run it yourself

### Try it locally with Docker

Build the image from this repository. The last command mounts a local data directory and exposes the app on your machine.

```sh
git clone https://github.com/Dhruvanta-Systems/dhruvanta-sign.git
cd dhruvanta-sign
docker build -t dhruvanta-sign .
docker run --name dhruvanta-sign -p 127.0.0.1:3000:3000 -v "$PWD/data:/data" dhruvanta-sign
```

Open <http://localhost:3000> and complete setup. The first visitor to `/setup` creates the administrator account. By default, the container stores SQLite data under `/data`.

### Use your own domain with Docker Compose

The included `docker-compose.yml` runs PostgreSQL and uses Caddy for automatic HTTPS.

> **Compose pulls the upstream image by default.** To run Dhruvanta Sign, build the image above, skip `docker run` and replace `image: docuseal/docuseal:latest` under `services.app` with `image: dhruvanta-sign`.

Before the first public start, set `SETUP_TOKEN` in the app service’s environment. Replace the sample database password in both the PostgreSQL service and the app’s `DATABASE_URL`. Review the checklist in `docs/hosting.md`.

Replace the example hostname with your domain and run this from the repository directory. If you started the local container, stop it first to free port 3000.

```sh
HOST=sign.example.com docker compose up
```

### Configuration

| Variable | Purpose |
| --- | --- |
| `HOST`, `APP_URL` | Set the public hostname or URL for links and emails. |
| `FORCE_SSL` | Redirect to HTTPS and send HSTS. The bundled Compose file sets this to the public hostname. Leave it off if your own proxy already terminates TLS. |
| `DATABASE_URL` | Connect to PostgreSQL or MySQL instead of SQLite. |
| `SOURCE_CODE_URL` | Set the destination of the “Source code” link. Use it to offer users the source of your modified version as required by the AGPL. |
| `SIGN_DISABLE_ACCOUNT_INFRA_SETTINGS` | Hide per-account SMTP, storage, SMS and signing-certificate settings, and the application URL field and the search index button on the Account page, when you manage them centrally. SAML SSO settings are hidden too (also when `AUTH_MODE=external`). |
| `HIDE_SETTINGS` | Comma-separated settings to hide: `account` (the Account menu link), `plans` (the Plans menu link), `test_mode` (the Test mode toggles; entering test mode is refused, leaving it still works). |
| `MOBILE_APP_ANDROID_URL`, `MOBILE_APP_IOS_URL` | Set the store listing the “Install app” banner links to on Android and iOS phones. An empty value hides the banner on that platform. Unset keeps the default listing. |

## Follow upstream releases

This fork tracks the upstream `master` branch. We keep changes small and general so we can offer them back upstream. Use **Sync fork** on GitHub to bring in new releases.

## License and attribution

Dhruvanta Sign, powered by DocuSeal, is distributed under the [GNU AGPL v3](LICENSE) (AGPL-3.0). Under the [Section 7(b) additional terms](LICENSE_ADDITIONAL_TERMS), you must keep the original DocuSeal attribution visible in interactive user interfaces.

Upstream files are © 2023–2026 DocuSeal LLC. Changes in this fork use the same license. If you run a modified version over a network, you must offer its source code to users who interact with it.

### Trademarks

The AGPL covers the source code only. The name “Dhruvanta Sign” and its logo are not licensed for use by modified versions. DocuSeal’s names and marks belong to DocuSeal LLC.
