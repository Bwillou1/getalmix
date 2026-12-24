# Contributing to getalmix

Thanks for helping improve getalmix. Keep the project local-first, modular and verifiable.

## Development workflow

1. Fork and clone the repository, then create a focused branch.
2. Install the development dependencies with `python -m pip install -e '.[dev]'`.
3. Add tests for new behavior and run `pytest`.
4. Sign every commit with the Developer Certificate of Origin:

   ```bash
   git commit -s
   ```

   The sign-off must use the name and email address of the person making the commit.

## Adding a skill

A skill is a module in `getalmix/skills/` with this contract:

```python
SKILL = {
    "name": "my_skill",
    "description": "What this skill does.",
    "native": True,
}

def matches(url: str, content: str = "") -> bool:
    ...

def assemble(url: str, **options):
    # Return {"output": path, "sources": [...], "tracks": [...]}
    ...
```

Native skills are preferred during detection. A skill must validate every URL it downloads, handle failures without leaving a partial final file, and return source and track metadata for the receipt. Third-party modules may be registered through the `getalmix.skills` entry-point group, but plugins are not loaded automatically: call `registry.discover_plugins()` explicitly and only install trusted plugins.

## Security rules

- Keep execution 100% local: no telemetry and no remote getalmix server.
- The web UI must remain bound to loopback.
- Pass subprocess arguments as lists and use `shell=False`.
- Validate URLs and playlist contents before downloading or executing anything.
- Never attempt to bypass encryption or access controls.
- Write final outputs atomically and generate a SHA-256 receipt.

## Ethics

Contribute only for content you have the right to access and reuse. Do not help bypass technical protection measures. See `ETHICS.md` for responsible-use, abuse-reporting, and takedown procedures, and `SECURITY.md` for private vulnerability reports.
