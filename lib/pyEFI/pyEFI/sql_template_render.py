import argparse
from io import TextIOWrapper
import string

from typing import Any

from pyEFI.exit_codes import EFICantCreatError, EFIIOError, EFISoftwareError

def create_sql_template_render_parser(
        sql_template_file_default: str,
        desc: str,
        /,
        sql_output_file: str = "statements.sql",
        duckdb_mem_limit: str = "4GB",
        duckdb_n_threads: int = 1,
        duckdb_temp_dir: str = "./duckdb"
    ) -> argparse.ArgumentParser:
    """
    Returns an `<argparse.ArgumentParser>_` that parses the following
    options:

    * ``--sql-template``
    * ``--sql-output-file``
    * ``--duckdb-memory-limit``
    * ``--duckdb-n-threads``
    * ``--duckdb-temp-dir``

    These options are common to all DuckDB SQL templates. The intention is
    for arguments to be added to the return value of this function.

    Parameters
    ----------
        sql_template_file_default
            Path string to the template file to be used to generate duckdb
            commands.
        desc
            Description to be passed to the ``description`` parameter of
            the ``ArgumentParser`` constructor
        sql_output_file
            Path string to write the templated file to.

    Returns
    -------
        An :external+python:py:class:`argparse.ArgumentParser` object
    """
    parser = argparse.ArgumentParser(description=desc)
    parser.add_argument(
        "--sql-template",
        type=argparse.FileType(),
        default=sql_template_file_default,
        help="Path to the template sql file",
    )
    parser.add_argument(
        "--sql-output-file",
        type=argparse.FileType('w+'),
        default=sql_output_file,
        help="Location to write the reduce SQL commands to",
    )
    parser.add_argument(
        "--duckdb-memory-limit",
        type=str,
        default=duckdb_mem_limit,
        help="Soft limit on DuckDB memory usage"
    )
    parser.add_argument(
        "--duckdb-n-threads",
        type=int,
        default=duckdb_n_threads,
        help="Set the number of threads to be used by duckdb"
    )
    parser.add_argument(
        "--duckdb-temp-dir",
        type=str,
        default=duckdb_temp_dir,
        help="Location DuckDB should use for temporary files",
    )
    return parser

def render(sql_template_file: TextIOWrapper, mapping: dict[str, Any], sql_output_file: TextIOWrapper):
    """
    Render SQL file

    Parameters
    ----------
        sql_template_file
            The SQL template to use, will likely be
            ``create_sql_template_render_parser().parse_args().sql_template``

        mapping
            Replacements for every variable defined in the SQL template

        sql_output_file
            The location to write the SQL file. This will likely be
            ``create_sql_template_render_parser().parse_args().sql_output_file``
    """
    try:
        template_text = sql_template_file.read()
    except OSError as e:
        raise EFIIOError(f"Unable to read SQL template '{getattr(sql_template_file, 'name', '<stream>')}': {e}") from e

    template = string.Template(template_text)
    try:
        rendered = template.substitute(mapping)
    except (KeyError, ValueError) as e:
        raise EFISoftwareError(f"SQL template substitution failed: {e}") from e

    print(sql_output_file)
    print(f"Saving template to '{sql_output_file.name}'")
    try:
        sql_output_file.write(rendered)
    except OSError as e:
        raise EFICantCreatError(f"Unable to write SQL output '{getattr(sql_output_file, 'name', '<stream>')}': {e}") from e
