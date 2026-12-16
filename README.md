# Dhruvanta Sign

**Dhruvanta Sign, powered by DocuSeal**: open-source document filling and e-signing.

Dhruvanta Sign is a modified fork of [DocuSeal](https://github.com/docusealco/docuseal). It is not the original
and it is not affiliated with or endorsed by DocuSeal LLC. It follows upstream `master` closely: changes here are
kept small and general so they can be offered back upstream. Use **Sync fork** on GitHub to bring in new upstream
releases.

The hosted service runs at <https://sign.dhruvantasystems.com>.

## Features

- Build fillable PDF forms in the browser (signature, initials, date, text, checkbox, file and more field types)
- Several signers per document, in order or in parallel
- Automatic PDF e-signature and signature verification
- Email notifications over SMTP
- File storage on disk, Amazon S3, Google Cloud Storage or Azure
- Users and accounts management
- Mobile-friendly signing in many languages
- REST API and webhooks
- Optional single sign-on and integrations, all off until configured (see [docs/integrations.md](docs/integrations.md))

## Run it yourself

Requirements: Docker. Build the image from this repository:

```sh
git clone https://github.com/Dhruvanta-Systems/dhruvanta-sign.git
cd dhruvanta-sign
docker build -t dhruvanta-sign .
docker run --name dhruvanta-sign -p 3000:3000 -v "$PWD/data:/data" dhruvanta-sign
```

Then open <http://localhost:3000>. By default the container uses SQLite in `/data`. Set `DATABASE_URL` to use
PostgreSQL or MySQL instead.

To run under your own domain with automatic HTTPS, use the included `docker-compose.yml`. It pulls the upstream
DocuSeal image by default; to run this fork, build the image as above and change the app's `image:` to `dhruvanta-sign`.

```sh
HOST=sign.example.com docker compose up
```

### Configuration

| Variable | Purpose |
| --- | --- |
| `HOST`, `APP_URL` | Public host name or URL used in links and emails. |
| `FORCE_SSL` | Redirect to HTTPS and send HSTS. Leave it off when a proxy in front already terminates TLS. |
| `DATABASE_URL` | PostgreSQL or MySQL connection, instead of the default SQLite. |
| `SOURCE_CODE_URL` | Where the "Source code" link points. Required by the AGPL when you run a modified version. |
| `SIGN_DISABLE_ACCOUNT_INFRA_SETTINGS` | Hide the per-account SMTP, storage and SMS settings when the operator manages them centrally. |

## Security

Please report vulnerabilities privately as described in [SECURITY.md](SECURITY.md). How signatures are made and
verified is described in [HOW_SIGNATURES_WORK.md](HOW_SIGNATURES_WORK.md).

## License

Distributed under the GNU AGPL v3 with the Section 7(b) additional terms from upstream: the original DocuSeal
attribution must stay visible in interactive user interfaces. See [LICENSE](LICENSE) and
[LICENSE_ADDITIONAL_TERMS](LICENSE_ADDITIONAL_TERMS).

Files that come from upstream are © 2023-2026 DocuSeal LLC. Changes in this fork are released under the same licence.
If you run a modified version for users over a network, you must offer them its source code.

### Trademarks

The AGPL covers the source code only. The name "Dhruvanta Sign" and its logo are not licensed for use by modified
versions. DocuSeal's names and marks belong to DocuSeal LLC.
