"""Unified exit codes, structured exceptions, and CLI wrapper for EFI Python scripts.

All application exit codes are strictly < 124 to avoid collisions with GNU timeout (124),
shell errors (126-127), POSIX/scheduler signals (128+N), and Perl raw die (255).
"""

from __future__ import annotations

import errno
import functools
import json
import os
import sys
import traceback
from enum import IntEnum
from typing import Any, Callable, Optional


class ExitCode(IntEnum):
    EX_OK = 0
    EX_GENERAL = 1
    EX_CLI_USAGE = 2

    # sysexits.h (64..78)
    EX_USAGE = 64
    EX_DATAERR = 65
    EX_NOINPUT = 66
    EX_UNAVAILABLE = 69
    EX_SOFTWARE = 70
    EX_OSERR = 71
    EX_CANTCREAT = 73
    EX_IOERR = 74
    EX_TEMPFAIL = 75
    EX_PROTOCOL = 76
    EX_NOPERM = 77
    EX_CONFIG = 78

    # EFI Domain User-Input Errors (80..89, strictly < 124)
    EX_EFI_FASTA_SINGLE_SEQ = 80
    EX_EFI_NUCLEOTIDE_SEQ = 81
    EX_EFI_TAXONOMY_EMPTY = 82
    EX_EFI_NO_GENOMIC_CONTEXT = 83
    EX_EFI_BLAST_NO_HITS = 84
    EX_EFI_MAX_EDGES_EXCEEDED = 85
    EX_EFI_EMPTY_SOURCE = 86
    EX_EFI_INVALID_SSN = 87
    EX_EFI_INVALID_QUERY_FORMAT = 88
    EX_EFI_INVALID_FILTER_SPEC = 89


# Module-level constant aliases mirroring EFI::ExitCodes
EX_OK = ExitCode.EX_OK
EX_GENERAL = ExitCode.EX_GENERAL
EX_CLI_USAGE = ExitCode.EX_CLI_USAGE
EX_USAGE = ExitCode.EX_USAGE
EX_DATAERR = ExitCode.EX_DATAERR
EX_NOINPUT = ExitCode.EX_NOINPUT
EX_UNAVAILABLE = ExitCode.EX_UNAVAILABLE
EX_SOFTWARE = ExitCode.EX_SOFTWARE
EX_OSERR = ExitCode.EX_OSERR
EX_CANTCREAT = ExitCode.EX_CANTCREAT
EX_IOERR = ExitCode.EX_IOERR
EX_TEMPFAIL = ExitCode.EX_TEMPFAIL
EX_PROTOCOL = ExitCode.EX_PROTOCOL
EX_NOPERM = ExitCode.EX_NOPERM
EX_CONFIG = ExitCode.EX_CONFIG
EX_EFI_FASTA_SINGLE_SEQ = ExitCode.EX_EFI_FASTA_SINGLE_SEQ
EX_EFI_NUCLEOTIDE_SEQ = ExitCode.EX_EFI_NUCLEOTIDE_SEQ
EX_EFI_TAXONOMY_EMPTY = ExitCode.EX_EFI_TAXONOMY_EMPTY
EX_EFI_NO_GENOMIC_CONTEXT = ExitCode.EX_EFI_NO_GENOMIC_CONTEXT
EX_EFI_BLAST_NO_HITS = ExitCode.EX_EFI_BLAST_NO_HITS
EX_EFI_MAX_EDGES_EXCEEDED = ExitCode.EX_EFI_MAX_EDGES_EXCEEDED
EX_EFI_EMPTY_SOURCE = ExitCode.EX_EFI_EMPTY_SOURCE
EX_EFI_INVALID_SSN = ExitCode.EX_EFI_INVALID_SSN
EX_EFI_INVALID_QUERY_FORMAT = ExitCode.EX_EFI_INVALID_QUERY_FORMAT
EX_EFI_INVALID_FILTER_SPEC = ExitCode.EX_EFI_INVALID_FILTER_SPEC

CODE_NAMES: dict[int, str] = {int(code): code.name for code in ExitCode}


def exit_code_name(code: int) -> str:
    return CODE_NAMES.get(int(code), "EX_GENERAL")


def normalize_exit_code(code: int) -> int:
    try:
        ival = int(code)
    except (TypeError, ValueError):
        return int(ExitCode.EX_GENERAL)
    if 0 <= ival < 124:
        return ival
    return int(ExitCode.EX_GENERAL)


def format_error(code: int, message: str) -> str:
    norm = normalize_exit_code(code)
    name = exit_code_name(norm)
    text = (message or "Unexpected error").strip()
    return f"[EFI_ERROR code={norm} name={name}] {text}"


def emit_error(code: int, message: str) -> None:
    print(format_error(code, message), file=sys.stderr)


class EFIError(Exception):
    """Structured exception carrying an EFI exit code and user-facing message."""

    default_code: ExitCode = ExitCode.EX_GENERAL

    def __init__(
        self,
        message: str,
        code: Optional[int] = None,
        user_message: Optional[str] = None,
        details: Optional[dict[str, Any]] = None,
    ) -> None:
        self.exit_code: int = normalize_exit_code(
            self.default_code if code is None else code
        )
        self.message: str = message
        self.user_message: str = user_message if user_message is not None else message
        self.details: dict[str, Any] = details if details is not None else {}
        super().__init__(self.message)

    @property
    def code(self) -> int:
        return self.exit_code

    def format_error(self) -> str:
        return format_error(self.exit_code, self.user_message)


