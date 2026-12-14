"""Taxonomy and sequence filter specification validation for EFI params scripts.

Pure Python standard library so bin/ scripts do not require third-party packages.
"""

from __future__ import annotations

import json
import os
from typing import Iterable, Optional

from .exit_codes import (
    EFIInputDataError,
    EFINoInputError,
    ExitCode,
)

ALLOWED_TAXONOMY_FIELDS = frozenset(
    {
        "domain",
        "kingdom",
        "phylum",
        "class",
        "tax_order",
        "taxorder",
        "family",
        "genus",
        "species",
    }
)

KNOWN_FILTER_KEYS = frozenset(
    {
        "fragments",
        "fraction",
        "family",
        "min-seq-length",
        "max-seq-length",
        "predef-filter",
        "predef-file",
        "user-filter",
        "explicit-ids-file",
    }
)


def _default_predef_file() -> str:
    # lib/pyEFI/pyEFI/filter_validation.py -> repo root -> pipelines/shared/assets/predefined_taxonomy_filters.yml
    repo_root = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
    return os.path.join(
        repo_root, "pipelines", "shared", "assets", "predefined_taxonomy_filters.yml"
    )


def _validate_bool_field(value: object, field_name: str) -> None:
    if isinstance(value, bool):
        return
    if isinstance(value, str) and value.lower() in ("true", "false", "1", "0", ""):
        return
    raise EFIInputDataError(
        f"Invalid boolean value {value!r} for '{field_name}' in taxonomy filter specification.",
        code=ExitCode.EX_EFI_INVALID_FILTER_SPEC,
    )


def validate_taxonomy_filter_object(obj: object, source: str = "filter") -> None:
    """Validate a single taxonomy filter JSON object against allowed schema & columns."""
    if not isinstance(obj, dict):
        raise EFIInputDataError(
            f"Invalid taxonomy filter in '{source}': expected a JSON object.",
            code=ExitCode.EX_EFI_INVALID_FILTER_SPEC,
        )

    operator = obj.get("operator", "OR")
    if not isinstance(operator, str) or operator.upper() not in ("AND", "OR"):
        raise EFIInputDataError(
            f"Unsupported logical operator {operator!r} in '{source}' (expected 'AND' or 'OR').",
            code=ExitCode.EX_EFI_INVALID_FILTER_SPEC,
        )

    conditions = obj.get("conditions")
    if not isinstance(conditions, list) or len(conditions) == 0:
        raise EFIInputDataError(
            f"Taxonomy filter in '{source}' must contain a non-empty 'conditions' list.",
            code=ExitCode.EX_EFI_INVALID_FILTER_SPEC,
        )

    for idx, cond in enumerate(conditions):
        if not isinstance(cond, dict):
            raise EFIInputDataError(
                f"Taxonomy filter condition #{idx + 1} in '{source}' must be a JSON object.",
                code=ExitCode.EX_EFI_INVALID_FILTER_SPEC,
            )
        field = cond.get("field")
        if not isinstance(field, str) or field.lower() not in ALLOWED_TAXONOMY_FIELDS:
            allowed = ", ".join(sorted(ALLOWED_TAXONOMY_FIELDS))
            raise EFIInputDataError(
                f"Unsupported taxonomy filter column {field!r} in '{source}'. Allowed columns: {allowed}.",
                code=ExitCode.EX_EFI_INVALID_FILTER_SPEC,
            )
        if "value" not in cond or cond["value"] is None:
            raise EFIInputDataError(
                f"Taxonomy filter condition #{idx + 1} in '{source}' is missing required 'value'.",
                code=ExitCode.EX_EFI_INVALID_FILTER_SPEC,
            )
        if "negate" in cond and cond["negate"] is not None:
            _validate_bool_field(cond["negate"], "negate")
        if "exact" in cond and cond["exact"] is not None:
            _validate_bool_field(cond["exact"], "exact")


