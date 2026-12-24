"""Allow ``python -m getalmix`` to behave like the installed command."""

from getalmix.cli import main


if __name__ == "__main__":
    raise SystemExit(main())
