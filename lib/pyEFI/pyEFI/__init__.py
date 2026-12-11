"""pyEFI package with lazy submodule loading so lightweight tools (e.g. exit_codes)
do not require optional scientific/plotting dependencies like matplotlib."""

import importlib

from . import exit_codes

__all__ = ["cli", "exit_codes", "plot", "sql_template_render", "statistics"]


def __getattr__(name: str):
    if name in ("cli", "plot", "sql_template_render", "statistics"):
        module = importlib.import_module(f".{name}", __name__)
        globals()[name] = module
        return module
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")