def load_predefined_filter_names(predef_file: Optional[str] = None) -> set[str]:
    path = predef_file or _default_predef_file()
    if not os.path.exists(path):
        raise EFINoInputError(f"Predefined taxonomy filter file '{path}' does not exist.")
    try:
        with open(path, "r", encoding="utf-8") as fh:
            data = json.load(fh)
    except json.JSONDecodeError as exc:
        raise EFIInputDataError(
            f"Invalid JSON in predefined taxonomy filter file '{path}': {exc}",
            code=ExitCode.EX_EFI_INVALID_FILTER_SPEC,
        ) from exc

    if not isinstance(data, list):
        raise EFIInputDataError(
            f"Predefined taxonomy filter file '{path}' must contain a JSON array.",
            code=ExitCode.EX_EFI_INVALID_FILTER_SPEC,
        )

    names: set[str] = set()
    for item in data:
        validate_taxonomy_filter_object(item, source=path)
        name = item.get("name")
        if isinstance(name, str) and name:
            names.add(name)
    return names


def validate_filter_specs(
    filter_list: Optional[Iterable[str]], default_predef_file: Optional[str] = None
) -> None:
    """Validate CLI ``--filter`` entries (predefined taxonomy names, user JSON files, keys).

    Raises EFIInputDataError(code=89) on invalid filter specifications, or EFINoInputError(code=66)
    if a referenced filter file does not exist.
    """
    if not filter_list:
        return

    parsed: dict[str, str] = {}
    for entry in filter_list:
        if "=" in entry:
            key, val = entry.split("=", 1)
        else:
            key, val = entry, ""
        key = key.strip()
        val = val.strip()

        if key not in KNOWN_FILTER_KEYS:
            raise EFIInputDataError(
                f"Unknown --filter option '{key}'. Supported filters: {', '.join(sorted(KNOWN_FILTER_KEYS))}.",
                code=ExitCode.EX_EFI_INVALID_FILTER_SPEC,
            )

        if key in ("fraction", "min-seq-length", "max-seq-length"):
            if not val.isdigit() or (key == "fraction" and int(val) < 1):
                raise EFIInputDataError(
                    f"Filter '{key}' requires a positive integer value, got '{val}'.",
                    code=ExitCode.EX_EFI_INVALID_FILTER_SPEC,
                )

        parsed[key] = val

    predef_file = parsed.get("predef-file")
    if predef_file and not os.path.exists(predef_file):
        raise EFINoInputError(f"Predefined taxonomy filter file '{predef_file}' does not exist.")

    if "predef-filter" in parsed:
        name = parsed["predef-filter"]
        if not name:
            raise EFIInputDataError(
                "Filter 'predef-filter' requires a non-empty filter name.",
                code=ExitCode.EX_EFI_INVALID_FILTER_SPEC,
            )
        valid_names = load_predefined_filter_names(predef_file or default_predef_file)
        if name not in valid_names:
            raise EFIInputDataError(
                f"Unknown predefined taxonomy filter '{name}'. Available filters: {', '.join(sorted(valid_names))}.",
                code=ExitCode.EX_EFI_INVALID_FILTER_SPEC,
            )

    if "user-filter" in parsed:
        user_path = parsed["user-filter"]
        if not user_path or not os.path.exists(user_path):
            raise EFINoInputError(
                f"User taxonomy filter file '{user_path}' does not exist."
            )
        try:
            with open(user_path, "r", encoding="utf-8") as fh:
                obj = json.load(fh)
        except json.JSONDecodeError as exc:
            raise EFIInputDataError(
                f"Invalid JSON in user taxonomy filter file '{user_path}': {exc}",
                code=ExitCode.EX_EFI_INVALID_FILTER_SPEC,
            ) from exc
        validate_taxonomy_filter_object(obj, source=user_path)

    if "explicit-ids-file" in parsed:
        explicit_path = parsed["explicit-ids-file"]
        if not explicit_path or not os.path.exists(explicit_path):
            raise EFINoInputError(
                f"Explicit IDs filter file '{explicit_path}' does not exist."
            )
