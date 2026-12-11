"""FASTA pre-flight validation utilities for EFI pipelines.

Pure Python standard library (zero third-party dependencies) so submission-time
parameter scripts in bin/ can run without scientific/plotting packages installed.
"""

from __future__ import annotations

import re
from typing import Iterator, List, Tuple

from .exit_codes import (
    EFIInputDataError,
    EFINoInputError,
    ExitCode,
)

# Extract UniProt accession from standard sp|ACC|NAME or tr|ACC|NAME headers when present
_UNIPROT_PIPE_RE = re.compile(r"^(?:sp|tr)\|([A-Za-z0-9_-]+)\|")
_INVALID_PROTEIN_RE = re.compile(r"[^ACDEFGHIKLMNPQRSTVWYBXZJUO*]")
_FAST_CLEAN_TRANS = str.maketrans("", "", " \t\r\n\v\f\x1c\x1d\x1e\x1f-.")
_STRIP_GAPS_RE = re.compile(r"[\s\-\.]+")
_NON_GAP_RE = re.compile(r"[^\s\-\.]")

NUCLEOTIDE_USER_MSG = (
    "Nucleotide (DNA/RNA) sequence data was detected in your submission. "
    "EFI-EST and EFI-GNT require amino acid (protein) sequences. "
    "Please translate your sequence(s) to protein before resubmitting."
)


def _clean_sequence_line(line: str) -> str:
    """Strip whitespace and gap characters ('-', '.') and uppercase a sequence string."""
    if line.isascii():
        return line.translate(_FAST_CLEAN_TRANS).upper()
    return _STRIP_GAPS_RE.sub("", line).upper()


def _normalize_header_key(header: str, index: int) -> str:
    """Return a deduplication key matching EFI::Import::Source::FASTA behavior for UniProt IDs."""
    token = header.strip().split()[0] if header.strip() else ""
    if not token:
        return f"__anon_{index}"
    m = _UNIPROT_PIPE_RE.match(token)
    if m:
        return m.group(1).upper()
    return token


def _iter_fasta_records(filepath: str) -> Iterator[Tuple[str, str]]:
    """Stream cleaned ``(header, sequence)`` records from *filepath* one at a time."""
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
                        yield (cur_header, "".join(cur_chunks))
                    cur_header = line[1:].strip()
                    cur_chunks = []
                    saw_header = True
                else:
                    if not saw_header:
                        # Bare sequence without header (common in Option A BLAST queries)
                        cur_header = ""
                        saw_header = True
                    cleaned = _clean_sequence_line(line)
                    if cleaned:
                        cur_chunks.append(cleaned)
    except FileNotFoundError as exc:
        raise EFINoInputError(f"FASTA input file '{filepath}' does not exist") from exc

    if cur_header is not None:
        yield (cur_header, "".join(cur_chunks))


def parse_fasta_records(filepath: str) -> List[Tuple[str, str]]:
    """Parse FASTA records from *filepath*, stripping whitespace and gap characters ('-', '.').

    Returns a list of ``(header, cleaned_sequence)`` tuples for all records (including
    empty ones so callers can inspect both raw and non-empty counts).
    """
    return list(_iter_fasta_records(filepath))


def count_distinct_non_empty_sequences(filepath: str, max_count: int | None = None) -> int:
    """Count distinct non-empty sequences in a FASTA file.

    Ignores consecutive headers with empty sequences and collapses duplicate UniProt/ID headers
    that overwrite each other in EFI::Import::Source::FASTA. When *max_count* is a positive
    integer, stops reading as soon as *max_count* distinct non-empty sequences are seen.
    """
    distinct: set[str] = set()
    cur_key: str | None = None
    saw_header = False
    idx = 0
    has_limit = max_count is not None and max_count > 0

    try:
        with open(filepath, "r", encoding="utf-8", errors="replace") as fh:
            for raw_line in fh:
                line = raw_line.strip()
                if not line:
                    continue
                if line.startswith(">"):
                    cur_key = _normalize_header_key(line[1:], idx)
                    idx += 1
                    saw_header = True
                else:
                    if not saw_header:
                        cur_key = _normalize_header_key("", idx)
                        idx += 1
                        saw_header = True
                    if _NON_GAP_RE.search(line):
                        assert cur_key is not None
                        distinct.add(cur_key)
                        if has_limit and len(distinct) >= max_count:
                            return len(distinct)
    except FileNotFoundError as exc:
        raise EFINoInputError(f"FASTA input file '{filepath}' does not exist") from exc

    return len(distinct)


