# Disclaimer and responsible use

getalmix is a neutral, local-first assembly tool for content that you own or have the right to access and reuse, including private or subscription content accessed with your own valid session. It is not a service for circumventing copyright, encryption, DRM, authentication, access controls, or source terms.

## Intended use

Use getalmix only for content that is:

- in the public domain, openly licensed, or otherwise available for reuse;
- owned by you; or
- covered by a valid permission or license from the relevant rights holder.

You must also comply with the terms of every source you use.

## Authenticated downloads and cookies

The optional `--cookies` / `--cookie-file` option and the local UI cookie-file field accept a Netscape cookie file that you explicitly provide. Use only your own valid session cookies and only for content, subscriptions, and downloads that you are authorized to access and reuse. getalmix does not automatically read browser profiles, extract cookies, or accept cookie values through public issue reports.

Cookie import makes an authenticated request; it does not decrypt media, bypass DRM or encryption, circumvent authentication, or grant permission to use another person's session. Encrypted HLS remains unsupported by the native downloader. You remain responsible for copyright, privacy, source terms, cookie security, and applicable law.

Cookie values are not included in JSON receipts or intentional logs. The cookie file remains on your machine; keep it private and delete it when it is no longer needed.

## User responsibility

You are solely responsible for:

- verifying your rights to access, assemble, store, and redistribute content;
- complying with copyright, privacy, contract, platform, and applicable local laws;
- obtaining any required permission from rights holders or platforms; and
- evaluating the risks of your own use of the tool.

The author and contributors are not responsible for damages or liability arising from misuse, unlawful content, or violation of third-party rights, to the extent permitted by applicable law.

## Prohibited use

Do not use getalmix to:

- bypass DRM, encryption, authentication, access controls, or technical protection measures;
- use stolen, shared, or otherwise unauthorized session cookies;
- violate a source's terms of service or a rights holder's rights;
- distribute content without authorization; or
- conceal the origin or responsibility for unlawful activity.

## Technical safeguards and their limits

The guards in `guard.py` use neutral technical checks, including HLS encryption methods, structured DRM manifest signatures, and explicit authentication-bypass directives. They do not use a domain or URL blacklist. Supplying valid user cookies does not disable these guards or make encrypted content supported.

These checks are best-effort and may not detect every protected format. Because getalmix is open source, users can modify or delete `guard.py` or other code. No technical guard is tamper-proof, and no guard can determine whether a use is lawful.

The CLI and UI consent records are local convenience and policy aids, not security boundaries. A user can edit or delete them, which only changes when confirmation is requested again. External tools also have their own capabilities; getalmix does not provide bypass functionality, but users remain responsible for how those tools are used.

## Disclaimer of warranty

getalmix is provided **as is**, without warranties of any kind, express or implied, including warranties of merchantability, fitness for a particular purpose, non-infringement, or legal protection. To the extent permitted by law, the author and contributors disclaim liability for damages arising from use or misuse of the software.

This document is project policy and general information, not legal advice or a guarantee of immunity from legal claims. The AGPL-3.0 license remains applicable.
