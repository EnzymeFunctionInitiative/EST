# functions for transcoding to Parquet

import os
import sys

import pyarrow.csv as csv
import pyarrow.parquet as pq
import pyarrow as pa

from Bio import SeqIO

from pyEFI.exit_codes import (
    EFICantCreatError,
    EFIDataError,
    EFIIOError,
    EFINoInputError,
)


def csv_to_parquet(filename: str, read_options: csv.ReadOptions, parse_options: csv.ParseOptions, convert_options: csv.ConvertOptions) -> str:
    """
    Convert a single CSV file to a Parquet file using the supplied options

    Parameters
    ----------
        filename
            The path to the CSV file
        read_options
            PyArrow Read Options
        parse_options
            Parse Options
        convert_options
            Convert Options

    Returns
    -------
        The name of the parquet file created
    """
    if not os.path.isfile(filename):
        raise EFINoInputError(f"Input CSV file '{filename}' does not exist")

    schema = pa.schema({k: convert_options.column_types[k] for k in convert_options.include_columns})
    output = f"{os.path.basename(filename)}.parquet"

    try:
        file_size = os.path.getsize(filename)
    except OSError as e:
        raise EFIIOError(f"Unable to stat input CSV file '{filename}': {e}") from e

    try:
        writer = pq.ParquetWriter(output, schema)
    except (OSError, pa.ArrowException) as e:
        raise EFICantCreatError(f"Unable to create Parquet output '{output}': {e}") from e

    try:
        if file_size == 0:
            print(f"Input file '{filename}' is empty (0 bytes); producing empty Parquet output", file=sys.stderr)
        else:
            data = csv.open_csv(
                filename,
                read_options=read_options,
                parse_options=parse_options,
                convert_options=convert_options,
            )
            for batch in data:
                writer.write_batch(batch)
    except pa.lib.ArrowInvalid as e:
        writer.close()
        try:
            if os.path.exists(output):
                os.remove(output)
        except OSError:
            pass
        raise EFIDataError(f"Invalid or corrupt CSV data in '{filename}': {e}") from e
    except (OSError, pa.ArrowException) as e:
        writer.close()
        try:
            if os.path.exists(output):
                os.remove(output)
        except OSError:
            pass
        raise EFIIOError(f"I/O error transcoding '{filename}' to '{output}': {e}") from e

    try:
        writer.close()
    except (OSError, pa.ArrowException) as e:
        raise EFICantCreatError(f"Unable to finalize Parquet output '{output}': {e}") from e

    return output


def fasta_to_parquet(fasta_file: str, output: str):
    """
    Converts the provided FASTA file into a 2-column parquet file with columns
    ``seqid`` and ``sequence_length``

    Parameters
    ----------
        fasta_file
            path to the FASTA file
        output
            name of the Parquet file to write results to

    Returns
    -------
        The filename of the new parquet files as ``fasta_file``.parquet
    """
    if not os.path.isfile(fasta_file):
        raise EFINoInputError(f"Input FASTA file '{fasta_file}' does not exist")

    ids, lengths = [], []
    try:
        for record in SeqIO.parse(fasta_file, "fasta"):
            ids.append(record.id)
            lengths.append(len(record.seq))
    except OSError as e:
        raise EFIIOError(f"Unable to read FASTA file '{fasta_file}': {e}") from e
    except ValueError as e:
        raise EFIDataError(f"Malformed FASTA file '{fasta_file}': {e}") from e

    ids = pa.array(ids)
    lengths = pa.array(lengths)
    tbl = pa.Table.from_arrays([ids, lengths], names=["seqid", "sequence_length"])
    try:
        pq.write_table(tbl, output)
    except (OSError, pa.ArrowException) as e:
        raise EFICantCreatError(f"Unable to write Parquet output '{output}': {e}") from e

