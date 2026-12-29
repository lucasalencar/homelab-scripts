# AdGuard Home

DNS-level ad blocking and network-wide filtering.

## Scripts

| Script | Description |
|---|---|
| `install.sh` | Creates the LXC container, installs AdGuard Home, and runs `configure.sh`. |
| `configure.sh` | Idempotently configures upstream DNS, DNS rewrites, query log retention, and blocklists via the AdGuard Home API. |
| `update.sh` | Updates packages inside the container. |

## Usage

```bash
# Full install + configuration
bash adguard-home/install.sh

# Re-apply full configuration (idempotent)
bash adguard-home/configure.sh

# Run only specific sections (login session is reused via cookie)
bash adguard-home/configure.sh filters
bash adguard-home/configure.sh upstream retention
bash adguard-home/configure.sh --help
```

Sections: `all` (default), `upstream`, `rewrites`, `retention`, `filters`.

Optional overrides for `configure.sh`:

- `ADGUARD_QUERYLOG_RETENTION_DAYS` (default: `7`)
- `ADGUARD_UPSTREAM_DNS` (default: `https://security.cloudflare-dns.com/dns-query`)

## Execution order

```
install.sh  ──calls──► configure.sh
update.sh   (run any time to upgrade)
```
