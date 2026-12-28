# Security Policy

## Supported Versions

| Version | Supported |
| --- | --- |
| `0.1.x` | Yes |

## Security Practices

- Untrusted external API/RSS text is sanitized and length-bounded before display.
- XML parsing disables external entity resolution (`shouldResolveExternalEntities = false`).
- External links are restricted to `http`/`https` schemes.
- Optional `ntfy` Bearer tokens are stored in **macOS Keychain**, never in `UserDefaults` or JSON caches.
- Automatic development/simulation controls are excluded from production Release builds via `#if DEBUG`.

## Reporting a Vulnerability

Please **do not** open a public issue for security vulnerabilities. Instead, report privately via GitHub Security Advisories on this repository once public, or contact the repository maintainer directly.