class EFIUsageError(EFIError):
    default_code = ExitCode.EX_USAGE


class EFIDataError(EFIError):
    default_code = ExitCode.EX_DATAERR


class EFINoInputError(EFIError):
    default_code = ExitCode.EX_NOINPUT


class EFIUnavailableError(EFIError):
    default_code = ExitCode.EX_UNAVAILABLE


class EFISoftwareError(EFIError):
    default_code = ExitCode.EX_SOFTWARE


class EFIOSError(EFIError):
    default_code = ExitCode.EX_OSERR


class EFICantCreatError(EFIError):
    default_code = ExitCode.EX_CANTCREAT


class EFIIOError(EFIError):
    default_code = ExitCode.EX_IOERR


class EFITempFailError(EFIError):
    default_code = ExitCode.EX_TEMPFAIL


class EFIProtocolError(EFIError):
    default_code = ExitCode.EX_PROTOCOL


class EFINoPermError(EFIError):
    default_code = ExitCode.EX_NOPERM


class EFIConfigError(EFIError):
    default_code = ExitCode.EX_CONFIG


class EFIInputDataError(EFIError):
    """Domain-specific user input error (codes 80..89)."""

    default_code = ExitCode.EX_DATAERR


def classify_exception(exc: BaseException) -> tuple[int, str]:
    """Map an uncaught exception to an EFI exit code (< 124) and message."""
    if isinstance(exc, EFIError):
        return exc.exit_code, exc.user_message

    if isinstance(exc, FileNotFoundError):
        return int(ExitCode.EX_NOINPUT), str(exc)

    if isinstance(exc, PermissionError):
        return int(ExitCode.EX_NOPERM), str(exc)

    if isinstance(exc, json.JSONDecodeError):
        return int(ExitCode.EX_DATAERR), f"Invalid JSON: {exc}"

    # Dynamically classify DuckDB / PyArrow / Pandas exceptions without hard imports
    exc_module = type(exc).__module__ or ""
    exc_name = type(exc).__name__

    if exc_module.startswith("duckdb"):
        if exc_name == "OutOfMemoryException":
            return int(ExitCode.EX_TEMPFAIL), f"DuckDB out of memory: {exc}"
        if exc_name == "IOException":
            if "No such file" in str(exc) or "Cannot open file" in str(exc):
                return int(ExitCode.EX_NOINPUT), str(exc)
            return int(ExitCode.EX_IOERR), str(exc)
        if exc_name in ("BinderException", "CatalogException"):
            return int(ExitCode.EX_PROTOCOL), str(exc)
        if exc_name in ("InvalidInputException", "ConversionException", "ParserException"):
            return int(ExitCode.EX_DATAERR), str(exc)
        return int(ExitCode.EX_IOERR), str(exc)

    if exc_module.startswith("pyarrow"):
        if exc_name == "ArrowInvalid":
            return int(ExitCode.EX_DATAERR), str(exc)
        return int(ExitCode.EX_IOERR), str(exc)

    if exc_module.startswith("pandas"):
        if exc_name in ("EmptyDataError", "ParserError"):
            return int(ExitCode.EX_DATAERR), str(exc)

    if isinstance(exc, OSError):
        if exc.errno == errno.ENOENT:
            return int(ExitCode.EX_NOINPUT), str(exc)
        if exc.errno in (errno.EACCES, errno.EPERM):
            return int(ExitCode.EX_NOPERM), str(exc)
        return int(ExitCode.EX_IOERR), str(exc)

    return int(ExitCode.EX_GENERAL), str(exc) or exc_name


def run_cli(main_fn: Callable[..., Any]) -> Callable[..., None]:
    """Decorator wrapping a CLI entry point with standardized STDERR and exit codes (< 124)."""

    @functools.wraps(main_fn)
    def wrapper(*args: Any, **kwargs: Any) -> None:
        try:
            result = main_fn(*args, **kwargs)
        except SystemExit as exc:
            if exc.code is None or exc.code == 0:
                raise SystemExit(0) from None
            if isinstance(exc.code, int):
                raise SystemExit(normalize_exit_code(exc.code)) from None
            emit_error(ExitCode.EX_GENERAL, str(exc.code))
            raise SystemExit(int(ExitCode.EX_GENERAL)) from None
        except EFIError as exc:
            print(exc.format_error(), file=sys.stderr)
            if os.environ.get("EFI_DEBUG"):
                traceback.print_exc(file=sys.stderr)
            raise SystemExit(exc.exit_code) from None
        except Exception as exc:  # noqa: BLE001
            code, msg = classify_exception(exc)
            emit_error(code, msg)
            if os.environ.get("EFI_DEBUG"):
                traceback.print_exc(file=sys.stderr)
            raise SystemExit(code) from None

        if isinstance(result, int):
            raise SystemExit(normalize_exit_code(result))

    return wrapper
