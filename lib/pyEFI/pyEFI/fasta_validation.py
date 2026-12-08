"""FASTA pre-flight validation utilities for EFI pipelines.

Pure Python standard library (zero third-party dependencies) so submission-time
parameter scripts in bin/ can run without scientific/plotting packages installed.
"""

from __future__ import annotations

import re
from typing import List, Tuple

from .exit_codes import (
    EFIInputDataError,
    EFINoInputError,
    ExitCode,
)

# Extract UniProt accession from standard sp|ACC|NAME or tr|ACC|NAME headers when present
_UNIPROT_PIPE_RE = re.compile(r"^(?:sp|tr)\|([A-Za-z0-9_-]+)\|")


def _normalize_header_key(header: str, index: int) -> str:
    """Return a deduplication key matching EFI::Import::Source::FASTA behavior for UniProt IDs."""
    token = header.strip().split()[0] if header.strip() else ""
    if not token:
        return f"__anon_{index}"
    m = _UNIPROT_PIPE_RE.match(token)
    if m:
        return m.group(1).upper()
    return token


def parse_fasta_records(filepath: str) -> List[Tuple[str, str]]:
    """Parse FASTA records from *filepath*, stripping whitespace and gap characters ('-', '.').

    Returns a list of ``(header, cleaned_sequence)`` tuples for all records (including
    empty ones so callers can inspect both raw and non-empty counts).
    """
    records: List[Tuple[str, str]] = []
    cur_header: str | None = None
    cur_chunks: List[str] = []
    saw_header = False

    try:
        with open(filepath, "r", encoding="utf-8", errors="replace") as fh:
            for raw_line in fh:
                line = raw_line.strip()
                if not line:
                    continue
                if line.startswith(">"):
                    if cur_header is not None:
                        records.append((cur_header, "".join(cur_chunks)))
                    cur_header = line[1:].strip()
                    cur_chunks = []
                    saw_header = True
                else:
                    if not saw_header:
                        # Bare sequence without header (common in Option A BLAST queries)
                        cur_header = ""
                        saw_header = True
                    cleaned = re.sub(r"[\s\-\.]", "", line).upper()
                    if cleaned:
                        cur_chunks.append(cleaned)
    except FileNotFoundError as exc:
        raise EFINoInputError(f"FASTA input file '{filepath}' does not exist") from exc

    if cur_header is not None:
        records.append((cur_header, "".join(cur_chunks)))

    return records


def count_distinct_non_empty_sequences(filepath: str) -> int:
    """Count distinct non-empty sequences in a FASTA file.

    Ignores consecutive headers with empty sequences and collapses duplicate UniProt/ID headers
    that overwrite each other in EFI::Import::Source::FASTA.
    """
    records = parse_fasta_records(filepath)
    distinct: dict[str, str] = {}
    for idx, (header, seq) in enumerate(records):
        if not seq:
            continue
        key = _normalize_header_key(header, idx)
        distinct[key] = seq
    return len(distinct)


def validate_fasta_min_sequences(filepath: str, min_sequences: int = 2) -> int:
    """Validate that a FASTA file contains at least *min_sequences* distinct non-empty sequences.

    Raises EFIInputDataError with exit code 80 (EX_EFI_FASTA_SINGLE_SEQ) when fewer than 2
    sequences are provided for Option C FASTA, or 86 (EX_EFI_EMPTY_SOURCE) when 0 sequences
    are provided and min_sequences == 1.
    """
    count = count_distinct_non_empty_sequences(filepath)
    if count < min_sequences:
        if min_sequences >= 2:
            if count == 1:
                msg = (
                    "Your FASTA file contains only 1 non-empty distinct sequence. "
                    "Option C (FASTA) requires at least 2 protein sequences to build a Sequence Similarity Network. "
                    "To generate an SSN from a single sequence, please use Option A (Sequence BLAST)."
                )
            else:
                msg = (
                    f"Your FASTA file contains {count} non-empty distinct sequences. "
                    f"Option C (FASTA) requires at least {min_sequences} protein sequences to build a Sequence Similarity Network."
                )
            raise EFIInputDataError(msg, code=ExitCode.EX_EFI_FASTA_SINGLE_SEQ)
        raise EFIInputDataError(
            "Your FASTA file contains no non-empty sequences.",
            code=ExitCode.EX_EFI_EMPTY_SOURCE,
        )
    return count
