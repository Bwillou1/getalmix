"""Dynamic discovery and selection of getalmix skills."""

from __future__ import annotations

import importlib
import importlib.metadata
import pkgutil
import threading
from dataclasses import dataclass
from types import ModuleType
from typing import Iterable


class SkillNotFoundError(LookupError):
    """Raised when no skill can handle a URL or a name is unknown."""


@dataclass(frozen=True)
class Skill:
    name: str
    module: ModuleType
    description: str
    native: bool

    def matches(self, url: str, content: str = "") -> bool:
        matcher = getattr(self.module, "matches", None)
        return bool(matcher and matcher(url, content))


class SkillRegistry:
    """A small registry backed by modules in ``getalmix.skills``.

    A skill module exposes a ``SKILL`` mapping with ``name``, ``description``
    and ``native`` keys, plus ``matches(url, content)`` and ``assemble(...)``.
    Third-party modules can additionally be loaded through the
    ``getalmix.skills`` entry-point group, but only after explicit opt-in.
    """

    def __init__(self, *, auto_discover: bool = False, include_plugins: bool = False) -> None:
        self._skills: dict[str, Skill] = {}
        self._include_plugins = include_plugins
        if auto_discover:
            self.discover()

    def register_module(self, module: ModuleType | str) -> Skill:
        if isinstance(module, str):
            module = importlib.import_module(module)
        metadata = getattr(module, "SKILL", None)
        if not isinstance(metadata, dict) or not metadata.get("name"):
            raise ValueError(f"Module {module.__name__} does not expose valid SKILL metadata.")
        name = str(metadata["name"])
        if name in self._skills:
            raise ValueError(f"Skill {name!r} is already registered.")
        if not callable(getattr(module, "matches", None)):
            raise ValueError(f"Skill {name!r} must define matches().")
        if not callable(getattr(module, "assemble", None)):
            raise ValueError(f"Skill {name!r} must define assemble().")
        skill = Skill(
            name=name,
            module=module,
            description=str(metadata.get("description", "")),
            native=bool(metadata.get("native", True)),
        )
        self._skills[name] = skill
        return skill

    # A short alias is convenient for plugin authors and tests.
    register = register_module

    def discover(self, *, include_plugins: bool | None = None) -> list[Skill]:
        """Discover built-in modules, with entry-point plugins strictly opt-in."""

        from getalmix import skills as skills_package

        for info in sorted(pkgutil.iter_modules(skills_package.__path__), key=lambda item: item.name):
            if info.name.startswith("_"):
                continue
            module_name = f"{skills_package.__name__}.{info.name}"
            if info.name not in {skill.module.__name__.rsplit(".", 1)[-1] for skill in self._skills.values()}:
                self.register_module(module_name)

        if include_plugins is None:
            include_plugins = self._include_plugins
        if not include_plugins:
            return self.list()

        try:
            entry_points = importlib.metadata.entry_points()
            if hasattr(entry_points, "select"):
                plugins = entry_points.select(group="getalmix.skills")
            else:  # pragma: no cover - Python 3.10 compatibility
                plugins = entry_points.get("getalmix.skills", [])
        except Exception:
            plugins = ()
        for entry_point in plugins:
            if entry_point.name in self._skills:
                continue
            self.register_module(entry_point.load())
        return self.list()

    def discover_plugins(self) -> list[Skill]:
        """Explicitly load trusted third-party entry-point plugins."""

        return self.discover(include_plugins=True)

    def get(self, name: str) -> Skill:
        try:
            return self._skills[name]
        except KeyError as exc:
            raise SkillNotFoundError(f"Unknown skill: {name}.") from exc

    def detect(self, url: str, content: str = "") -> Skill:
        """Return the first matching skill, preferring native engines."""

        ordered = sorted(self._skills.values(), key=lambda skill: (not skill.native, skill.name))
        for skill in ordered:
            if skill.matches(url, content):
                return skill
        raise SkillNotFoundError(f"No skill recognizes this URL: {url}")

    def list(self) -> list[Skill]:
        return sorted(self._skills.values(), key=lambda skill: skill.name)

    def __iter__(self) -> Iterable[Skill]:
        return iter(self.list())


_registry: SkillRegistry | None = None
_registry_lock = threading.Lock()


def get_registry() -> SkillRegistry:
    """Return the process-wide registry, discovering skills lazily."""

    global _registry
    with _registry_lock:
        if _registry is None:
            _registry = SkillRegistry(auto_discover=True)
        return _registry