def validate_fasta_min_sequences(filepath: str, min_sequences: int = 2) -> int:
    """Validate that a FASTA file contains at least *min_sequences* distinct non-empty sequences.

    Raises EFIInputDataError with exit code 80 (EX_EFI_FASTA_SINGLE_SEQ) when fewer than 2
    sequences are provided for Option C FASTA, or 86 (EX_EFI_EMPTY_SOURCE) when 0 sequences
    are provided and min_sequences == 1.
    """
    count = count_distinct_non_empty_sequences(filepath, max_count=min_sequences)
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


def _validate_cleaned_protein_sequence(seq: str, label: str = "") -> None:
    """Validate an already-uppercased, gap-stripped sequence string."""
    if not seq:
        return

    bad = _INVALID_PROTEIN_RE.search(seq)
    if bad:
        ctx = f" in sequence '{label}'" if label else ""
        raise EFIInputDataError(
            f"Invalid non-IUPAC amino acid character '{bad.group(0)}' detected{ctx}. "
            "EFI-EST and EFI-GNT require standard IUPAC amino acid (protein) sequences.",
            code=ExitCode.EX_EFI_NUCLEOTIDE_SEQ,
        )

    residues = seq.replace("*", "")
    length = len(residues)
    if length >= 12:
        nt_count = sum(residues.count(base) for base in "ACGTUN")
        ratio = nt_count / length
        distinct_bases = sum(1 for base in "ACGTU" if base in residues)
        threshold = 0.90 if length >= 20 else 0.95
        if ratio >= threshold and distinct_bases >= 3:
            raise EFIInputDataError(
                NUCLEOTIDE_USER_MSG,
                code=ExitCode.EX_EFI_NUCLEOTIDE_SEQ,
            )


def validate_protein_sequence(sequence: str, label: str = "") -> None:
    """Validate that a cleaned sequence contains valid IUPAC protein letters and is not DNA/RNA.

    Raises EFIInputDataError with exit code 81 (EX_EFI_NUCLEOTIDE_SEQ) on non-IUPAC characters
    or nucleotide-like base composition.
    """
    _validate_cleaned_protein_sequence(_clean_sequence_line(sequence), label=label)


def validate_protein_fasta(filepath: str, min_sequences: int = 2) -> int:
    """Validate a FASTA file for both protein alphabet/non-nucleotide content (81)
    and minimum distinct non-empty sequence count (80 or 86).
    """
    distinct: set[str] = set()
    for idx, (header, seq) in enumerate(_iter_fasta_records(filepath)):
        if not seq:
            continue
        _validate_cleaned_protein_sequence(seq, label=header or f"record #{idx + 1}")
        distinct.add(_normalize_header_key(header, idx))

    count = len(distinct)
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


def validate_blast_query_file(filepath: str) -> str:
    """Validate an Option A BLAST query file: must contain exactly 1 non-empty protein sequence.

    Raises exit code 88 (EX_EFI_INVALID_QUERY_FORMAT) if 0 or > 1 sequences are present,
    or exit code 81 (EX_EFI_NUCLEOTIDE_SEQ) if nucleotide/non-IUPAC characters are detected.
    """
    record_count = 0
    first_non_empty: Tuple[str, str] | None = None

    for header, seq in _iter_fasta_records(filepath):
        record_count += 1
        if record_count > 1:
            raise EFIInputDataError(
                "Option A (Sequence BLAST) requires a single query sequence, but multiple FASTA records were found. "
                "To submit multiple sequences, please use Option C (FASTA).",
                code=ExitCode.EX_EFI_INVALID_QUERY_FORMAT,
            )
        if seq:
            first_non_empty = (header, seq)

    if first_non_empty is None:
        raise EFIInputDataError(
            "BLAST query file is empty or contains no sequence data.",
            code=ExitCode.EX_EFI_INVALID_QUERY_FORMAT,
        )

    hdr, seq = first_non_empty
    _validate_cleaned_protein_sequence(seq, label=hdr or "BLAST query")
    return seq
