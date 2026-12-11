# EFI-EST / EFI-GNT Phase 1 Architectural Audit: Exit Codes, Failure Modes, Nextflow Interop & Documentation

**Audit Scope (Strictly Read-Only):** Full cross-file code trace across active Perl libraries (`lib/` — 98 `.pm`), Perl CLI wrappers (`pipelines/`, `util/`, `scripts/`, `database_tools/` — 61 `.pl`, excluding `database_tools/mirror/`), Python libraries & CLI scripts (`bin/`, `lib/pyEFI/pyEFI/`, `pipelines/` — 53 `.py`), Nextflow workflows (`pipelines/**/*.nf` — 28 `.nf`), Nextflow configs (`conf/*.config` — 7 `.config`), and onboarding/POD documentation (`docs/`, `README.md`, `BUILD.md`, `scripts/podcheck`, `scripts/pod2rst.sh`).

---

## Executive Summary of Key Architectural Findings

1. **Unpredictable Exit Codes & Signal-Range Collisions:**
   - **0 / 98** Perl `.pm` libraries use `Carp` (`croak`/`confess`), `Try::Tiny`, or structured exceptions. Almost every failure uses raw `die`, which in Perl exits with `$!` (arbitrary OS `errno` such as `2` ENOENT, `13` EACCES, `28` ENOSPC) if non-zero, else `$? >> 8`, else **`255`** (colliding with shell/Slurm high exit status codes).
   - `pipelines/gnd/convert_metadata_to_id_list.pl:56` calls `exit(-1)` (wraps to **`255`**) without even printing its `$help` string.
   - `pipelines/shared/import/get_sequence_ids.pl:37,48,69` logs errors via `EFI::Import::Logger` — which writes to **`STDOUT`** (`lib/EFI/Import/Logger.pm:19`), not `STDERR` — and then calls `die "\n"`, leaving `STDERR` empty and exiting **`255`**.
   - Every Perl script using `EFI::Options` prints CLI usage errors to **`STDOUT`** and exits `1` (generic), while Python `argparse` prints to `STDERR` and exits `2` (`EX_USAGE` mismatch across languages). Moreover, `EFI::Options::processOptions()` (`lib/EFI/Options.pm:135`) **ignores the boolean return value of `GetOptions()`**, allowing unrecognized flags and malformed typed values to pass silently.
2. **Library/CLI Boundary Violations & Silent Failures:**
   - Two library modules directly terminate the process: `lib/EFI/SSN/Util/Creator.pm:44` (`exit(not $optParser->wantHelp())`) and `lib/pyEFI/pyEFI/cli.py:24,35` (`exit(1)`).
   - `lib/EFI/Database.pm:175–195` wraps `DBI->connect(...)` in `eval {}` **without `RaiseError => 1`**. Because DBI defaults to `RaiseError => 0`, failed connections return `undef` without populating `$@`, causing a downstream crash (`Can't call method "do" on an undefined value` at L184) instead of setting `$self->{error}`.
   - `lib/EFI/Import/SequenceDB.pm:45` executes `fastacmd` via `system(@parms)` and **never checks `$?`**, checking only `if (not -e $tempFasta)`. `pipelines/shared/perl/unzip_xgmml_file.pl:33–36` similarly checks only non-empty `STDERR` instead of `$?`, and its `isZip()` magic-number regex (`L90`: `m/^[PK\003\004]/`) uses a character class matching any file starting with `'P'` or `'K'`.
   - `lib/pyEFI/pyEFI/transcode.py:43–45` silently swallows `pyarrow.lib.ArrowInvalid` and emits an empty Parquet file with exit `0`; `pipelines/shared/python/merge_stats.py:49–50` swallows `json.JSONDecodeError`; `pipelines/convergenceratio/statistics/merge_conv_ratios.py:53–65` swallows all `Exception`s and emits `"None"` rows.
   - `pipelines/shared/python/compute_clusters.py:25–41` sets `fail = True` on missing `--edgelist` / `--index-seqid-map` but **never checks `if fail: exit(1)`**.
3. **All Four User-Input Failure Modes Fail Too Late or Silently Exit `0`:**
   - **Mode 1 (Single sequence in Option C FASTA):** `validate_fasta_file` (`sequence.nf:237`) uses naive `grep -c ">"`, which is bypassed by consecutive headers or duplicate UniProt IDs (and `EFI::Import::Source::FASTA::parseFasta` L196–208 fails to decrement `$seqCount` after deleting empty sequences). When 1 sequence slips into `ALL_BY_ALL`, self-alignments are dropped, `conv_ratio.py` catches `ZeroDivisionError` -> `0`, plots render `"No Data Available"`, and **EST exits `0` silently**.
   - **Mode 2 (Nucleotide sequences in Option A BLAST or Option C FASTA):** `A/C/G/T/N/U` are all valid IUPAC amino acid codes; zero alphabet validation exists anywhere. Option A runs an expensive full `blastp` search against 20–70 GB databases before failing late (or silently exiting `0` on spurious low-complexity hits). Option C runs full protein all-by-all BLAST on DNA and **exits `0` silently** with scientifically invalid SSNs.
   - **Mode 3 (Overly restrictive taxonomy filter -> 0 or `< 2` sequences):** `filter_ids.pl` performs **zero post-filter count validation**. For EST Option A (BLAST), `INPUT_SEQ_ID` (`ZZINPUTSEQ`) is exempt from taxonomy filtering (`Taxonomy.pm:49`), so 0 surviving BLAST hits still produces a 1-sequence FASTA that runs all-by-all BLAST and **exits `0` silently**. For `taxonomy.nf`, header-only `accession_table.tab` passes `-s`, producing empty histograms and crashing Nextflow with `Missing output file(s)` in `visualize_length_histograms`.
   - **Mode 4 (GNT input SSN with no linear genomic context / eukaryotic sequences):** 100% of `COLOR_AND_RETRIEVE` (cluster computation, ID lists, FASTA retrieval, annotations, zipping) runs to completion before ENA is ever queried. When 0 sequences match ENA, `EFI::GNT::GND::save()` (`GND.pm:78`) returns `0`, causing `create_gnns.pl:115` to die with exit `255` and the misleading I/O message `"Unable to save GND to 'gnd.sqlite'"`. Worse, if even 1 sequence exists in ENA without neighbors (or only singletons match ENA), **GNT exits `0` silently** with empty 0-node/0-edge GNN XGMML files.
4. **Nextflow Resilience & Shell Pipe Hazards:**
   - **0 / 7** `conf/*.config` files set `errorStrategy`, `maxRetries`, or `process.shell = ['/bin/bash', '-euo', 'pipefail']`. Only **2 / 60+** processes in the entire repository (`muscle3_align` and `run_clustal_omega` in `pipelines/clusteranalysis/subworkflows/msa.nf`) define `errorStrategy`.
   - **4** active bash pipes (`blast.nf:245`, `sequence.nf:180`, `sequence.nf:235`, `gnd.nf:81`) run without `pipefail`, silently masking upstream failures in `seqkit sort`, `awk`, and `cat`.
   - **Config bugs:** `conf/kbase.config` omits default `memory` (triggering `IllegalArgumentException` in `memoryBudget()`), `conf/pbstorque.config` assigns `clusterOptions` twice per label (silently overwriting `nodes=1:ppn=1`), and `conf/docker.config:21` declares `params.shortbred_src_dir` inside `process {}` scope.
5. **Documentation & POD Coverage Gaps:**
   - **80 / 141** active `.pm`/`.pl` files in `lib/`, `pipelines/`, `util/`, `scripts/` (plus **18 / 18** in `database_tools/`) have **zero POD**.
   - **0 / 159** Perl files document `DIAGNOSTICS` or `EXIT STATUS`.
   - All 5 core import scripts (`get_sequence_ids.pl`, `filter_ids.pl`, `get_sequences.pl`, `get_sunburst_data.pl`, `import_fasta.pl`) plus `color_gnt_xgmml.pl`, `create_gnns.pl`, `color_ssn.pl`, and multiple `.pm` modules (`EFI::GNT::GND`, `EFI::Database::Schema`, `EFI::GNT::GNN::Hubs`, `EFI::SSN::AttributeWriter::Handler::ColorNode`) have **stale or broken POD** contradicting live code.
   - `docs/getting_started.rst` contains a broken `mv` command (L66), omits required `$EFI_DATA_DIR` (breaking Docker/Singularity), omits 7+ required bioinformatics binaries present in `Dockerfile`, and `docs/source/guides/databases.rst` / `testing.rst` contain broken CLI commands (`--fasta-db` omitted, `--efi-config` wrong flag, nonexistent `01_est_sequence_blast.sh`).
   - `lib/EST/*.pm` (11 files) is **100% legacy dead code** with zero references from any active pipeline.

---

## 1. Standardized Exit-Code Taxonomy & Nextflow `errorStrategy` Rules

### 1.1 Unified Cross-Language Exit-Code Standard (Perl + Python + Nextflow)

All application exit codes MUST remain strictly **`< 124`** to avoid collisions with GNU `timeout` (`124`), shell invocation errors (`126`–`127`), POSIX/Slurm/PBS signal terminations (`128 + signum`, e.g., `137`, `139`, `140`, `143`), and Perl's raw `die`/`exit(-1)` fallback (`255`).

| Exit Code | Constant Name (`EFI::ExitCodes` / `pyEFI.exit_codes`) | Standard Origin | Failure Category | Nextflow Action | Meaning & Intended Usage |
|---:|---|---|---|---|---|
| **0** | `EX_OK` | POSIX | Success | Continue | Normal successful completion. |
| **1** | `EX_GENERAL` | POSIX | General Runtime Error | Terminate (fail-fast) | Uncategorized runtime failure where a more specific code does not apply. |
| **2** | `EX_CLI_USAGE` | POSIX / Python `argparse` | CLI Usage Error | Terminate (fail-fast) | Invalid CLI syntax, unknown flag, missing required CLI flag, or invalid argument type (native Python `argparse` code; align Perl `EFI::Options` to `64` or `2`—see note below). |
| **64** | `EX_USAGE` | `sysexits.h` | CLI Usage Error | Terminate (fail-fast) | Command-line invocation error: missing required option, invalid option combination, out-of-range numeric parameter (e.g., `--nb-size 0`, `--cooc-threshold 1.5`). |
| **65** | `EX_DATAERR` | `sysexits.h` | Input Data Format Error | Terminate (fail-fast) | Syntactically corrupt or structurally invalid input file (malformed JSON/TSV/Parquet/HMM/CD-HIT/XGMML, missing required table columns, invalid zip archive). |
| **66** | `EX_NOINPUT` | `sysexits.h` | Missing Input File | Terminate (fail-fast) | Required input file or directory does not exist, is not a regular file, or cannot be opened for reading (`ENOENT` on user/stage input). |
| **69** | `EX_UNAVAILABLE` | `sysexits.h` | External Service / Binary Unavailable | Terminate (or retry if transient DB) | Required external executable missing (`fastacmd`, `blastall`, `formatdb`, `duckdb`, `unzip`, `seqkit`, `cd-hit`, `convert`) or required reference DB unavailable. |
| **70** | `EX_SOFTWARE` | `sysexits.h` | Internal Software Error | Terminate (fail-fast) | Internal bug, invariant violation, missing required constructor argument in `.pm` module, invalid internal state/enum, `NameError`/`TypeError` bug. |
| **71** | `EX_OSERR` | `sysexits.h` | OS / System Resource Error | Retry (up to `maxRetries`) | OS-level failure: `fork`/`pipe` error, temporary directory creation failure, unexpected subprocess signal/crash. |
| **73** | `EX_CANTCREAT` | `sysexits.h` | Output Creation Error | Terminate (fail-fast) | Cannot create or open output file/directory (`open >`, `mkdir`, `make_path`, `savefig`, `ParquetWriter`). |
| **74** | `EX_IOERR` | `sysexits.h` | Mid-Stream I/O Error | Retry (up to `maxRetries`) | Read/write failure during active I/O (truncated stream, NFS glitch, SQLite/Parquet/DuckDB disk write error, `close()` failure on pipe). |
| **75** | `EX_TEMPFAIL` | `sysexits.h` | Transient / Retryable Failure | **Retry** (`maxRetries = 3`) | Transient cluster/network/DB failure: MySQL/MariaDB connection timeout or server gone away, SQLite `SQLITE_BUSY` lock contention, DuckDB transient spill/OOM, HTTP 5xx/network timeout in `download_file.py`. |
| **76** | `EX_PROTOCOL` | `sysexits.h` | Schema / Protocol Mismatch | Terminate (fail-fast) | Database schema mismatch, missing expected SQL table/column, Parquet column schema mismatch, incompatible upstream file version. |
| **77** | `EX_NOPERM` | `sysexits.h` | Permission Denied | Terminate (fail-fast) | Insufficient filesystem or database permissions (`EACCES`, MySQL `Access denied`). |
| **78** | `EX_CONFIG` | `sysexits.h` | Configuration Error | Terminate (fail-fast) | Missing or invalid `efi.config`, invalid DBI driver/host/db name, missing required environment variable (`$EFI_DATA_DIR`, `$EFI_DB_DIR`), invalid Nextflow profile/param (`import_mode`, `sequence_version`, `shortbred_src_dir`). |
| **80** | **`EX_EFI_FASTA_SINGLE_SEQ`** | **EFI Domain** | **User Input Error (Fail-Fast)** | **Terminate (no retry)** | **Failure Mode 1:** Option C (FASTA) submission contains `< 2` distinct non-empty sequences (e.g., single sequence submitted to Option C instead of Option A Sequence BLAST, without `--families`). |
| **81** | **`EX_EFI_NUCLEOTIDE_SEQ`** | **EFI Domain** | **User Input Error (Fail-Fast)** | **Terminate (no retry)** | **Failure Mode 2:** Nucleotide (DNA/RNA) sequence detected in Option A (Sequence BLAST) or protein-expected Option C (FASTA) input, or invalid non-IUPAC protein characters. |
| **82** | **`EX_EFI_TAXONOMY_EMPTY`** | **EFI Domain** | **User Input Error (Fail-Fast)** | **Terminate (no retry)** | **Failure Mode 3:** Overly restrictive taxonomy (or combined fragment/length/family) filter left `0` sequences (or `< 2` sequences for EST all-by-all BLAST). |
| **83** | **`EX_EFI_NO_GENOMIC_CONTEXT`** | **EFI Domain** | **User Input Error (Fail-Fast)** | **Terminate (no retry)** | **Failure Mode 4:** GNT/GND input SSN or sequence list contains no sequences with linear genomic context in the ENA database (e.g., eukaryotic-only SSN) or zero clusters with queryable ENA neighbors. |
| **84** | `EX_EFI_BLAST_NO_HITS` | EFI Domain | User Input Error (Fail-Fast) | Terminate (no retry) | Option A (Sequence BLAST) protein query returned `0` database matches at the configured e-value threshold. |
| **85** | `EX_EFI_MAX_EDGES_EXCEEDED` | EFI Domain | User Input Error (Fail-Fast) | Terminate (no retry) | Thresholded all-by-all BLAST edge count exceeds `--max-edges` in `create_ssn.pl` (user must raise alignment score threshold). |
| **86** | `EX_EFI_EMPTY_SOURCE` | EFI Domain | User Input Error (Fail-Fast) | Terminate (no retry) | Primary input source (Family IDs, Accession list, or FASTA) yielded `0` valid/matched sequences (or only `1` for EST) before filtering. |
| **87** | `EX_EFI_INVALID_SSN` | EFI Domain | User Input Error (Fail-Fast) | Terminate (no retry) | Input SSN `.xgmml`/`.zip` is empty, corrupt XML, has `0` nodes, or has `0` multi-node clusters (all singletons) in a cluster-requiring pipeline (GNT, Cluster Analysis). |
| **88** | `EX_EFI_INVALID_QUERY_FORMAT` | EFI Domain | User Input Error (Fail-Fast) | Terminate (no retry) | Option A BLAST query file is empty, contains multiple sequences (`> 1` FASTA records), or has invalid sequence formatting. |
| **89** | `EX_EFI_INVALID_FILTER_SPEC` | EFI Domain | User Input Error (Fail-Fast) | Terminate (no retry) | Unknown predefined taxonomy filter name, malformed user taxonomy JSON filter, or unsupported taxonomy column/operator. |

#### Reserved Shell / Scheduler Boundary Codes (`>= 124` — NEVER Emit From EFI Scripts)

| Exit Code | Meaning | Nextflow Strategy |
|---:|---|---|
| `124` | GNU `timeout` expired | Retry with increased `time` |
| `126` / `127` | Command not executable / Command not found | Terminate (environment/container broken) |
| `137` | `128 + 9` (`SIGKILL` — Slurm/cgroups/Docker OOM killer) | **Retry** with escalated `memory` |
| `139` | `128 + 11` (`SIGSEGV` — native binary crash, e.g., `muscle3`) | Process-specific (`ignore` only on optional MSA sub-tasks; otherwise terminate) |
| `140` | `128 + 12` (Slurm/SGE/PBS walltime limit exceeded) | **Retry** with escalated `time` |
| `143` | `128 + 15` (`SIGTERM` — Slurm preemption / node drain / walltime grace) | **Retry** (cluster preemption / transient) |
| `255` | Perl raw `die` (`$!==0`), `exit(-1)`, or SSH failure | **Eliminate** from all EFI scripts via structured exit wrappers |

> **Perl/Python CLI Usage Parity Note:** Python's `argparse.ArgumentParser.parse_args()` exits `2` on usage errors, whereas `sysexits.h` uses `64` (`EX_USAGE`). Both `2` and `64` are explicitly listed in the Nextflow fail-fast set below; `EFI::Options` should standardize on `64` (`EX_USAGE`) while custom Python CLI argument validators (`check_args()`) should standardize on `64` (or `parser.error()` -> `2`), ensuring zero ambiguity.

---

### 1.2 Standardized Nextflow `errorStrategy` & `maxRetries` Configuration

Create a shared configuration file (e.g., `conf/error_handling.config`) included by **all** platform profiles (`conf/slurm.config`, `conf/pbspro.config`, `conf/pbstorque.config`, `conf/docker.config`, `conf/singularity.config`, `conf/kbase.config`) alongside `conf/default_params.config`:

```groovy
// conf/error_handling.config
// Shared fail-fast vs. transient-retry policy for all EFI Nextflow pipelines.

process {
    // CRITICAL: Enable pipefail globally so bash pipes (seqkit | seqkit, awk | sort, cat | seqkit)
    // never silently swallow non-zero exit statuses from upstream commands.
    shell = ['/bin/bash', '-euo', 'pipefail']

    // Exit-code sets aligned strictly with EFI::ExitCodes / pyEFI.exit_codes (< 124)
    // Fail-fast user/data/usage/config errors: NEVER retry
    //   2     : Python argparse CLI usage error
    //   64-66 : EX_USAGE, EX_DATAERR, EX_NOINPUT
    //   70,73 : EX_SOFTWARE, EX_CANTCREAT
    //   76-78 : EX_PROTOCOL, EX_NOPERM, EX_CONFIG
    //   80-89 : EFI domain-specific user-input errors (80=single FASTA, 81=nucleotide,
    //           82=empty taxonomy filter, 83=no ENA genomic context, 84-89=adjacent domain errors)
    // Retryable transient/cluster/I/O errors:
    //   71,74,75          : EX_OSERR, EX_IOERR, EX_TEMPFAIL (DB timeout/lock, NFS glitch)
    //   124,137,140,143   : timeout, OOM (SIGKILL), walltime exceeded, SIGTERM preemption
    maxRetries = 3
    maxErrors  = '-1'

    errorStrategy = {
        def failFastCodes = [2, 64, 65, 66, 69, 70, 73, 76, 77, 78] + (80..89)
        def retryableCodes = [71, 74, 75, 124, 137, 140, 143]

        if (task.exitStatus in failFastCodes) {
            return 'terminate'
        }
        if (task.exitStatus in retryableCodes) {
            return task.attempt <= 3 ? 'retry' : 'terminate'
        }
        // Unknown/uncategorized runtime error (e.g., 1, 127, 255): do not blindly retry
        return 'terminate'
    }

    // Dynamic resource escalation on OOM (137) / walltime (140, 124) retries
    memory = {
        def base = 5.GB
        task.attempt > 1 ? base * Math.pow(2, task.attempt - 1) : base
    }
    time = {
        def base = 4.h
        task.attempt > 1 ? base * task.attempt : base
    }
}
```

#### Process-Specific Overrides & Config Fixes Required in Phase 2

1. **`pipelines/clusteranalysis/subworkflows/msa.nf`:**
   - `muscle3_align` (`L34–37`): Retain optional per-cluster `ignore` ONLY for `137`/`139`/`140` *after* retry budget is exhausted (e.g., `task.exitStatus in [137, 140] && task.attempt <= 2 ? 'retry' : (task.exitStatus in [137, 139, 140] ? 'ignore' : 'terminate')`), and fix `L45` (`maxHours = Math.max(1, (task.time?.toHours() ?: 4) - 2)` so `-maxhours` is never `<= 0`).
   - `muscle5_align` (`L2–22`): Currently has **no** `errorStrategy`; align with `muscle3_align` and guard `grep -c "^>"` against empty input.
   - `run_clustal_omega` (`L143`): Restrict blanket `errorStrategy 'ignore'` so fail-fast usage/config errors (`64`, `78`, `127`) still terminate rather than silently ignoring broken installations.
2. **`conf/kbase.config`:** Add explicit default `cpus = 1` and `memory = 8.GB` inside `process {}` so `memoryBudget(task.memory)` (`pipelines/shared/nextflow/util.nf:10–15`) stops throwing `IllegalArgumentException` on null `task.memory`.
3. **`conf/pbstorque.config`:** Fix all 10 `withLabel` blocks (`L60–61`, `L69–70`, `L78–79`, `L87–88`, `L97–98`, `L107–108`, `L117–118`, `L124–125`, `L134–135`, `L143–144`) where duplicate `clusterOptions = ...` lines overwrite `nodes=1:ppn=1` with `walltime=24:00:00` (combine into single `clusterOptions = "-l nodes=1:ppn=1,walltime=24:00:00"`).
4. **`conf/docker.config` & `conf/singularity.config`:** Move `params.shortbred_src_dir = "/opt/shortbred/source"` out of `process {}` scope (`docker.config:21`) to top-level `params {}` scope in **both** `docker.config` and `singularity.config`.
5. **Structured `efi-web` Error Reporting (`pipelines/shared/nextflow/util.nf:247–287`):**
   - `writeRunCompletion()` already persists `workflow.exitStatus`, `workflow.errorMessage`, and `workflow.errorReport` to JSON (`util.nf:279–281`).
   - Enhance `writeRunCompletion()` (and `workflow.onError`) to also record the failing task's exact `task_exit_status` (since Nextflow's `workflow.exitStatus` reflects the failing task's exit code on termination), map `80–89` / `64–78` to a machine-readable `error_code_name` and `user_message` extracted from the standardized `[EFI_ERROR code=80]` stderr line, and write `error_summary.json` into `params.final_output_dir` so `efi-web` can immediately render a user-actionable UI banner without scraping raw Slurm/Nextflow logs.

---

## 2. Architectural Recommendations

### 2.1 Library-Level Exceptions (`.pm` / `pyEFI`) vs. CLI Entry-Point Exits (`.pl` / `.py`)

| Layer | Allowed Behavior | Prohibited Behavior |
|---|---|---|
| **Perl Libraries (`lib/EFI/**/*.pm`)** | Throw typed `EFI::Exception` objects (carrying `code`, `message`, `user_message`, `details`) or `Carp::croak` for programmer contract violations; propagate `DBI` errors with `RaiseError => 1, PrintError => 0`; check `$?` on every `system()`/`open "-|"`/`close()`. | **NEVER** call `exit()` (remove from `EFI::SSN::Util::Creator.pm:44`); **NEVER** print diagnostics directly to `STDOUT` or `STDERR` (`SequenceDB.pm:49`, `Logger.pm:19`); **NEVER** return ambiguous magic sentinels (`0` or `-1` conflating I/O failure with 0-result queries as in `GND.pm:48,78` and `SequenceDB.pm:50`). |
| **Perl CLI Entry Points (`pipelines/**/*.pl`, `util/*.pl`)** | Wrap main execution in a single top-level `eval {}` (or `Try::Tiny` / `EFI::CLI::run_main`) boundary; format caught `EFI::Exception` to `STDERR` with machine-parseable prefix `[EFI_ERROR code=<N> name=<CONST>] <user_message>`; map raw `die`/DBI/OS errors to `EX_TEMPFAIL`/`EX_IOERR`/`EX_SOFTWARE` (`< 124`); exit cleanly with `exit($code)`. | **NEVER** let raw `die` escape to the shell (causes `$!` or `255`); **NEVER** call `exit(-1)`; **NEVER** print errors or `--help` error banners to `STDOUT`; **NEVER** rely on unchecked `open()`, `close()`, `system()`, or backticks. |
| **Python Libraries (`lib/pyEFI/pyEFI/*.py`, `bin/shared_args.py`, `pipelines/shared/python/network.py`)** | Raise typed subclasses of `pyEFI.exit_codes.EFIError` (e.g., `EFIInputDataError(code=81)`, `EFIConfigError(code=78)`) or standard Python exceptions (`FileNotFoundError`, `ValueError`); never swallow `ArrowInvalid` or `JSONDecodeError` silently unless explicitly validating 0-byte files (`os.path.getsize(path) == 0`). | **NEVER** call `exit(1)` or `sys.exit()` inside a library (`lib/pyEFI/pyEFI/cli.py:24,35`); **NEVER** swallow exceptions to stdout and return `None`/empty output. |
| **Python CLI Entry Points (`bin/*.py`, `pipelines/**/*.py`)** | Use `argparse` (exit `2`) or explicit `sys.exit(EX_USAGE)` (`64`) with errors printed strictly to `sys.stderr`; wrap `main()` in a single `try/except EFIError` + `OSError`/`duckdb.OutOfMemoryException`/`Exception` handler mapping to `0–89` (`< 124`). | **NEVER** call built-in `exit(1)` (comes from `site.py`, unreliable with `-S`); **NEVER** print validation errors to `stdout`; **NEVER** silently `return` (exit `0`) when declared Nextflow output files were not created (`plot_length_data.py:61`, `export_length_histogram_json.py:74`). |

---

### 2.2 Proposed Helper Modules (`EFI::ExitCodes`, `EFI::Exception`, `pyEFI.exit_codes`)

#### A. `lib/EFI/ExitCodes.pm` (Perl Constants — Zero Non-Core Dependencies)
```perl
package EFI::ExitCodes;
use strict;
use warnings;
use Exporter qw(import);

use constant {
    EX_OK                       => 0,
    EX_GENERAL                  => 1,
    EX_CLI_USAGE                => 2,
    # sysexits.h (64..78)
    EX_USAGE                    => 64,
    EX_DATAERR                  => 65,
    EX_NOINPUT                  => 66,
    EX_UNAVAILABLE              => 69,
    EX_SOFTWARE                 => 70,
    EX_OSERR                    => 71,
    EX_CANTCREAT                => 73,
    EX_IOERR                    => 74,
    EX_TEMPFAIL                 => 75,
    EX_PROTOCOL                 => 76,
    EX_NOPERM                   => 77,
    EX_CONFIG                   => 78,
    # EFI Domain User-Input Errors (80..89, strictly < 124)
    EX_EFI_FASTA_SINGLE_SEQ     => 80,
    EX_EFI_NUCLEOTIDE_SEQ       => 81,
    EX_EFI_TAXONOMY_EMPTY       => 82,
    EX_EFI_NO_GENOMIC_CONTEXT   => 83,
    EX_EFI_BLAST_NO_HITS        => 84,
    EX_EFI_MAX_EDGES_EXCEEDED   => 85,
    EX_EFI_EMPTY_SOURCE         => 86,
    EX_EFI_INVALID_SSN          => 87,
    EX_EFI_INVALID_QUERY_FORMAT => 88,
    EX_EFI_INVALID_FILTER_SPEC  => 89,
};

our %CODE_NAMES = (
    0 => 'EX_OK', 1 => 'EX_GENERAL', 2 => 'EX_CLI_USAGE',
    64 => 'EX_USAGE', 65 => 'EX_DATAERR', 66 => 'EX_NOINPUT',
    69 => 'EX_UNAVAILABLE', 70 => 'EX_SOFTWARE', 71 => 'EX_OSERR',
    73 => 'EX_CANTCREAT', 74 => 'EX_IOERR', 75 => 'EX_TEMPFAIL',
    76 => 'EX_PROTOCOL', 77 => 'EX_NOPERM', 78 => 'EX_CONFIG',
    80 => 'EX_EFI_FASTA_SINGLE_SEQ', 81 => 'EX_EFI_NUCLEOTIDE_SEQ',
    82 => 'EX_EFI_TAXONOMY_EMPTY', 83 => 'EX_EFI_NO_GENOMIC_CONTEXT',
    84 => 'EX_EFI_BLAST_NO_HITS', 85 => 'EX_EFI_MAX_EDGES_EXCEEDED',
    86 => 'EX_EFI_EMPTY_SOURCE', 87 => 'EX_EFI_INVALID_SSN',
    88 => 'EX_EFI_INVALID_QUERY_FORMAT', 89 => 'EX_EFI_INVALID_FILTER_SPEC',
);
```

#### B. `lib/EFI/Exception.pm` (Structured Perl Exceptions + Top-Level CLI Wrapper)
```perl
package EFI::Exception;
use strict;
use warnings;
use Carp qw(longmess);
use Scalar::Util qw(blessed);
use EFI::ExitCodes qw(EX_GENERAL EX_IOERR EX_TEMPFAIL EX_NOPERM EX_NOINPUT %CODE_NAMES);
use overload '""' => \&as_string, fallback => 1;

sub new {
    my ($class, %args) = @_;
    return bless {
        code         => $args{code}         // EX_GENERAL,
        message      => $args{message}      // 'Unexpected error',
        user_message => $args{user_message} // $args{message} // 'Unexpected error',
        details      => $args{details}      // {},
        trace        => longmess($args{message} // ''),
    }, $class;
}

sub throw {
    my ($class, %args) = @_;
    die $class->new(%args);
}

sub code         { $_[0]->{code} }
sub message      { $_[0]->{message} }
sub user_message { $_[0]->{user_message} }
sub as_string    {
    my $self = shift;
    my $name = $CODE_NAMES{$self->{code}} // 'EX_GENERAL';
    return sprintf("[EFI_ERROR code=%d name=%s] %s\n", $self->{code}, $name, $self->{user_message});
}

# Top-level CLI runner for .pl scripts: guarantees clean STDERR and exit code < 124
sub run_cli {
    my ($code_ref) = @_;
    my $ok = eval { $code_ref->(); 1 };
    if (!$ok) {
        my $err = $@;
        if (blessed($err) && $err->isa('EFI::Exception')) {
            print STDERR $err->as_string();
            print STDERR $err->{trace} if $ENV{EFI_DEBUG};
            exit($err->code());
        }
        # Classify unboxed exceptions (e.g., DBI/XML::LibXML/system errors) without exiting 255
        my $exit_code = EX_GENERAL;
        if ($err =~ /Access denied|Permission denied/i) { $exit_code = EX_NOPERM; }
        elsif ($err =~ /Can't connect|Lost connection|server has gone away|database is locked/i) { $exit_code = EX_TEMPFAIL; }
        elsif ($err =~ /No such file or directory/i) { $exit_code = EX_NOINPUT; }
        my $name = $CODE_NAMES{$exit_code} // 'EX_GENERAL';
        chomp $err;
        print STDERR "[EFI_ERROR code=$exit_code name=$name] $err\n";
        exit($exit_code);
    }
    exit(0);
}
```

#### C. `lib/pyEFI/pyEFI/exit_codes.py` (1:1 Python Mirror)
- Defines `ExitCode(IntEnum)` with identical numeric values (`0`, `1`, `2`, `64–78`, `80–89`), an `EFIError(Exception)` base class carrying `.exit_code` and `.user_message`, and a `run_cli(main_fn)` decorator that catches `EFIError`, `FileNotFoundError` (`66`), `PermissionError` (`77`), `OSError` (`74`), `duckdb.OutOfMemoryException` (`75`), and prints `[EFI_ERROR code=XX name=...] ...` strictly to `sys.stderr` before `sys.exit(code)`.

---

### 2.3 Deep Trace & Pre-Flight Validation Design for the 4 User-Input Failure Modes

#### Failure Mode 1: Single Sequence in Option C (FASTA) Instead of Option A (Sequence BLAST) -> **`80` (`EX_EFI_FASTA_SINGLE_SEQ`)**

* **Current Call Chain:**
  1. `bin/create_est_nextflow_params.py:check_args()` (L83–87) — checks `os.path.exists(args.input_file)` only; **no sequence count check**.
  2. `pipelines/est/est.nf:10` -> `IMPORT_AND_FILTER` (`pipelines/est/subworkflows/import.nf:62`) -> `GET_SOURCE_IDS` (`pipelines/shared/nextflow/sequence.nf:116–120`).
  3. `sequence.nf:226–242` (`validate_fasta_file`): runs `cat ${input_file} | seqkit seq --remove-gaps --upper-case > validated_input.fasta` (no `pipefail`), then checks `if [[ $(grep -c ">" validated_input.fasta) -le 1 ]]; then echo "..."; exit 1; fi`.
  4. `sequence.nf:206–224` (`get_source_ids_fasta`) -> `pipelines/shared/import/get_sequence_ids.pl:62` -> `lib/EFI/Import/Source/FASTA.pm:parseFasta()` (L133–209).
  5. `pipelines/est/subworkflows/import.nf:26` (`cat_fasta_files`): checks only `[ -s all_sequences.fasta ]` (non-empty bytes, not `>= 2` sequences).
* **Current Failure Behavior & Critical Bypasses:**
  - Plain 1-sequence FASTA fails only after Nextflow/Slurm launch inside `validate_fasta_file` with generic stdout text and exit code `1` (no hint to use Option A).
  - **Bypass A (Consecutive headers / empty sequences):** `>h1\n>h2\nMSKIK...` passes `grep -c ">"` (`2 > 1`). In `FASTA.pm:196–202`, empty sequences are deleted from `%$seq`, **but `$seqCount` (returned on L208) is never decremented**!
  - **Bypass B (Duplicate UniProt headers):** Two headers resolving to the same UniProt ID pass `grep -c ">"`, then overwrite each other at `FASTA.pm:183–185`, collapsing to 1 sequence.
  - **Bypass C (`grep -c ">"` vs `"^>"`):** Any `>` character in a sequence/description inflates the count.
  - **Silent Corrupt Exit `0` Downstream:** When 1 sequence reaches `ALL_BY_ALL`, `restore_condensed_sequences.py:231/238` or `remove_self_alignments.py:130` drops the sole self-alignment (`qseqid != sseqid`), leaving 0 rows in `1.out.parquet`. `conv_ratio.py` catches `ZeroDivisionError` -> `0`; `boxplotstats-template.sql` yields 0 rows; `plot.py:153–157` draws blank `"No Data Available"` PNGs; **entire EST pipeline exits `0`!**
  - **False Positive:** `validate_fasta_file` also rejects a valid 1-sequence FASTA combined with `--families` (`get_sequence_ids.pl:85–89`) and is invoked unnecessarily by `pipelines/taxonomy/taxonomy.nf:45`.
* **Exact Pre-Flight Detection Points (Recommended):**
  1. **Earliest (Submission / Params):** `bin/create_est_nextflow_params.py:check_args()` (L83–88) — parse FASTA records; if `import_mode == "fasta"` and `not args.families` and count of distinct non-empty sequences `< 2`, fail immediately with exit **`80`**.
  2. **First Nextflow Step:** `pipelines/shared/nextflow/sequence.nf:validate_fasta_file` (L234–241) — replace `grep -c ">"` with a dedicated pre-flight validator (Python/Perl or `seqkit fx2tab`) counting non-empty sequences; skip the `< 2` check when `params.families` is set or in `taxonomy.nf`; emit exit **`80`** to `STDERR`.
  3. **Core Perl Library & Post-Merge Guard:** Fix `lib/EFI/Import/Source/FASTA.pm:parseFasta()` (L196–208) to return `scalar keys %$seq`; in `pipelines/shared/import/get_sequence_ids.pl:91–94` (after optional `--family` merge) and `pipelines/est/subworkflows/import.nf:cat_fasta_files` (L19, L26), enforce `>= 2` sequences for EST (exit **`80`** for FASTA mode, **`86`** for other sources).
* **`efi-web` User Message (`code=80`):** *"Your FASTA file contains only 1 sequence. Option C (FASTA) requires at least 2 protein sequences to build a Sequence Similarity Network. To generate an SSN from a single sequence, please use Option A (Sequence BLAST)."*

---

#### Failure Mode 2: Nucleotide Sequences in Option A (BLAST) or Protein-Expected FASTA -> **`81` (`EX_EFI_NUCLEOTIDE_SEQ`)**

* **Current Call Chain:**
  1. **Option A (EST & GND):** `bin/create_est_nextflow_params.py:check_args()` (L74–87) / `bin/create_gnd_nextflow_params.py:check_args()` (L39–48) -> `pipelines/shared/nextflow/sequence.nf:get_source_ids_blast` (L170–188) / `pipelines/gnd/gnd.nf:run_blast` (L71–85) -> `blastall -p blastp` -> `get_sequence_ids.pl` -> `lib/EFI/Import/Source/BLAST.pm:loadQuerySequence()` (L194–210) -> `pipelines/est/import/append_blast_query.pl:23–33`.
  2. **Option C (EST & Taxonomy):** `bin/create_est_nextflow_params.py:check_args()` (L83–87) -> `sequence.nf:validate_fasta_file` (L235 `seqkit seq --remove-gaps --upper-case`, no `-t protein`) -> `Source/FASTA.pm:parseFasta()` (L188–190) -> `import_fasta.pl:54–69` -> `ALL_BY_ALL` (`cd-hit`, `formatdb -p T`, `blastall -p blastp`).
* **Current Failure Behavior:**
  - `A, C, G, T, U, N` are all valid IUPAC amino acid letters! Neither `seqkit seq`, `formatdb -p T`, `cd-hit`, nor `blastall -p blastp` rejects DNA/RNA input.
  - **Option A:** Runs a full, costly `blastp` search against the 20–70 GB UniProt/UniRef BLAST DB. If 0 hits return, it fails *after* wasting cluster time at `sequence.nf:181–183` / `gnd.nf:83–84` with exit `1` (conflating DNA input with a genuine protein zero-hit search). If spurious hits occur against Ala/Cys/Gly/Thr-rich proteins, **it passes undetected** and builds a bogus SSN with DNA as `>ZZINPUTSEQ` (exit `0`).
  - **Option C:** Copies DNA verbatim through `validate_fasta_file`, `Source/FASTA.pm`, and `import_fasta.pl`, runs all-by-all `blastp` with BLOSUM62 on nucleotides, and **exits `0` silently** with scientifically meaningless alignment scores!
  - **Adjacent Bug (`append_blast_query.pl:27–30` & `Source/BLAST.pm:194–210`):** Multi-sequence Option A uploads have all `>` headers stripped and are concatenated into one mangled `>ZZINPUTSEQ` sequence.
* **Exact Pre-Flight Detection Points (Recommended):**
  1. **Shared Validator Function:** Implement `validate_protein_fasta()` in both `lib/EFI/Util/FASTA.pm` and `lib/pyEFI/pyEFI/` (or `bin/shared_args.py`):
     - Strip whitespace/gaps; reject non-IUPAC protein characters (`[^ACDEFGHIKLMNPQRSTVWYBXZJUO*]`).
     - Flag as nucleotide (`81`) if a sequence of length `>= 20` has `>= 90%` (or `>= 95%` for short peptides `< 20`) residues strictly in `[ACGTUN]` (tuning threshold against known low-complexity proteins; e.g., `>= 95%` `[ACGTUN]` for len `>= 25` has near-zero false positives on real UniProt proteins while catching >99.9% of DNA/RNA).
     - For `blast` mode, also verify exactly 1 non-empty sequence (else exit **`88`** `EX_EFI_INVALID_QUERY_FORMAT`).
  2. **Earliest (Submission / Params):** Call in `bin/create_est_nextflow_params.py:check_args()` (L74–88), `bin/create_gnd_nextflow_params.py:check_args()` (L39–48), and `bin/create_taxonomy_nextflow_params.py:check_args()` (L56–60) -> exit **`81`**.
  3. **First Nextflow Step (Before `blastall`):** Add pre-flight validation inside `sequence.nf:get_source_ids_blast` (before L170), `gnd.nf:run_blast` (before L71), and `sequence.nf:validate_fasta_file` (L235) -> exit **`81`** before any `blastall` or DB work runs.
  4. **Core Perl Library:** Call inside `EFI::Import::Source::BLAST::loadQuerySequence()` (`BLAST.pm:194–210`) and `EFI::Import::Source::FASTA::parseFasta()` (`FASTA.pm:188–203`) throwing `EFI::Exception->throw(code => EX_EFI_NUCLEOTIDE_SEQ, ...)`.
* **`efi-web` User Message (`code=81`):** *"Nucleotide (DNA/RNA) sequence data was detected in your submission. EFI-EST and EFI-GNT require amino acid (protein) sequences. Please translate your sequence(s) to protein before resubmitting."*

---

#### Failure Mode 3: Overly Restrictive Taxonomy Filter Resulting in Zero (or `< 2`) Matching Sequences -> **`82` (`EX_EFI_TAXONOMY_EMPTY`)**

* **Current Call Chain:**
  1. `bin/create_est_nextflow_params.py:100` / `create_taxonomy_nextflow_params.py:71` / `create_generatessn_nextflow_params.py` — passes `--filter` unchecked.
  2. `pipelines/shared/nextflow/sequence.nf:filter_ids` (L16–56) -> `pipelines/shared/import/filter_ids.pl` (L78–88) -> `lib/EFI/Import/Filter/Taxonomy.pm:applyFilter()` (L44–59).
  3. `filter_ids.pl:119–141` writes `sequence_metadata.tab`, `accession_table.tab`, `retrieval_ids.tab`, `master_ids.tab`, `import_stats.json` with **zero check on remaining sequence count**.
* **Current Failure Behavior (5 Broken Outcomes):**
  - **EST Family / Accessions / UniProt-FASTA (0 matches):** Wastes `get_sunburst_data`, `split_sequence_ids`, `get_sequences`, and `import_fasta`, then fails late at `pipelines/est/subworkflows/import.nf:26` (`cat_fasta_files`) with generic exit `1` (`"ERROR: No sequences found after retrieval and merge."`).
  - **EST Option A (BLAST, 0 surviving hits):** `Source::BLAST::makeMetadata()` (`BLAST.pm:111`) injects `ZZINPUTSEQ`. `Taxonomy.pm:49` explicitly skips `is_unknown_sequence($_)` (`/^ZZ/`), so `ZZINPUTSEQ` survives filtering, `append_blast_query.pl` writes it before the `-s` check (`import.nf:19`), and EST runs full `ALL_BY_ALL` on 1 sequence and **exits `0` silently** with 0 edges and blank plots!
  - **EST (any mode, exactly 1 surviving sequence):** Passes `-s all_sequences.fasta` -> runs full `ALL_BY_ALL` on 1 sequence -> **exits `0` silently**!
  - **Taxonomy Pipeline (`taxonomy.nf:51–75`, 0 matches):** `filter_ids.pl` writes header-only `accession_table.tab` (passes `[[ -s ... ]]`), `get_sequences` queries `fastacmd` for the header string and writes 0-byte FASTA, `compute_length_histogram.py` writes header-only histogram, and `plot_length_data.py:61` / `export_length_histogram_json.py:74` return early with exit `0` -> **Nextflow crashes with `Missing output file(s) '*.json' / '*.png'`** (and `create_blast_db` fails on 0-byte FASTA).
  - **GenerateSSN (`generatessn.nf:321–364`, 0 matches):** `compute_repnode_cdhit` fails on 0-byte FASTA while `create_full_ssn` writes an empty 0-node XGMML.
  - **Bonus Bug Discovered:** `pipelines/shared/assets/predefined_taxonomy_filters.yml:86` sets JSON boolean `"exact": false`, whereas `lib/EFI/Import/Filter/Taxonomy.pm:115` tests `$cond->{exact} eq "false"` (Perl JSON `false` stringifies to `"0"`/`""`), silently turning `species NOT LIKE '%metagenome%'` into `species != '%metagenome%'`! And `Taxonomy.pm:117` directly interpolates untrusted `$cond->{field}` and `$cond->{value}` into raw SQL.
* **Exact Pre-Flight Detection Points (Recommended):**
  1. **Params Validation:** In `bin/create_est_nextflow_params.py:check_args()` (L98–101), `create_taxonomy_nextflow_params.py:71–72`, and `create_generatessn_nextflow_params.py`: validate predefined filter names against `predefined_taxonomy_filters.yml` and validate user JSON filter schema/column allowlist -> exit **`89`** (`EX_EFI_INVALID_FILTER_SPEC`).
  2. **Immediate Post-Filter Guard (`pipelines/shared/import/filter_ids.pl` L117–120):** Add `--min-sequences=i` option to `lib/EFI/Import/Config/Filter.pm` (passed as `--min-sequences 2` by `pipelines/est/subworkflows/import.nf:67`, and `--min-sequences 1` by `taxonomy.nf:51` and `generatessn.nf:321`). Immediately after all filters execute (L117):
     - Count remaining sequences (excluding synthetic `ZZINPUTSEQ` if BLAST mode has 0 hits alongside it, or counting total surviving sequences `< $min_sequences`).
     - If below threshold, check whether taxonomy filter removed sequences (`$numRemovedTax > 0` or taxonomy filter was active) and throw `EFI::Exception->throw(code => EX_EFI_TAXONOMY_EMPTY, ...)` (exit **`82`**) reporting initial count, per-filter removals, and remaining count — aborting **before** `get_sunburst_data`, `get_sequences`, `ALL_BY_ALL`, or `formatdb`.
  3. **Fix `Taxonomy.pm` Bugs:** Normalize JSON booleans (`! $cond->{exact}` or `JSON::is_bool`), allowlist taxonomy columns (`domain`, `kingdom`, `phylum`, `class`, `tax_order`, `family`, `genus`, `species`), and use parameterized SQL placeholders.
* **`efi-web` User Message (`code=82`):** *"Your taxonomy/sequence filter excluded too many sequences (N remaining; at least 2 are required for EST). Please broaden your taxonomy filter criteria or remove restrictive filters and resubmit."*

---

#### Failure Mode 4: GNT Input SSN Containing Only Sequences Without Linear Genomic Context (Eukaryotic / No ENA Data) -> **`83` (`EX_EFI_NO_GENOMIC_CONTEXT`)**

* **Current Call Chain:**
  1. `bin/create_gnt_nextflow_params.py:check_args()` (L22–64) — checks file existence and numeric ranges (bug L43/L49: `--nb-size 0` and `--cooc-threshold 0` bypass validation due to Python truthiness).
  2. `pipelines/gnt/gnt.nf:108–118`: `unzip_ssn` -> `sanitize_xgmml` -> **`COLOR_AND_RETRIEVE`** (`pipelines/shared/nextflow/color_workflow.nf:309–387`): runs `get_ssn_id_info`, `compute_clusters`, `assign_cluster_colors`, `get_id_list`, **`get_fasta` for every cluster**, `get_annotated_mapping_tables`, `get_conv_ratio_table`, `get_cluster_stats`, and zipping — **100% of Color SSN completes before ENA is ever touched!**
  3. `pipelines/gnt/gnt.nf:121` (`create_gnns`) -> `pipelines/gnt/create_gnns.pl:69–117`:
     - `EFI::GNT::GNN::retrieveClusterData()` (`lib/EFI/GNT/GNN.pm:57–86`) calls `EFI::GNT::Neighborhood::findNeighbors()` (`Neighborhood.pm:46–78`) -> `getEmblId()` (`Neighborhood.pm:425`: `SELECT * FROM ena WHERE AC = ? ...`) one accession at a time.
     - `Hubs->new(...)` (`L74`), `PfamHub->write` (`L78`), `ClusterHub->write` (`L80`), `TableWriter` (`L84–88`), `EFI::GNT::GND::save()` (`L114` -> `lib/EFI/GNT/GND.pm:30–79`).
  4. Same `retrieveClusterData()` -> `$gnd->save()` path occurs in `pipelines/gnd/create_gnd.pl:44–81`.
* **Current Failure Behavior (3 Broken Sub-Cases):**
  - **Sub-Case 4a (0 sequences in `ena` table — e.g., purely eukaryotic SSN):** After wasting all of `COLOR_AND_RETRIEVE`, `create_gnns.pl` writes empty 0-node/0-edge Pfam & Cluster GNN XGMML files and empty tables, then calls `$gnd->save()` (`GND.pm:77–78`), which commits an empty SQLite DB and returns `$numIds = 0`. `create_gnns.pl:114–116` (and `create_gnd.pl:79–81`) tests `if (not $gnd->save(...))` and dies with exit **`255`** and the **misleading I/O error `"Unable to save GND to 'gnd.sqlite'"`**.
  - **Sub-Case 4b (1+ sequences exist in `ena`, e.g., single-CDS/organellar contigs, but 0 neighbors):** `Neighborhood.pm:68` still returns `$queryIdData`, so `GND.pm:78` returns `$numIds >= 1` (truthy!). `Hubs.pm:132,213` skips all clusters with `< 1` neighbor-bearing IDs -> **entire GNT pipeline exits `0` silently** with empty 0-node/0-edge GNN XGMML files!
  - **Sub-Case 4c (Only singletons or `<= 1` sequence per cluster have ENA neighbors):** `ClusterHub.pm:51,55` and `PfamHub.pm:56` skip cluster `0` (singletons) and clusters with `num_ids_with_neighbors < 2`. `$gnd->save()` returns `>= 1` -> **GNT exits `0` silently** with completely empty GNN XGMML files!
* **Exact Pre-Flight Detection Points (Recommended):**
  1. **Fast Batch ENA Pre-Flight Check in Nextflow (BEFORE `COLOR_AND_RETRIEVE`):**
     - In `pipelines/gnt/gnt.nf` (immediately after `get_ssn_id_info` in `COMPUTE_COLOR_CLUSTER_WORKFLOW`, BEFORE `get_id_list`, `get_fasta`, `get_annotated_mapping_tables`, and zipping), run a fast lightweight pre-flight Perl script (e.g., `pipelines/gnt/check_ena_context.pl`) using `EFI::Database::Util::batchRetrieveIds()` (`SELECT DISTINCT AC FROM ena WHERE AC IN (<IDS>)`, batched 500 IDs at a time — milliseconds instead of running `COLOR_AND_RETRIEVE` + per-ID queries).
     - Also validate that the SSN has non-zero nodes and (for GNT) at least one multi-node cluster (`EX_EFI_INVALID_SSN` `87` if 0 nodes or all singletons).
     - If `0` UniProt IDs (after metanode expansion) exist in the `ena` table, fail immediately with exit **`83` (`EX_EFI_NO_GENOMIC_CONTEXT`)**.
  2. **Post-Retrieval & Post-Hub Validation (`pipelines/gnt/create_gnns.pl` L70–75 and `pipelines/gnd/create_gnd.pl` L45–48):**
     - Immediately after `$gnn->retrieveClusterData()`: if `scalar keys %{ $gnn->getClusterData() } == 0`, throw `EX_EFI_NO_GENOMIC_CONTEXT` (`83`) before writing empty XGMML/tables/GND.
     - In `create_gnns.pl` after `Hubs->new(...)` (`L74`): verify at least one queryable cluster hub with `num_ids_with_neighbors >= 2` exists (catching Sub-Cases 4b and 4c); if none, throw `EX_EFI_NO_GENOMIC_CONTEXT` (`83`).
     - Refactor `EFI::GNT::GND::save()` (`GND.pm:30–79`) so database initialization/SQL failures throw `EFI::Exception` (`EX_CANTCREAT`/`EX_IOERR`), cleanly separating I/O failure from returning `0` saved diagrams.
* **`efi-web` User Message (`code=83`):** *"None of the sequences in your SSN have linear genomic neighborhood context in the ENA database (typical of eukaryotic proteins or unclustered singletons). EFI-GNT requires prokaryotic or fungal sequences with ENA genomic context."*

#### Summary of 7 Adjacent User-Input Failure Modes Discovered During Trace

| Adjacent Failure Mode | Exact Location | Current Behavior | Recommended Exit Code |
|---|---|---|---|
| Missing `--input-file` in `fasta`/`blast`/`accessions` mode | `bin/create_est_nextflow_params.py:32,83–87`, `create_taxonomy_nextflow_params.py:21,56–60` | Params generated; crashes later at `Channel.fromPath(params.input_file)` (`sequence.nf:103,108,117`) | **`64`** (`EX_USAGE`) in `check_args()` |
| Empty or multi-sequence BLAST query in Option A | `sequence.nf:170`, `append_blast_query.pl:27–30`, `Source/BLAST.pm:194–210` | Empty fails after `blastall` blaming DNA; multi-seq concatenates all sequences into one `>ZZINPUTSEQ` | **`88`** (`EX_EFI_INVALID_QUERY_FORMAT`) |
| Invalid/unrecognized Family IDs (or typo in secondary `--families`) | `lib/EFI/Import/Source/Family.pm:149–171`, `get_sequence_ids.pl:85–89` | Non-`IPR`/`PF`/`CL` silently dropped (`SSF`/`G3DSA` ignored despite POD); secondary `--families` return count unchecked | **`86`** (`EX_EFI_EMPTY_SOURCE`) / **`64`** (`EX_USAGE`) |
| Empty Accession list or 1 matching Accession in Option D | `lib/EFI/Import/Source/Accession.pm:118–125`, `get_sequence_ids.pl:63–69` | Empty dies `255` with uninit warning; 1 matched accession runs all-by-all BLAST and exits **`0` silently** | **`86`** (`EX_EFI_EMPTY_SOURCE`) |
| Empty SSN (0 nodes) or all-singleton SSN (0 edges) in GNT | `create_gnns.pl:47–50` (`parse_cluster_map_file` returns `{}` truthy!), `ClusterHub.pm:51`, `PfamHub.pm:56` | 0 nodes dies `255` at L115 (`Unable to save GND`); all-singletons exits **`0` silently** with 0-node GNNs | **`87`** (`EX_EFI_INVALID_SSN`) |
| `--nb-size 0` / `--cooc-threshold 0` truthiness bypass | `bin/create_gnt_nextflow_params.py:43,49`, `bin/create_gnd_nextflow_params.py:50` | `if args.nb_size and ...` skips validation when value is `0` | **`64`** (`EX_USAGE`) using `is not None` |
| `max-edges` exceeded during SSN creation | `pipelines/generatessn/create/create_ssn.pl:29–30` | Prints to `STDOUT` and exits generic `1` | **`85`** (`EX_EFI_MAX_EDGES_EXCEEDED`) to `STDERR` |

---

## 3. Complete File-by-File Failure & Exit-Path Mapping Table

### 3A. Active Perl Library Modules (`lib/EFI/**/*.pm`)

> **Architectural Rule for All `.pm` Files:** Replace raw `die` / silent return / `exit()` with `EFI::Exception->throw(code => ..., ...)` (or `Carp::croak` for constructor contract checks) and propagate to CLI entry-point `EFI::Exception::run_cli()`.

| File | Line | Current Call / Gap | Pipeline Impact | Failure Category | Recommended Exit Code / Refactor |
|---|---:|---|---|---|---|
| `lib/EFI/Database.pm` | 39 | `die "Require config argument"` | Exits `255` in any DB script | Internal Contract | `70` (`EX_SOFTWARE`) via `EFI::Exception` / `croak` |
| `lib/EFI/Database.pm` | 70 | `die "Unable to parse config file: ..."` | Exits `255` on bad `efi.config` | Config Error | `78` (`EX_CONFIG`) via `EFI::Exception` |
| `lib/EFI/Database.pm` | 134 | `tableExists()` calls `$self->getHandle()` without checking `undef` | Crashes with method-on-undef (`255`) | DB Connection | Check `$dbh` / throw `75` (`EX_TEMPFAIL`) or `78` (`EX_CONFIG`) |
| `lib/EFI/Database.pm` | 175–195 | `eval { DBI->connect(...) }` without `RaiseError => 1` | Failed connect returns `undef` silently; L184 `$dbh->do` crashes (`255`); SQLite creates empty file | DB Connection Bug | Pass `{ RaiseError => 1, PrintError => 0 }`; classify `Access denied` -> `77` (`EX_NOPERM`), bad driver/DB/host -> `78` (`EX_CONFIG`), timeout/refused -> `75` (`EX_TEMPFAIL`); check `-f` before SQLite read-only open (`66`) |
| `lib/EFI/Database/Util.pm` | 20 | `die "Require dbh ..."` | Exits `255` | Internal Contract | `70` (`EX_SOFTWARE`) via `croak` |
| `lib/EFI/Options.pm` | 29, 115, 135 | L135 ignores `GetOptions()` return value; L115 falsy check fails on `"0"`; L29 overwrites stripped `$appName` | Unknown CLI flags & bad types silently accepted; callers exit `1` to `STDOUT` | CLI Parser Bug | Check `$result` from `GetOptions()`; use `defined` and `length` on L115; return structured usage failure (`64` `EX_USAGE`) and print errors to `STDERR` |
| `lib/EFI/Sequence.pm` | 19, 46 | `die "Require id argument"`, `die "Require attribute name"` | Exits `255` | Internal Contract | `70` (`EX_SOFTWARE`) via `croak` |
| `lib/EFI/Sequence/Collection.pm` | 348, 410 | `open ... or die` (read ID/accession files) | Exits OS `$!` (arbitrary) | Input I/O | `66` (`EX_NOINPUT`) / `77` (`EX_NOPERM`) via `EFI::Exception` |
| `lib/EFI/Sequence/Collection.pm` | 452, 485 | `open ... or die` (write metadata/accession files) | Exits OS `$!` | Output I/O | `73` (`EX_CANTCREAT`) via `EFI::Exception` |
| `lib/EFI/IdMapping.pm` | 21 | `die "Require efi_dbh ..."` | Exits `255` | Internal Contract | `70` (`EX_SOFTWARE`) via `croak` |
| `lib/EFI/Sunburst/Data.pm` | 18 | `die "Require dbh ..."` | Exits `255` | Internal Contract | `70` (`EX_SOFTWARE`) via `croak` |
| `lib/EFI/Import/Config.pm` | 67–78, 97–100 | `getErrorStatusCode()` returns `0`; callers do `print "$help\n"; exit(not $status)` | Usage errors printed to `STDOUT`, exit generic `1` | CLI Usage | Print errors to `STDERR`; return `64` (`EX_USAGE`) |
| `lib/EFI/Import/Config/Filter.pm` | 28 | `die "Predefined taxonomy filter file ... does not exist"` | Exits `255` | Missing Config/Asset | `78` (`EX_CONFIG`) / `66` (`EX_NOINPUT`) |
| `lib/EFI/Import/Domains.pm` | 29, 38 | `die "Require dbh ..."`, `die "Invalid region"` | Exits `255` | Contract / CLI | `70` (`EX_SOFTWARE`) / `64` (`EX_USAGE`) |
| `lib/EFI/Import/Filter.pm` | 18 | `die "Unable to create filter: missing dbh param"` | Exits `255` | Internal Contract | `70` (`EX_SOFTWARE`) via `croak` |
| `lib/EFI/Import/Filter/ExplicitIds.pm` | 29 | `open ... or die` | Exits OS `$!` | Input I/O | `66` (`EX_NOINPUT`) via `EFI::Exception` |
| `lib/EFI/Import/Filter/Taxonomy.pm` | 21, 38, 69, 84 | Raw `die` on missing/unknown filter or invalid JSON; L115 broken `eq "false"` boolean check; L117 raw SQL interpolation | Exits `255`; silent wrong SQL for `eukaryota_no_fungi`; SQL breakage on quotes | Filter Spec / Data Bug | `89` (`EX_EFI_INVALID_FILTER_SPEC`); fix boolean check & parameterize SQL |
| `lib/EFI/Import/Filter/Taxonomy.pm` | 44–59 | `applyFilter()` never reports/checks 0 surviving sequences; L49 exempts `ZZ*` (`ZZINPUTSEQ`) | Mode 3 fails late or exits `0` silently | User Input Gap | Return surviving count; caller (`filter_ids.pl`) throws `82` (`EX_EFI_TAXONOMY_EMPTY`) |
| `lib/EFI/Import/Filter/Taxonomy.pm` | 98 | `open ... or die` (read filter file) | Exits OS `$!` | Input I/O | `66` (`EX_NOINPUT`) via `EFI::Exception` |
| `lib/EFI/Import/Logger.pm` | 15, 19–20, 36–41 | Unchecked `open` at L15; defaults to `\*STDOUT` even for `$logger->error()` | `[ERROR]` messages lost from `STDERR` | Logging Architecture | Route `error()`/`warning()` to `STDERR` by default; check `open` (`73`) |
| `lib/EFI/Import/SequenceDB.pm` | 25 | `die "... missing fasta db arg"` | Exits `255` | Internal Contract | `70` (`EX_SOFTWARE`) |
| `lib/EFI/Import/SequenceDB.pm` | 43–51 | `system(@parms)` (`fastacmd`) **never checks `$?`**; prints `$fastaErr` directly to `STDERR`; returns `-1` | Partial/corrupt `fastacmd` failure silently returns `0` or partial FASTA; library prints directly | Unchecked Subprocess | Check `$? != 0` and `-s $tempFasta`; throw `69` (`EX_UNAVAILABLE`) if `fastacmd` missing (`$? == -1`) or `74` (`EX_IOERR`) on non-zero exit |
| `lib/EFI/Import/SequenceDB.pm` | 70–71, 102, 122, 138 | Raw `open ... or die` (5 locations) | Exits OS `$!` | File I/O | `66` (`EX_NOINPUT`) on read, `73` (`EX_CANTCREAT`) on write |
| `lib/EFI/Import/Source.pm` | 38 | `die "Require efi dbh argument"` | Exits `255` | Internal Contract | `70` (`EX_SOFTWARE`) via `croak` |
| `lib/EFI/Import/Sources.pm` | 31–32, 50 | Raw `die` on missing args or unknown source name | Exits `255` | Contract / Config | `70` (`EX_SOFTWARE`) / `78` (`EX_CONFIG`) |
| `lib/EFI/Import/Source/Accession.pm` | 90, 113 | `open ... or die`; L118–125 uninit warning on empty file | Exits OS `$!` / empty source | File I/O / User Input | `73` / `66`; throw `86` (`EX_EFI_EMPTY_SOURCE`) if empty |
| `lib/EFI/Import/Source/BLAST.pm` | 105–115, 137, 197 | `open ... or die`; L111–113 unconditionally adds `ZZINPUTSEQ` returning `$numIds >= 1` even on 0 hits; L194–210 no protein/single-seq check | Mode 2 (nucleotide) & 0-hit BLAST bypass `if (not $numLoaded)` | User Input Gap / I/O | `66` on read error; validate protein & single query (`81`/`88`); throw `84` (`EX_EFI_BLAST_NO_HITS`) when `@$ids == 0` |
| `lib/EFI/Import/Source/FASTA.pm` | 103, 156, 183–208 | `open ... or die`; L196–202 deletes empty seqs without decrementing `$seqCount`; no `< 2` or nucleotide check | Mode 1 & Mode 2 bypass validation -> silent exit `0` | User Input Gap / Bug | `73`/`66` on I/O; return `scalar keys %$seq`; validate protein (`81`) & count (`80`) |
| `lib/EFI/Import/Source/Family.pm` | 149–171 | Silently ignores unrecognized family prefixes (`SSF`, `G3DSA`, typos) | Silent empty/partial family retrieval | User Input Gap | Collect & throw `89`/`64` on invalid family ID syntax, `86` on 0 matches |
| `lib/EFI/Import/Statistics.pm` | 42, 58 | `open ... or die` | Exits OS `$!` | File I/O | `73` (`EX_CANTCREAT`) / `66` (`EX_NOINPUT`) |
| `lib/EFI/Import/Sunburst.pm` | 33 | `open ... or die` (unused module) | Exits OS `$!` | File I/O | `73` (`EX_CANTCREAT`) |
| `lib/EFI/Import/Util.pm` | 14 | `die "Require dbh ..."` | Exits `255` | Internal Contract | `70` (`EX_SOFTWARE`) via `croak` |
| `lib/EFI/Import/Writer.pm` | 20, 37–38 | Raw `die` (unused module) | Exits `255` / `$!` | Contract / I/O | `70` / `73` |
| `lib/EFI/GNT/GND.pm` | 47–49, 77–78, 100–101 | `save()` returns `0` BOTH when SQLite init fails AND when 0 sequences had ENA data; `DBI->connect` unchecked `$DBI::errstr` | Mode 4 dies with misleading `"Unable to save GND"` (`255`) | Ambiguous Return / Mode 4 | Throw `73`/`74` on SQLite init/SQL failure; throw `83` (`EX_EFI_NO_GENOMIC_CONTEXT`) or return explicit count cleanly |
| `lib/EFI/GNT/GND.pm` | 394, 452 | `die "Error preparing SQL query ..."` | Exits `255` | SQL / Schema Error | `74` (`EX_IOERR`) / `76` (`EX_PROTOCOL`) |
| `lib/EFI/GNT/GND/Reader.pm` | 41, 45 | `DBI->connect` -> `die "Unable to connect to database $dbFile"` | Exits `255` | Input DB Error | `66` (`EX_NOINPUT`) if missing, `65` (`EX_DATAERR`) if corrupt |
| `lib/EFI/GNT/GND/Schema.pm` | 32 | `die "Require database handle dbh"` | Exits `255` | Internal Contract | `70` (`EX_SOFTWARE`) via `croak` |
| `lib/EFI/GNT/GNN.pm` | 25–27, 57–86 | Raw `die` in `new()`; `retrieveClusterData()` stores warnings/no_matches silently | Exits `255`; Mode 4 undetected until `GND::save` | Contract / Mode 4 | `70` (`EX_SOFTWARE`) in `new()`; expose `hasClusterData()`/`getMatchedCount()` for early `83` check |
| `lib/EFI/GNT/GNN/Hubs.pm` | 24–25, 49 | Raw `die` in `new()` and `cooc_threshold` out of range | Exits `255` | Contract / Usage | `70` (`EX_SOFTWARE`) / `64` (`EX_USAGE`) |
| `lib/EFI/GNT/GNN/TableWriter.pm` | 24–25, 69, 76, 93, 142, 162 | Raw `die` on missing args, `make_path`, and 4 `open >` calls | Exits `255` / `$!` | Contract / Output I/O | `70` (`EX_SOFTWARE`) / `73` (`EX_CANTCREAT`) |
| `lib/EFI/GNT/GNN/TableWriter/PfamHubs.pm` | 23–25, 202, 240 | Raw `die` on missing args, `open >>`, `make_path` | Exits `255` / `$!` | Contract / Output I/O | `70` (`EX_SOFTWARE`) / `73` (`EX_CANTCREAT`) |
| `lib/EFI/GNT/GNN/XgmmlWriter/ClusterHub.pm` | 25 | `die "Require EFI::GNT::Annotations gnt_anno arg"` | Exits `255` | Internal Contract | `70` (`EX_SOFTWARE`) |
| `lib/EFI/GNT/GNN/XgmmlWriter/PfamHub.pm` | 25 | `die "Require EFI::GNT::Annotations gnt_anno arg"` | Exits `255` | Internal Contract | `70` (`EX_SOFTWARE`) |
| `lib/EFI/GNT/GNN/XgmmlWriter/Util.pm` | 13 | `die "Require EFI::GNT::Annotations gnt_anno arg"` | Exits `255` | Internal Contract | `70` (`EX_SOFTWARE`) |
| `lib/EFI/GNT/Neighborhood.pm` | 22, 66–69 | Raw `die` in `new()`; L66 `$rows->rows == 1` unreliable in `DBD::SQLite` and still returns `$queryIdData` with `neighbors => []` | Exits `255`; Mode 4b exits `0` silently with empty GNNs | Contract / SQLite Bug | `70` in `new()`; check `@{$queryIdData->{neighbors}} == 0` after fetch loop |
| `lib/EFI/SSN.pm` | 315, 328 | `die "Invalid GNN type $type\n"` | Exits `255` | Internal Contract | `70` (`EX_SOFTWARE`) |
| `lib/EFI/SSN/AttributeWriter.pm` | 43 | `XML::LibXML::Reader->new(...) or die` | Exits `$!` / `255` | Input XML Error | `66` (`EX_NOINPUT`) / `87` (`EX_EFI_INVALID_SSN`) |
| `lib/EFI/SSN/AttributeWriter/Handler/GNT.pm` | 21 | `die "Require gnt_data ..."` | Exits `255` | Internal Contract | `70` (`EX_SOFTWARE`) |
| `lib/EFI/SSN/Util.pm` | 28, 43 | `die "Require SSN file"`, `XML::LibXML::Reader->new(...) or die` | Exits `255` | Contract / XML | `70` / `87` (`EX_EFI_INVALID_SSN`) |
| `lib/EFI/SSN/Util/Creator.pm` | 44, 77, 117, 149, 164 | **Library calls `exit()` (L44)**; unchecked `open` (L117); unchecked backtick `` `wc -l $inputBlast` `` (L164) | Violates lib/CLI separation; shell injection hazard | Library Violation / I/O | Remove `exit()` (or deprecate unused module); check `open`; count lines in Perl |
| `lib/EFI/SSN/Util/ID.pm` | 72, 108, 174, 209, 295 | Raw `open ... or die` (5 locations) | Exits OS `$!` | File I/O | `73` (`EX_CANTCREAT`) / `66` (`EX_NOINPUT`) |
| `lib/EFI/SSN/XgmmlReader.pm` | 57, 64 | `XML::LibXML::Reader->new(...) or die`; `open $edgelistFh or die` | Exits `255` / `$!` | XML / Output I/O | `87` (`EX_EFI_INVALID_SSN`) / `73` (`EX_CANTCREAT`) |
| `lib/EFI/Xgmml/Writer.pm` | 17, 34 | `die "Require output file"`, `IO::File->new or die` | Exits `255` / `$!` | Contract / Output I/O | `70` / `73` (`EX_CANTCREAT`) |
| `lib/EFI/Util.pm` | 15, 42, 57 | Unchecked backticks `which sbatch`, `module -t avail`; unchecked `open` at L57 | Silent empty strings on failure | Unchecked Subprocess | Check `$?` and `open` return value |
| `lib/EFI/Util/CdHit/Parser.pm` | 32 | `open ... or die` | Exits OS `$!` | Input I/O | `66` (`EX_NOINPUT`) |
| `lib/EFI/Util/Colors.pm` | 50 | `open ... or die` | Exits OS `$!` | Input I/O | `66` (`EX_NOINPUT`) |
| `lib/EFI/Util/FASTA.pm` | 60 | `open ... or die`; missing protein/nucleotide validator | Exits OS `$!`; Mode 2 undetected | Input I/O / Gap | `66` (`EX_NOINPUT`); add `validate_protein_sequence()` (`81`) |
| `lib/EFI/Util/FASTA/Headers.pm` | 27 | `die "Require efi_dbh ..."` | Exits `255` | Internal Contract | `70` (`EX_SOFTWARE`) via `croak` |
| `lib/EFI/Util/FileHandle.pm` | 28 | Unchecked `open($fh, $openString)` | Returns invalid FH silently | Silent I/O Failure | Check `open` and throw `66`/`73` |
| `lib/EFI/Util/FileStats.pm` | 20, 37 | `open ... or die` | Exits OS `$!` | File I/O | `66` / `73` |
| `lib/EFI/Util/ShortBRED.pm` | 16, 24, 27 | `die "Unable to find $db listing file"`, `open ... or die` | Exits `255` / `$!` | Missing DB / I/O | `66` (`EX_NOINPUT`) / `78` (`EX_CONFIG`) |
| `lib/EFI/Util/System.pm` | 67, 78, 87, 111–117 | Unchecked `open` (`/proc/*`) & unchecked macOS backticks (unused module) | Silent empty/div-by-zero | Unchecked I/O | Guard `open` & backticks or deprecate |
| `lib/EFI/Data/LengthHistogram.pm` | 49, 66 | Raw `die` (legacy `package EST::LengthHistogram`) | Unused by active pipelines | Legacy | Deprecate with `lib/EST/` |
| `lib/EFI/EST/AlignmentScore.pm` | 14 | `die "Invalid number of parts..."` (unused module) | Unused by active pipelines | Legacy / Data | `65` (`EX_DATAERR`) if retained |

### 3B. Legacy / Standalone Perl Libraries (`lib/EST/*.pm`, `lib/BlastUtil.pm`, `lib/HandleCache.pm`, `lib/EFI/SchedulerApi.pm`)

| File | Line | Current Call / Gap | Pipeline Impact | Failure Category | Recommended Exit Code / Refactor |
|---|---:|---|---|---|---|
| `lib/EST/*.pm` (11 files: `Accession`, `BLAST`, `Base`, `FASTA`, `Family`, `Filter`, `IdList`, `Sequence`, `Setup`, `Statistics`, `Sunburst`) | Multiple (`die` on `$ENV{EFI_SHARED}`, missing args, `open`, unchecked `system(@parms)` in `Sequence.pm:57`, unchecked `open` in `FASTA.pm:96` & `Sunburst.pm:110`) | **Zero references** in active `pipelines/`, `util/`, `scripts/`, or `lib/EFI/` | Legacy Dead Code | Archive/remove in Phase 2 (do not invest in refactoring) |
| `lib/BlastUtil.pm` | 3, 19 | `die` on `$ENV{EFISHARED}` and `open` (unused) | Unused legacy module | Legacy Dead Code | Archive/remove |
| `lib/HandleCache.pm` | 33 | Unchecked `open` (unused) | Unused legacy module | Legacy Dead Code | Archive/remove |
| `lib/EFI/SchedulerApi.pm` | 185, 483 | `open ... or die`; unchecked backtick `` `$submit $script` `` | Used only by `database_tools/builddb.pl` | Legacy DB Tooling | Check `$?` (`69` `EX_UNAVAILABLE`) if `builddb.pl` remains active |

---

### 3C. Active Perl CLI Entry Points (`pipelines/**/*.pl`, `util/*.pl`, `scripts/*.pl`, `database_tools/*.pl`)

| File | Line | Current Call / Gap | Pipeline Impact | Failure Category | Recommended Exit Code / Refactor |
|---|---:|---|---|---|---|
| `pipelines/shared/import/get_sequence_ids.pl` | 25–26 | `print "$help\n"; exit(not $status)` | Usage error to `STDOUT`, exits `1` | CLI Usage | Print to `STDERR`, exit `64` (`EX_USAGE`) |
| `pipelines/shared/import/get_sequence_ids.pl` | 36–37, 47–48, 68–69 | `$logger->error(...)` (to `STDOUT`!) + `die "\n"` | `STDERR` is blank; exits **`255`**; Mode 1 (`1` FASTA seq) and Mode 2 (0-hit BLAST via `ZZINPUTSEQ`) not caught | DB / Config / User Input | Wrap in `run_cli()`; DB fail -> `75`/`78`; bad source -> `78`; 0 seqs -> `86` (`EX_EFI_EMPTY_SOURCE`); FASTA `<2` -> `80`; BLAST 0 hits -> `84` |
| `pipelines/shared/import/filter_ids.pl` | 33–34 | `print "$help\n"; exit(not $status)` | Usage error to `STDOUT`, exits `1` | CLI Usage | Print to `STDERR`, exit `64` (`EX_USAGE`) |
| `pipelines/shared/import/filter_ids.pl` | 42 | `die("Error connecting to database: ...")` | Exits `255` | DB Connection | `75` (`EX_TEMPFAIL`) / `78` (`EX_CONFIG`) |
| `pipelines/shared/import/filter_ids.pl` | 117–120 | **Missing post-filter sequence count check** | **Mode 3** writes empty files & exits `0`; EST BLAST runs on 1 seq & exits `0`; Taxonomy crashes downstream | **User Input Gap (Mode 3)** | Add `--min-sequences`; throw **`82` (`EX_EFI_TAXONOMY_EMPTY`)** immediately |
| `pipelines/shared/import/filter_ids.pl` | 128, 136 | `open ... or die` (retrieval/master ID files) | Exits OS `$!` | Output I/O | `73` (`EX_CANTCREAT`) |
| `pipelines/shared/import/get_sequences.pl` | 25–26 | `print "$help\n"; exit(not $status)` | Usage error to `STDOUT`, exits `1` | CLI Usage | `64` (`EX_USAGE`) to `STDERR` |
| `pipelines/shared/import/get_sequences.pl` | 61–64 | `if ($numIds == -1) { $logger->message(...); exit(1); }` | Logs to `STDOUT`, exits generic `1`, misleading msg | External Tool (`fastacmd`) | Catch `EFI::Exception` from `SequenceDB` -> `69` (`EX_UNAVAILABLE`) / `74` (`EX_IOERR`) |
| `pipelines/shared/import/get_sequences.pl` | 92 | `open ... or die` (domain ID map) | Exits OS `$!` | Input I/O | `66` (`EX_NOINPUT`) |
| `pipelines/shared/import/get_sunburst_data.pl` | 19–20, 60, 72 | `exit(not $status)` (L20); **unchecked `open` (L60)**; `open ... or die` (L72) | Silent failure writing sunburst JSON at L60; exit `1`/`$!` | CLI / Output I/O | `64` (`EX_USAGE`); check L60 `open`; `73` (`EX_CANTCREAT`) |
| `pipelines/est/import/import_fasta.pl` | 26–27, 49–50, 102 | `exit(not $status)`; `open ... or die` x3 | Usage to `STDOUT` (`1`); I/O exits `$!` | CLI / File I/O | `64` (`EX_USAGE`), `66` (`EX_NOINPUT`), `73` (`EX_CANTCREAT`) |
| `pipelines/est/import/append_blast_query.pl` | 23–24, 27–30, 51 | `open ... or die`; L28 concatenates multi-seq queries; L51 `exit(not wantHelp())` | Corrupts multi-seq Option A input; exits `1`/`$!` | User Input / CLI / I/O | Validate single protein query (`81`/`88`), `64`, `66`, `73` |
| `pipelines/est/split_fasta/split_fasta.pl` | 28, 31–32, 40, 45 | Raw `die` on missing args & `open` | Exits `255` / `$!` | CLI / File I/O | `64` (`EX_USAGE`), `66` (`EX_NOINPUT`), `73` (`EX_CANTCREAT`) |
| `pipelines/est/visualization/retrieve_sequence_lengths.pl` | 30, 49, 59, 100–110, 130 | Raw `die` on DB/`open`; **L110 `$reader->close()` never checks `$?`** after `duckdb` pipe; L130 `exit(not wantHelp())` | Failed `duckdb` silently produces empty lengths `{}`! | Unchecked Pipe / DB / I/O | Check `$reader->close()` & `$?` (`69`/`74`); DB -> `75`/`78`; `64`/`73` |
| `pipelines/generatessn/annotations/get_annotations.pl` | 33, 36–38, 45 | Raw `die` on missing CLI args & DB connect | Exits `255` | CLI / DB | `64` (`EX_USAGE`), `66` (`EX_NOINPUT`), `75`/`78` |
| `pipelines/generatessn/create/create_ssn.pl` | 29–30, 120, 153, 193, 225, 240 | L29–30 prints max-edges error to `STDOUT` & exits `1`; **L193 unchecked `open` (`$ncMapFile`)**; L240 unchecked backtick `wc -l`; `open ... or die` | Max-edges undistinguished from crash; unchecked I/O | Domain Limit / I/O | Max edges -> **`85` (`EX_EFI_MAX_EDGES_EXCEEDED`)** to `STDERR`; `64`/`66`; fix L193 & L240 |
| `pipelines/generatessn/filter/filter_fasta.pl` | 28–29, 58, 73 | `open ... or die`; **L58 unchecked `open META`** | Silent metadata write loss; exits `$!` | File I/O | Check L58; `66` (`EX_NOINPUT`), `73` (`EX_CANTCREAT`) |
| `pipelines/generatessn/stats/stats.pl` | 14, 33, 35, 46–47, 52 | `open or die`; `close DIR` bug; **unchecked `system("touch ...")`**; unchecked backticks `grep \| wc -l`; **unchecked `open FILE` (L52)** | Corrupt stats / silent failures | Unchecked Subprocess / I/O | Remove dead `close DIR`, check `open`/write (`66`/`73`), count in Perl |
| `pipelines/gnt/create_gnns.pl` | 39, 48–50, 70–75, 114–116, 170 | DB `die` (`255`); L48 `if (not $idMap)` never triggers on `{}`; **no check after `retrieveClusterData()` / `Hubs->new()`**; L115 `die "Unable to save GND"` (`255`) on 0 ENA matches | **Mode 4** dies `255` with misleading I/O msg (4a) or **exits `0` silently** with empty GNNs (4b/4c) | **User Input Gap (Mode 4)** / DB | Check `%$idMap` -> `87` (`EX_EFI_INVALID_SSN`); check ENA context/hubs -> **`83` (`EX_EFI_NO_GENOMIC_CONTEXT`)**; DB -> `75`/`78`; GND write fail -> `73`/`74`; CLI -> `64` |
| `pipelines/gnt/color_gnt_xgmml.pl` | 153, 168 | Usage & missing-file errors printed to `STDOUT`, exit `1` | Conflates CLI/missing file with runtime crash | CLI / Input | `64` (`EX_USAGE`) / `66` (`EX_NOINPUT`) to `STDERR` |
| `pipelines/gnd/create_gnd.pl` | 31–34, 79–81, 109, 118, 137 | L32–34 dead code after L31 `die`; **L79–81 `die "Unable to save GND"` on 0 ENA matches** (`255`); `open or die`; L109 `exit(not wantHelp())` | Mode 4 conflated with I/O failure (`255`) | **User Input Gap (Mode 4)** / DB / I/O | Remove dead code; check `retrieveClusterData()` -> **`83` (`EX_EFI_NO_GENOMIC_CONTEXT`)**; DB -> `75`/`78`; CLI -> `64`; I/O -> `66`/`73` |
| `pipelines/gnd/convert_metadata_to_id_list.pl` | 42, 55–56 | **L55–56 builds `$help`, NEVER prints it, and calls `exit(-1)` (wraps to `255`!)** | Silent exit `255` on missing input files! | CLI / Input Bug | Print `$help` to `STDERR`; exit `64` (`EX_USAGE`) / `66` (`EX_NOINPUT`) |
| `pipelines/neighborhoodconnectivity/color/color_ssn.pl` | 52, 107, 118 | `open or die`; usage/missing-file errors to `STDOUT`, exit `1` | Generic `1` / `$!` | CLI / Input I/O | `64` (`EX_USAGE`), `66` (`EX_NOINPUT`) to `STDERR` |
| `pipelines/shared/perl/annotate_mapping_table.pl` | 24, 93, 100, 181, 211 | DB `die` (`255`), `open or die` (`$!`), `exit(not wantHelp())` (`1`) | Unpredictable exit codes | DB / CLI / I/O | `75`/`78`, `64`, `66`, `73` |
| `pipelines/shared/perl/assign_cluster_colors.pl` | 84, 106 | `open or die` (`$!`), `exit(not wantHelp())` (`1`) | Unpredictable exit codes | CLI / Output I/O | `64`, `73` |
| `pipelines/shared/perl/color_xgmml.pl` | 82, 95 | Usage & missing-file errors to `STDOUT`, exit `1` | Generic `1` | CLI / Input | `64` (`EX_USAGE`), `66` (`EX_NOINPUT`) to `STDERR` |
| `pipelines/shared/perl/compute_conv_ratio.pl` | 70, 168, 202, 232 | `open or die` (`$!`), `exit(not wantHelp())` (`1`) | Unpredictable exit codes | CLI / File I/O | `64`, `66`, `73` |
| `pipelines/shared/perl/compute_stats.pl` | 108 | `exit(not wantHelp())` (`1`) to `STDOUT` | Generic `1` | CLI Usage | `64` (`EX_USAGE`) to `STDERR` |
| `pipelines/shared/perl/get_id_lists.pl` | 28, 109, 374, 385, 488 | DB `die` (`255`), `open or die` (`$!`), `exit(not wantHelp())` (`1`) | Unpredictable exit codes | DB / CLI / I/O | `75`/`78`, `64`, `73` |
| `pipelines/shared/perl/ssn_to_id_list.pl` | 79, 105, 138, 168, 201, 234, 255 | `open or die` x6 (`$!`), `exit(not wantHelp())` (`1`) | Unpredictable exit codes | CLI / Output I/O | `64`, `73`; check 0 nodes -> `87` (`EX_EFI_INVALID_SSN`) |
| `pipelines/shared/perl/unzip_xgmml_file.pl` | 22, 29, 31–36, 51, 55, 60, 62, 86, 90, 106 | **L33–36 `system("unzip ...")` checks `$err` string instead of `$?`**; **L90 `m/^[PK\003\004]/` broken char-class regex**; raw `die` (`255`/`$!`) | Corrupt zip can pass; non-zip starting with `P`/`K` passes `isZip()` | Subprocess / Regex Bug / Data | Fix regex to `m/^PK\x03\x04/`; check `$? != 0`; non-zip/no xgmml -> `87` (`EX_EFI_INVALID_SSN`) / `65`; `unzip` missing -> `69`; `mkdir`/`copy`/`unlink` -> `73`/`74` |
| `pipelines/cgfpidentify/create/create_identify_ssn.pl` | 60, 99, 109 | `open or die`; usage/missing-file errors to `STDOUT`, exit `1` | Generic `1` / `$!` | CLI / Input | `64`, `66` |
| `pipelines/cgfpidentify/prep/get_id_list.pl`, `make_cdhit_table.pl`, `make_identify_stats.pl` | L40/71; L39/79; L69/93 | `open or die` (`$!`), `exit(not wantHelp())` (`1`) | Generic `1` / `$!` | CLI / File I/O | `64`, `66`, `73` |
| `pipelines/cgfpquantify/create/create_quantify_ssn.pl` | 64, 98, 126, 171, 181 | `open or die` x3; usage/missing-file errors to `STDOUT`, exit `1` | Generic `1` / `$!` | CLI / File I/O | `64`, `66`, `73` |
| `pipelines/cgfpquantify/prep/get_cluster_mapping.pl`, `make_quantify_stats.pl` | L30/68; L50/78 | `open or die` (`$!`), `exit(not wantHelp())` (`1`) | Generic `1` / `$!` | CLI / File I/O | `64`, `66`, `73` |
| `pipelines/clusteranalysis/conv_ratio/collect_aa_ids.pl` | 16–18, 42, 46, 71 | Raw `die` on missing CLI args & `open` | Exits `255` / `$!` | CLI / File I/O | `64`, `66`, `73` |
| `pipelines/clusteranalysis/conv_ratio/count_msa_aa.pl` | 20–24, 38, 53–54, 77, 97 | Raw `die` on args & `open`; unchecked backtick `grep \> $msa \| wc -l` (L38) | Exits `255` / `$!`; shell hazard | CLI / I/O / Subprocess | `64`, `66`, `73`; count in Perl |
| `pipelines/clusteranalysis/conv_ratio/make_summary_tables.pl` | 20–23, 52, 80, 101–102, 147 | Raw `die` on args & `open` | Exits `255` / `$!` | CLI / File I/O | `64`, `66`, `73` |
| `scripts/color_palette_to_table.pl` | 16–21, 30, 57–62, 88, 98–100 | `system($imConvert)` -> `exit(1)`; unchecked backtick `grep` (L98); `open`/`make_path or die` | Docs build helper | External Tool / I/O | `69` (`EX_UNAVAILABLE`), `73` (`EX_CANTCREAT`) |
| `util/*.pl` (8 scripts: `clean_old_temps`, `get_annotation_fields_for_web`, `get_family_members`, `get_fasta`, `get_id_mapping_schema`, `quick_clan_count`, `quick_file_seq_count`, `sequence_count`) | Various (`die` on CLI/env/`open`, unchecked `open` in `get_fasta.pl:31`, unchecked backtick in `get_fasta.pl:66`) | Standalone admin/web utility scripts | CLI / Config / I/O | Standardize to `64`, `66`, `73`, `78`, check `$?` on `get_fasta.pl:66` (`69`) |
| `database_tools/*.pl` (17 scripts) & `database_tools/lib/IdMappingFile.pm` | Multiple (`die` on `$ENV{EFISHARED}`, args, `open`, XML parse; `exit(1)` in `builddb.pl`, `complete_id_mapping_import.pl`, `count_families.pl`; unchecked `system("rsync")` in `rsync_restart.pl:21`) | Offline DB build tooling (non-Nextflow) | Admin / DB Build | Phase 2 lower priority: standardize `64`, `66`, `73`, `78`, check `$?` |

---

### 3D. Python Libraries (`lib/pyEFI/pyEFI/*.py`, `bin/shared_args.py`, `pipelines/shared/python/network.py`, `pipelines/cgfpquantify/cdhit.py`)

| File | Line | Current Call / Gap | Pipeline Impact | Failure Category | Recommended Exit Code / Refactor |
|---|---:|---|---|---|---|
| `bin/shared_args.py` | 19, 41–54, 63–64, 87–90, 101–103 | Prints validation errors to `stdout` & returns `None`; uncaught `OSError`/`TemplateNotFound`; L90 `splitext()` tuple bug; L19 stale `conf/est/docker.config` | Pre-launch job generation fails with tracebacks or stdout errors | Library Validation / I/O | Raise `EFIConfigError` (`78`) / `EFIUsageError` (`64`) / `EFIOutputError` (`73`); fix L90 tuple bug & L19 path |
| `lib/pyEFI/pyEFI/cli.py` | 22–35 | **Calls `exit(1)` directly inside library** (L24, L35) printing to `stdout` | Violates library boundary in `plot_blast_results.py` & `plot_length_data.py` | Library Violation | Raise `ValueError` / `EFIUsageError(64)` for CLI caller to handle |
| `lib/pyEFI/pyEFI/transcode.py` | 31–45, 68–74 | **L43–45 silently swallows `pa.lib.ArrowInvalid`** -> writes empty Parquet & exits `0`; uncaught `OSError`/`ArrowException` | Corrupt/truncated BLAST TSV silently becomes empty Parquet! | Silent Failure / I/O | Only allow 0-byte empty file (`os.path.getsize(input) == 0`); re-raise `ArrowInvalid` as `65` (`EX_DATAERR`); I/O -> `66`/`73`/`74` |
| `lib/pyEFI/pyEFI/BioHMMLogo.py` | 58–64, 306, 428, 478–479 | `FileNotFoundError`, dead `ValueError` (L63–64), uncaught `StopIteration`/`ValueError`/`ZeroDivisionError` | Terminates `clusteranalysis:build_hmms` | Data Format / Math | Map missing HMM -> `66`, empty/corrupt HMM -> `65`, guard `max_height == 0` |
| `lib/pyEFI/pyEFI/ConsensusColors.py` | 27–28, 105–230 | Uncaught `ValueError`/`IndexError`/`KeyError` | Terminates HMM logo generation | Data Format | Raise `EFIDataError(65)` |
| `lib/pyEFI/pyEFI/plot.py` | 36, 81, 120–164 | Uncaught `ValueError`/`KeyError`/`OSError` on `savefig` | Terminates visualization tasks | Plot / Output I/O | Let caller map `OSError` -> `73` (`EX_CANTCREAT`), data error -> `65` |
| `lib/pyEFI/pyEFI/processing.py` | 24–34, 65–89, 108 | Uncaught pandas `EmptyDataError`/`ParserError`/`KeyError`/`ValueError`; **L88 slice bug** (`sizes[lo:-0]` is empty when `upper_bound_idx == 0`) | Corrupt outlier filtering or crash in EST/Taxonomy/ClusterAnalysis | Format / Logic Bug | Fix L88 slice (`sizes[lo:len(sizes)-hi]`); map parse errors -> `65` (`EX_DATAERR`) |
| `lib/pyEFI/pyEFI/sql_template_render.py` | 47, 53, 94, 97 | `argparse.FileType` exits `2`; uncaught `KeyError`/`ValueError`/`OSError` | Terminates SQL rendering in `est`/`generatessn`/`blast` | Template / I/O | Map `KeyError` -> `70` (`EX_SOFTWARE`), `OSError` -> `66`/`73` |
| `lib/pyEFI/pyEFI/statistics.py` | 20–26 | Raises `ValueError` if `edges > max_edges`; catches `ZeroDivisionError` -> returns `0` | Hides 1-sequence EST bug when combined with Mode 1/3 | Math / Domain | Keep `ValueError` -> `65` (`EX_DATAERR`); catch `< 2` sequences upstream (`80`/`82`) |
| `pipelines/shared/python/network.py` | 40, 94, 144, 164, 181 | Uncaught `igraph.InternalError`, `KeyError`, `OSError` | Terminates `compute_clusters` across 5 pipelines | Graph / Data / I/O | Map missing -> `66`, malformed graph/IDs -> `65`/`87`, write fail -> `73` |
| `pipelines/cgfpquantify/cdhit.py` | 54, 62, 71, 88 | **L62 calls `re.search` without `import re` (`NameError`)**; uncaught `OSError`/`KeyError`/`IndexError` | Unused/broken helper | Runtime Bug | Remove or add `import re` and proper exceptions (`65`/`66`) |

---

### 3E. Python CLI Entry-Point Scripts (`bin/*.py` & `pipelines/**/*.py`)

| File | Line | Current Call / Gap | Pipeline Impact | Failure Category | Recommended Exit Code / Refactor |
|---|---:|---|---|---|---|
| `bin/create_est_nextflow_params.py` | 32, 63–105, 171–172 | Prints to `stdout` + `exit(1)`; missing Mode 1/2/3 pre-flight checks; omits required `--input-file` check for `blast`/`fasta`/`accessions` | Launches doomed Nextflow jobs | CLI / User Input | Use `run_cli()`; `64`/`66`/`73`; add pre-flight checks for **`80`**, **`81`**, **`88`**, **`89`** |
| `bin/create_gnt_nextflow_params.py` | 29–60, 91–92 | Prints to `stdout` + `exit(1)`; **L43/L49 falsy bug skips `--nb-size 0` & `--cooc-threshold 0`** | Invalid GNT params accepted | CLI Validation Bug | Fix `is not None`; exit `64` (`EX_USAGE`) / `66` (`EX_NOINPUT`) to `stderr` |
| `bin/create_gnd_nextflow_params.py` | 33–61, 94–95 | Prints to `stdout` + `exit(1)`; **L50 falsy bug skips `--nb-size 0`**; no Mode 2 check on BLAST query | Invalid GND params accepted | CLI / User Input | Fix `is not None`; add protein check (`81`/`88`); `64`/`66` |
| `bin/create_taxonomy_nextflow_params.py` | 21, 45–76, 112–113 | Prints to `stdout` + `exit(1)`; missing `--input-file` check; no Mode 2/filter syntax check | Launches doomed Nextflow jobs | CLI / User Input | `64`/`66`; add protein (`81`) & filter spec (`89`) validation |
| `bin/create_generatessn_nextflow_params.py` | 55–57, 64–77, 79–112, 158–159 | `exit(1)` to `stdout`; **uncaught `json.JSONDecodeError` at L66** | Traceback on corrupt `params.yml` | CLI / JSON Parse | Catch `JSONDecodeError` -> `65` (`EX_DATAERR`); `64`/`66`/`73` |
| `bin/create_{cgfpidentify,cgfpquantify,clusteranalysis,colorssn,conv_ratio,nb_conn}_nextflow_params.py` & `bin/create_nextflow_job.py` (7 scripts) | `check_args()` + `open`/`json.dump` | Print to `stdout` + `exit(1)`; uncaught `OSError`; `create_nextflow_job.py` missing 6 newer pipelines | Pre-launch setup failures | CLI / I/O | Wrap in `run_cli()` -> `64` (`EX_USAGE`), `66` (`EX_NOINPUT`), `73` (`EX_CANTCREAT`) to `stderr` |
| `bin/download_file.py` | 53–59, 91–92, 142–154, 172–177, 215–258 | `sys.exit(1)` to `stdout` on download/MD5 failure; **uncaught `URLError`/`TimeoutError`/`OSError`/`IndexError`** | KBase DB download fails without retry distinction | Network / Checksum / I/O | Network/HTTP 5xx/timeout -> `75` (`EX_TEMPFAIL`); HTTP 404/bad list -> `66`/`65`; MD5 mismatch -> `65` (`EX_DATAERR`); write -> `73` |
| `pipelines/shared/python/compute_clusters.py` | 25–41, 74–85, 98–102 | **L25–41 sets `fail = True` on missing inputs but NEVER exits!** Uncaught `FileNotFoundError`/`ValueError`/`igraph` | Crashes with traceback instead of clean validation | Validation Bug / I/O | Check `if fail: sys.exit(66)`; format errors -> `65`, write -> `73` |
| `pipelines/shared/python/merge_stats.py` | 16–22, 29, 44–53 | `exit(1)` to `stdout`; **L49–50 swallows `json.JSONDecodeError`** silently; uncaught `OSError`/`AttributeError` | Silent loss of pipeline stats | Silent Failure / I/O | Fail on corrupt JSON -> `65` (`EX_DATAERR`); missing -> `66`; write -> `73` |
| `pipelines/shared/python/sanitize_xgmml.py` | 32–46 | Uncaught `FileNotFoundError`/`OSError` | Terminates 6 SSN pipelines | File I/O | `66` (`EX_NOINPUT`), `73` (`EX_CANTCREAT`), `74` (`EX_IOERR`) |
| `pipelines/shared/axa_blast/transcode_blast.py` | 11, 18–22, 65 | `--blast-output` not `required=True` (`TypeError`); `exit(1)` to `stdout`; calls `csv_to_parquet` (swallows `ArrowInvalid`) | Silent empty Parquet on corrupt BLAST shard | CLI / Silent Failure | Make required (`2`/`64`); missing -> `66`; corrupt -> `65` |
| `pipelines/shared/blastreduce/map_blast_reduce.py` | 15–16, 50–53, 70, 73, 116, 156 | Missing `required=True`; uncaught `duckdb.OutOfMemoryException`, `IOException`, `BinderException`, `OutOfRangeException` (`log10(0)`) | Terminates `est`/`convergenceratio` without OOM retry code | DuckDB / OOM / Schema | Map `OutOfMemoryException` -> `75` (`EX_TEMPFAIL`) for Nextflow memory retry; `IOException` -> `66`/`74`; `BinderException` -> `76` |
| `pipelines/shared/blastreduce/transcode_fasta_lengths.py` | 14–19, 26 | `exit(1)` to `stdout`; uncaught `OSError`/`ArrowException` | Terminates `est`/`convergenceratio` | Input / Parquet I/O | `66` (`EX_NOINPUT`), `73` (`EX_CANTCREAT`) |
| `pipelines/shared/condense/remove_self_alignments.py` | 89–92, 134, 141 | Uncaught `duckdb.Error`/`OutOfMemoryException`/`OSError` | Terminates `est` | DuckDB / OOM / I/O | `75` on OOM, `66`/`74` on I/O, `76` on schema |
| `pipelines/shared/condense/restore_condensed_sequences.py` | 67–69, 101–104, 140, 172, 212–220, 258, 265 | **L67–69 `type=bool` argparse bug**; **L172 `zip(*empty)` `ValueError`**; **L220 global `args` ref**; uncaught DuckDB/Arrow/I/O errors | Terminates `est`/`convergenceratio` | CLI Bug / Empty Data / DuckDB | Fix `action='store_true'` & L220 param; empty `.clstr` -> `65`; OOM -> `75`; I/O -> `66`/`73`/`74` |
| `pipelines/shared/connectivity/get_connectivity.py` | 23–24, 47, 128–130, 145, 222, 235 | `sys.exit("msg")` (`1`); **L128–130 silently ignores nonexistent `--cdhit`**; uncaught `OSError`/`ValueError` | Silent wrong repnode connectivity if `--cdhit` missing | CLI / Silent Fallback / I/O | Missing required arg -> `64`; nonexistent `--cdhit` -> `66`; bad cmap -> `64`; write -> `73` |
| `pipelines/shared/connectivity/make_color_ramp.py` | 26–27, 50, 63–64, 115, 148 | **L26–27 silently ignores nonexistent `--input-file`** -> blank PNG with exit `0`; uncaught `OSError`/`ValueError` | Silent blank legend | Silent Fallback / I/O | Nonexistent `--input-file` -> `66`; parse -> `65`; `savefig` -> `73` |
| `pipelines/shared/statistics/conv_ratio.py` | 20–28, 37–39, 46–48 | `exit(1)` to `stdout`; uncaught `ArrowInvalid`/`ValueError`/`OSError` | Terminates `est`/`convergenceratio` | Input / Math / I/O | `66` (`EX_NOINPUT`), `65` (`EX_DATAERR`), `73` (`EX_CANTCREAT`) |
| `pipelines/shared/visualization/compute_length_histogram.py` | 30–49, 93–115, 139–147, 205–214, 229–231 | `sys.exit(1)` on missing input; uncaught `StopIteration` (empty file L32), `IndexError` (L143), `ValueError`, `OSError` | Terminates `est`/`taxonomy`/`clusteranalysis` | CLI / Format / I/O | `64` (`EX_USAGE`), `66` (`EX_NOINPUT`), `65` (`EX_DATAERR`), `73` (`EX_CANTCREAT`) |
| `pipelines/shared/visualization/export_length_histogram_json.py` | 49–54, 60–61, 70, 72–74 | `exit(1)` to `stdout`; **L72–74 returns exit `0` without writing JSON on empty df** | Crashes Nextflow `visualize_length_histograms` with missing output! | Silent Exit 0 -> NF Crash | `64`/`66`/`65`/`73`; on empty df write valid empty JSON or fail with `82`/`65` (never exit `0` missing declared output) |
| `pipelines/shared/visualization/plot_length_data.py` | 42, 46–50, 57, 59–61, 64–84 | `exit(1)` to `stdout`; **L59–61 returns exit `0` without writing PNGs on empty df** | Crashes Nextflow `visualize_length_histograms` & `MAKE_HISTOGRAMS`! | Silent Exit 0 -> NF Crash | `64`/`66`/`65`/`73`; render "No Data Available" placeholder or fail cleanly before plotting |
| `pipelines/est/visualization/export_blast_results_plot_json.py` | 51–53, 59–60, 68–132 | `exit(1)` to `stdout`; uncaught `ArrowInvalid`/`KeyError`/`OSError` | Terminates `est` | Input / Schema / I/O | `66`, `65`/`76`, `73` |
| `pipelines/est/visualization/plot_blast_results.py` | 58, 62–66, 84–147 | `exit(1)` to `stdout`; uncaught Parquet/`KeyError`/`savefig` `OSError` | Terminates `est` | CLI / Input / I/O | `64`, `66`, `65`, `73` |
| `pipelines/est/statistics/render_boxplotstats_sql_template.py`, `pipelines/generatessn/threshold/render_threshold_blast_sql_template.py`, `pipelines/shared/axa_blast/render_prereduce_sql_template.py` | `check_args()` + `render()` | `exit(1)` to `stdout`; `--blast-output` not `required=True` (`TypeError` in `boxplotstats`); `render_threshold` skips `--filtered-ids-file` check | Terminates `est`/`generatessn` | CLI / Input / Template | Make required (`2`/`64`); missing input -> `66`; template error -> `70`/`73` |
| `pipelines/shared/blastreduce/render_reduce_sql_template.py`, `pipelines/shared/condense/{render_restore_sql_template,restore_condensed_sequences_old,transcode_restored_blast}.py` | Various | Legacy unused `*_old` scripts with `exit(1)` to `stdout`, unchecked args, silent edge drops | Unused legacy scripts | Legacy | Deprecate/remove alongside `blastreduce_old` & `restore_condensed_old` |
| `pipelines/cgfpquantify/shortbred/merge_shortbred.py` | 125–132, 145–162, 231 | Bare `except:` -> `sys.exit("...")` (`1`); uncaught `IndexError`/`ValueError`; unclosed file handles | Terminates `cgfpquantify` | I/O / Format | Use `with open(...)` (`66`/`73`); format parse -> `65` (`EX_DATAERR`) |
| `pipelines/clusteranalysis/logo/convert_hmm_to_skylign_json.py` | 20–25 | Uncaught `BioHMMLogo` & file write `OSError` | Terminates `clusteranalysis` | Input / Format / I/O | `66` (`EX_NOINPUT`), `65` (`EX_DATAERR`), `73` (`EX_CANTCREAT`) |
| `pipelines/convergenceratio/statistics/merge_conv_ratios.py` | 19–21, 47–48, 53–65, 89–103, 153–175 | `exit(1)`/`sys.exit(1)`; **L53–65 swallows all `Exception`** (corrupt `"None"` rows); **L162–171 `None['ratio']` raises `TypeError`, bypassing dead `except KeyError`** | Silent stats corruption or traceback | Silent Failure / Logic Bug / I/O | Propagate bad BLAST JSON -> `65`; fix L162 `if ssn_metrics is None`; `64`/`66`/`73` |
| `pipelines/taxonomy/statistics/update_import_stats.py` | 16–23, 37–40, 52–54 | `exit(1)` to `stdout`; uncaught `OSError`/`JSONDecodeError`/`TypeError` | Terminates `taxonomy` | Input / JSON / I/O | `66` (`EX_NOINPUT`), `65` (`EX_DATAERR`), `73` (`EX_CANTCREAT`) |

---

### 3F. Nextflow Workflows (`pipelines/**/*.nf`) & Configs (`conf/*.config`)

| File | Line | Current Call / Gap | Pipeline Impact | Failure Category | Recommended Exit Code / Refactor |
|---|---:|---|---|---|---|
| `conf/*.config` (all 7 files) | Global | **0 `errorStrategy`, 0 `maxRetries`, 0 `process.shell` `pipefail`** | No retries on OOM/timeout/DB glitch; pipes swallow errors; user errors treated identically to crashes | Orchestration Gap | Include shared `conf/error_handling.config` (Section 1.2) in all profiles |
| `conf/kbase.config` | 8–10 | Missing default `memory` and `cpus` in `process {}` | `memoryBudget(task.memory)` throws `IllegalArgumentException` | Config Bug | Add `cpus = 1; memory = 8.GB` |
| `conf/pbstorque.config` | 60–61, 69–70, 78–79, 87–88, 97–98, 107–108, 117–118, 124–125, 134–135, 143–144 | Duplicate `clusterOptions = ...` assignments in all 10 `withLabel` blocks | Second assignment overwrites `nodes=1:ppn=1` | Config Bug | Merge into single `clusterOptions = "-l nodes=1:ppn=1,walltime=..."` |
| `conf/docker.config` & `conf/singularity.config` | `docker.config:21` | `params.shortbred_src_dir` inside `process {}` in Docker; omitted in Singularity | Mis-scoped param / broken ShortBRED under Singularity | Config Bug | Move to top-level `params {}` in both configs |
| `pipelines/shared/nextflow/sequence.nf` | 41–54 | `filter_ids` does not pass `--min-sequences` | **Mode 3** undetected at filter stage | User Input Gap | Pass `--min-sequences` (`2` for EST, `1` for Taxonomy/GenerateSSN) -> `82` |
| `pipelines/shared/nextflow/sequence.nf` | 124 | `error "Mode '${params.import_mode}' not yet implemented"` | Valid Nextflow fail-fast | Config Error | Keep `error(...)`; validate in params scripts (`78`) |
| `pipelines/shared/nextflow/sequence.nf` | 170–184 | `get_source_ids_blast`: no pre-BLAST protein check; **L180 `awk \| sort` without `pipefail`**; L183 `echo ...; exit 1` to `stdout` | **Mode 2** wastes full `blastp`; conflates DNA with 0-hit protein | User Input / Pipe | Add pre-BLAST protein check (`81`/`88`); enable `pipefail`; 0 hits -> **`84`** to `stderr` |
| `pipelines/shared/nextflow/sequence.nf` | 226–242 | `validate_fasta_file`: **L235 `cat \| seqkit` without `pipefail`**; L237 `grep -c ">"` bypassable; L239 `exit 1` to `stdout`; no nucleotide check | **Mode 1** bypassable & false-positives with `--families`; **Mode 2** undetected | User Input / Pipe | Replace with dedicated protein+count validator -> **`80`** / **`81`** to `stderr`; skip `<2` if `params.families` set |
| `pipelines/est/subworkflows/import.nf` | 13–27, 92 | `cat_fasta_files`: L19/L26 check only `[ -s all_sequences.fasta ]` (bytes > 0) and exit `1` to `stdout`; L92 `.ifEmpty { error ... }` | 1-sequence FASTA (e.g., `ZZINPUTSEQ` in Mode 3b) passes into `ALL_BY_ALL` -> silent exit `0` | User Input Gap | Check sequence count `>= 2` (exit **`82`**/**`80`**/**`86`** to `stderr`) |
| `pipelines/est/subworkflows/reporting.nf` | 135–145 | `if/else if` on `params.sequence_version` lacks `else` branch | Unrecognized value causes NPE at L145 | Config Error | Add `else { error "Invalid sequence_version: ${params.sequence_version}" }` |
| `pipelines/shared/nextflow/blast.nf` | 245–254 | `sort_and_split_fasta`: **`seqkit sort ... \| seqkit split2 ...` without `pipefail`** | `seqkit sort` failure silently swallowed | Unchecked Pipe | Global `shell = ['/bin/bash', '-euo', 'pipefail']` |
| `pipelines/shared/nextflow/reporting.nf` | 8–28 | `visualize_length_histograms` expects non-optional `*.json` & `*.png`, but Python scripts exit `0` without writing on empty df | Cryptic `Missing output file(s)` Nextflow crash | Process/Script Mismatch | Fail upstream at `filter_ids` (`82`) AND ensure Python scripts never exit `0` without writing outputs |
| `pipelines/gnt/gnt.nf` | 114–124 | Runs 100% of `COLOR_AND_RETRIEVE` before checking ENA context; L83 hardcodes literal `cluster_colors.txt` | **Mode 4** wastes full Color SSN before failing late or silently exiting `0` | **User Input Gap (Mode 4)** | Insert fast batch ENA + cluster pre-flight process after `get_ssn_id_info` -> **`83`** / **`87`** |
| `pipelines/gnd/gnd.nf` | 71–85, 188 | `run_blast`: no pre-BLAST protein check; **L81 `awk \| sort` without `pipefail`**; L84 `exit 1`; L188 `error(...)` | **Mode 2** wastes `blastp` | User Input / Pipe | Add pre-BLAST protein check (`81`/`88`); enable `pipefail`; 0 hits -> **`84`** |
| `pipelines/clusteranalysis/subworkflows/length_histograms.nf` | 11–29 | `if/else` skips `plot_length_data.py` on empty histogram but `path("${id}.png")` is NOT `optional: true` | Cryptic `Missing output file(s)` Nextflow crash | Process Contract Bug | Add `optional: true` or handle empty cluster upstream |
| `pipelines/clusteranalysis/subworkflows/msa.nf` | 14, 34–37, 45, 143 | `muscle5_align` L14 unguarded `grep -c ">"`; `muscle3_align` L45 `maxHours <= 0` hazard; `run_clustal_omega` L143 blanket `errorStrategy 'ignore'` | Spurious failures or masked broken installs | Process Error Handling | Guard `grep`; clamp `maxHours >= 1`; narrow `ignore` to transient/signal codes only |
| `pipelines/clusteranalysis/subworkflows/prepare.nf` & `pipelines/convergenceratio/convergenceratio.nf` | `prepare.nf:37`, `convergenceratio.nf:88` | `COUNT=$(grep -c "^>" ${fasta})` exits `1` under `-e` if 0 headers match | Cryptic exit `1` on malformed FASTA | Shell Guard | Use `COUNT=$(grep -c "^>" "${fasta}" \|\| true)` and validate `COUNT` explicitly |
| `pipelines/cgfpidentify/cgfpidentify.nf` & `pipelines/cgfpquantify/cgfpquantify.nf` | `identify:76–83`, `quantify:76–82` | Unset/unknown `params.sb_identify_method` leaves `sb_src = ""` -> executes `python /shortbred_*.py` | Cryptic Python `Errno 2` failure | Config Error | Validate `params.sb_identify_method` & `params.shortbred_src_dir` with `error(...)` |
| `pipelines/cgfpquantify/helper/merge_results.nf` | 20 | Missing `AvgGenomeSize.txt` silently drops `-g` flag | Outputs un-normalized data under `_genome_normalized` filename with exit `0`! | Silent Failure | Fail fast (`66` `EX_NOINPUT`) if `ags_normalized` requested and file missing |
| `pipelines/shared/nextflow/util.nf` | 10–15, 204, 247–287 | `memoryBudget` throws `IllegalArgumentException` on null mem; `writeRunCompletion` records `workflow.exitStatus` | Crashes under `kbase.config`; good hook for `efi-web` | Utility / Reporting | Emit structured `error_summary.json` with standardized code (`80–89`, `64–78`) in `writeRunCompletion()` |

---

## 4. Prioritized Phase 2 Checklist: POD Updates & Getting Started Guide Rewrite

### 4.1 POD Coverage Quantitative Summary
- **Active Perl files (`lib/`, `pipelines/`, `util/`, `scripts/`):** `141` total (`97` `.pm`, `44` `.pl`) + `18` in `database_tools/` (`17` `.pl`, `1` `.pm`) = **`159` files**.
- **Zero POD:** **`80 / 141`** active files (`53` `.pm`, `27` `.pl`) + **`18 / 18`** `database_tools/` = **`98 / 159` (61.6%)**.
- **Partial POD (missing `DIAGNOSTICS` / `EXIT STATUS`):** **`61 / 141`** active files (`44` `.pm`, `17` `.pl`).
- **Complete POD including `DIAGNOSTICS` / `EXIT STATUS`:** **`0 / 159` (0%)**.
- **Legacy Dead Code (`lib/EST/*.pm` — 11 files):** Exclude from Phase 2 POD work; schedule for archival/removal.

### 4.2 Prioritized Phase 2 POD Checklist

#### P0 — Critical: Fix Broken POD Syntax (`podchecker` Failures) & Stale/Incorrect Flags/Signatures
1. **Fix POD Tooling First:**
   - [ ] `scripts/podcheck:40` — define missing `printUsage()` sub (currently crashes on `--help`), document `--help` in POD, and extend `Makefile:30` to check `lib/` and `util/` in addition to `pipelines/`.
   - [ ] `scripts/pod2rst.sh:14–23` — handle `.pm` extensions properly (don't run `perl $1 --help` on `.pm` modules!), remove legacy `src/` stripping, and auto-create (`mkdir -p`) missing `docs/source/...` directories.
2. **Active `.pl` Scripts with Stale/Wrong CLI Flags or Copy-Pasted POD (9 files):**
   - [ ] `pipelines/shared/import/get_sequence_ids.pl` — replace 4 nonexistent flags (`--efi-config` -> `--efi-config-file`, `--sequence-ids-file` -> `--source-ids-file`, `--output-metadata-file` -> `--source-meta-file`, remove `--output-sunburst-ids-file-`); document 3 missing flags (`--domain`, `--domain-family`, `--unmatched-ids`); add `fasta` to `--mode` list (L277); fix default `source_stats` (L316) & copy-pasted comment (L141); note `Family.pm` does not support `SSF`/`G3DSA` (L207–208).
   - [ ] `pipelines/shared/import/filter_ids.pl` — fix `--efi-config` -> `--efi-config-file`; fix **broken** `--filter min_seq_length`/`max_seq_length` -> `min-seq-length`/`max-seq-length` (also fix `Config/Filter.pm:39` `--help` string); fix default `import_stats.json` (L238); document `--filter explicit-ids-file`, `--sequence-version`, `--output-dir`; fix `podchecker` warnings (L230, L242).
   - [ ] `pipelines/shared/import/get_sequences.pl` — mark `--sequence-ids-file` as required (matches `Config/Sequences.pm:32`); document `--user-sequence-file`.
   - [ ] `pipelines/shared/import/get_sunburst_data.pl` — fix `--efi-config` -> `--efi-config-file`; document `--output-dir`; fix `(required, default value)` labels & copy-pasted `--sunburst-stats-file` help in `Config/Sunburst.pm:35`.
   - [ ] `pipelines/est/import/import_fasta.pl` — fix `--uploaded-fasta-file` (L175) & `--user-uploaded-file` (L183) -> `--uploaded-fasta`; fix default `all_sequences.fasta` (L202); document `--output-dir`.
   - [ ] `pipelines/gnt/color_gnt_xgmml.pl` — fix `--color-ssn` (L186, L203) -> `--color-gnt-ssn`.
   - [ ] `pipelines/gnt/create_gnns.pl` — rewrite copy-pasted `NAME` (L183 currently describes `color_xgmml.pl`).
   - [ ] `pipelines/neighborhoodconnectivity/color/color_ssn.pl` — fix reversed `--color-map` column order (L160–161: code parses `id, value, color`, not `id, color, value`); document `--color-name`; reconcile `Neighborhood Connectivity` vs `Neighborhood Connectivity Color` (L143 vs L166).
   - [ ] `pipelines/est/import/append_blast_query.pl` — add missing `OPTIONS` section; fix `podchecker` warning (L80) & missing `get_default_path` import (L13/L58).
   - [ ] `pipelines/shared/perl/{compute_stats,compute_conv_ratio,annotate_mapping_table,ssn_to_id_list,get_id_lists}.pl` — fix copy-pasted `--help` desc in `compute_stats.pl:99`; align optional/required brackets in SYNOPSIS (`compute_conv_ratio.pl`, `annotate_mapping_table.pl`, `ssn_to_id_list.pl`); fix `C<<SOURCE>>` syntax and CLI values (`uniprot`/`uniref90`/`uniref50`) in `get_id_lists.pl:521,578`.
3. **Active `.pm` Modules with `podchecker` Errors or Broken/Reversed Signatures (15 files):**
   - [ ] `lib/EFI/Annotations.pm` — fix 3 `podchecker` syntax errors (`B<EFI::Annotations::Fields)` missing `>` at L1323, L1370, L1388), fix `$attr->{...}` hash bugs (L1348, L1380), document 9 missing public subs.
   - [ ] `lib/EFI/GNT/GNN/TableWriter.pm` — fix `podchecker` error `=Parameters` -> `=head4 Parameters` (L265); document `saveIdsWithNoContext()`.
   - [ ] `lib/EFI/SSN/AttributeWriter/Handler.pm` — fix `podchecker` error `=over C<$attrName>` (L166), reversed XML escapes (L151, L182), and nonexistent `AttributeHandler::Color` ref (L188).
   - [ ] `lib/EFI/GNT/GND.pm` — fix **reversed** `save($gndFile, $gnn, $metadata, %args)` signature (L495, L515, L519, L545) and self-contradictory overwrite semantics (L521 vs L541).
   - [ ] `lib/EFI/Database/Schema.pm` — fix broken `@EXPORT_OK` (`get_dbi` -> `get_supported_dbi`, L23) and SYNOPSIS syntax error (L87).
   - [ ] `lib/EFI/GNT/GNN.pm` — remove nonexistent `EFI::GNT::GNN::Database` from SYNOPSIS (L180); add required `gnt_anno` & optional `neighborhood_size` to `new()` (L213); fix `getWarnings()` return type (list, not arrayref, L265).
   - [ ] `lib/EFI/GNT/GNN/Hubs.pm` — add required `seq_cluster_id_map` to `new()` (L447), optional `$skipSingletons` to `getClusterHubNumbers()` (L473), document exported constants, fix `podchecker` warning (L386).
   - [ ] `lib/EFI/SSN/AttributeWriter/Handler/ColorNode.pm` (plus `Color.pm` L188 & `GNT.pm` L164) — remove nonexistent `getStats()` (L163), fix `color_map` value format (hashref, not arrayref, L150–153), fix stale `output_ssn` -> `output_file` in all 3 handlers.
   - [ ] `lib/EFI/Import/Config.pm` — document `--efi-config-file` and `--efi-db`.
   - [ ] `lib/EFI/Import/Filter/Taxonomy.pm` — fix contradictory condition `"operator": "="` example (L166–168), stray `>` (L223), add `DESCRIPTION` & `METHODS`.
   - [ ] `lib/EFI/Import/SequenceDB.pm` — document 4th param `$userSequences` in `getSequences()` (L188, L216).
   - [ ] `lib/EFI/Import/Domains.pm` & `lib/EFI/Import/Util.pm` — fix crashing SYNOPSIS (`dbh` missing); add `DESCRIPTION`/`METHODS` to `Util.pm`; document `getRegion()` in `Domains.pm`.
   - [ ] `lib/EFI/Options.pm` — document 5th param `$defaultVal` in `addOption()` (L318); remove unreachable `exit(1)` after `die` in SYNOPSIS (L279, L391).
   - [ ] Signature/export updates in `lib/EFI/Util/FileStats.pm` (`save_stats`), `lib/EFI/Sequence.pm`, `lib/EFI/Sequence/Type.pm`, `lib/EFI/SSN/Util/ID.pm`, `lib/EFI/SSN/XgmmlReader.pm`, `lib/EFI/Util/FASTA.pm`, `lib/EFI/Xgmml/Writer.pm`, `lib/EFI/GNT/Annotations.pm`, `lib/EFI/GNT/GNN/XgmmlWriter.pm`, plus `podchecker` warnings in `GND/Schema.pm`, `Neighborhood.pm`, `IdMapping.pm`.

#### P1 — High: Write Complete POD (`NAME`, `SYNOPSIS`, `DESCRIPTION`, `OPTIONS`/`METHODS`, `DIAGNOSTICS`/`EXIT STATUS`) for Zero-POD Active Pipeline Scripts & Core Modules
- **18 Active Pipeline `.pl` Scripts Missing All POD:**
  - EST: `pipelines/est/split_fasta/split_fasta.pl`, `pipelines/est/visualization/retrieve_sequence_lengths.pl`
  - GenerateSSN: `pipelines/generatessn/annotations/get_annotations.pl`, `pipelines/generatessn/create/create_ssn.pl`, `pipelines/generatessn/filter/filter_fasta.pl`, `pipelines/generatessn/stats/stats.pl`
  - GND: `pipelines/gnd/convert_metadata_to_id_list.pl`, `pipelines/gnd/create_gnd.pl`
  - CGFP Identify (4): `pipelines/cgfpidentify/create/create_identify_ssn.pl`, `pipelines/cgfpidentify/prep/{get_id_list,make_cdhit_table,make_identify_stats}.pl`
  - CGFP Quantify (3): `pipelines/cgfpquantify/create/create_quantify_ssn.pl`, `pipelines/cgfpquantify/prep/{get_cluster_mapping,make_quantify_stats}.pl`
  - Cluster Analysis (3): `pipelines/clusteranalysis/conv_ratio/{collect_aa_ids,count_msa_aa,make_summary_tables}.pl`
- **34 Active Core `.pm` Modules Missing All POD:**
  - `lib/EFI/Annotations/Fields.pm`, `lib/EFI/SSN.pm`, `lib/EFI/SSN/XgmmlWriter.pm`, `lib/EFI/Util.pm`, `lib/EFI/Util/FileHandle.pm`, `lib/EFI/Util/CdHit/Parser.pm`
  - `lib/EFI/GNT/GND/{Uniref,Util}.pm`, `lib/EFI/GNT/GNN/TableWriter/PfamHubs.pm`
  - `lib/EFI/Import/{Filter,Logger,Source,Sources,Statistics}.pm`
  - `lib/EFI/Import/Config/{Defaults,FastaImport,Filter,Sequences,Source,Sunburst}.pm`
  - `lib/EFI/Import/Filter/{ExplicitIds,Family,Fraction,Fragment,Length}.pm`
  - `lib/EFI/Import/Source/{Accession,BLAST,FASTA,Family}.pm`
  - `lib/EFI/SSN/AttributeWriter/Handler/{ShortBredAttributes,ShortBredMarker,ShortBredQuantify}.pm`
  - Plus new Phase 2 modules: `lib/EFI/ExitCodes.pm`, `lib/EFI/Exception.pm`.

#### P2 — Medium: Add `DIAGNOSTICS` / `EXIT STATUS` Sections to All 61 Partially-Documented Active `.pl` & `.pm` Files
- [ ] Add standardized `=head2 EXIT STATUS` (referencing `EFI::ExitCodes` codes `0`, `64–78`, `80–89`) to all 17 already-documented `.pl` scripts in `pipelines/`.
- [ ] Add standardized `=head2 DIAGNOSTICS` (documenting `EFI::Exception` error codes thrown) to all 44 already-documented `.pm` modules in `lib/EFI/`.

#### P3 — Low: Standalone Utilities, `database_tools/`, and Legacy Deprecation
- [ ] Add POD to `util/*.pl` (8 scripts) and `scripts/color_palette_to_table.pl`.
- [ ] Add POD to actively maintained `database_tools/*.pl` (17 scripts) and `database_tools/lib/IdMappingFile.pm`.
- [ ] Deprecate/archive unused legacy modules (`lib/EST/*.pm` [11], `lib/BlastUtil.pm`, `lib/Constants.pm`, `lib/HandleCache.pm`, `lib/EFI/Data/LengthHistogram.pm`, `lib/EFI/EST/AlignmentScore.pm`, `lib/EFI/Import/{Sunburst,Writer}.pm`, `lib/EFI/SSN/Util/Creator.pm`, `lib/EFI/Util/System.pm`).

---

### 4.3 Getting Started Guide & Onboarding Documentation Rewrite Checklist

| Document & Lines | Specific Defect / Stale Content | Required Phase 2 Rewrite |
|---|---|---|
| **`docs/getting_started.rst` L30–34, L68–69** | Claims Docker/Singularity is ready to run after installing Nextflow, completely omitting `$EFI_DATA_DIR`. | Explicitly document `export EFI_DATA_DIR=/path/to/efi_data` (required by `conf/docker.config:18` and `conf/singularity.config:18`), plus container image pull/build instructions. |
| **`docs/getting_started.rst` L64–66** | Step 2 says "Rename the file to `nextflow`", but command runs `mv nextflow-24.04.4-all $EFIDEPS/bin` (does NOT rename it!). | Fix to `mv nextflow-24.04.4-all $EFIDEPS/bin/nextflow`. |
| **`docs/getting_started.rst` L71–96** | Manual installation lists only 4 tools (DuckDB v1.0.0, BLAST 2.2.26 `blastall` only, CD-HIT, BLAST+). Omits **7+ required tools** from `Dockerfile` (`SeqKit` v2.13.0, `MUSCLE` v5.3 & v3.8.31, `USEARCH` v9.2.64, `Clustal Omega` 1.2.4, `HMMER` v3.4, `DIAMOND` v2.2.4, `ShortBRED`, `ghostscript`, `zip`/`unzip`) and forgets to symlink `fastacmd` & `formatdb` from BLAST 2.2.26! | Sync manual installation table directly with `Dockerfile` (L3–98); document symlinking `blastall`, `fastacmd`, and `formatdb`; reconcile DuckDB CLI (`v1.0.0`) vs Python `duckdb==1.5.2`. |
| **`docs/getting_started.rst` L97–124, L145–166** | Doesn't mention `env.yml` (out of sync with `requirements.txt`); inverted double-negative logic on L160–162 (`Unless ... is not installed`); typos (`DockDB` L41, `it's` L58, `intial` L162); single backticks instead of RST double backticks (L60, L161–166); `perl_env.sh` committed in repo with hardcoded `/home/noberg/...` paths. | Fix RST markup, typos, and XML::LibXML logic; document Conda (`env.yml`) vs `venv` (`requirements.txt`) clearly; move `perl_env.sh` to `.gitignore` / template. |
| **`docs/getting_started.rst` L171–186** | "Testing and Execution" section shows **zero** execution examples and omits links to database setup, `efi.config.example`, and `bin/create_*_nextflow_params.py`. | Add end-to-end Quickstart (copy `efi.config.example`, set `EFI_DATA_DIR`, run `bin/create_est_nextflow_params.py`, execute `nextflow run`), link `databases.rst` & `testing.rst`, and document standardized exit codes (`80–83`). |
| **`docs/source/guides/databases.rst` L103–167** | L103 wrong script name (`download_efi_db.sh` -> `download_efi_dbs.sh`); L106 double `.sh.sh`; L136 `efi_202408.sqlite` vs actual `efi_db.sqlite`; **L160 broken command missing required `--fasta-db`**; L160–167 mixes `conf/docker.config` with Singularity prose and omits `$EFI_DATA_DIR`. | Fix script name, `.sh.sh` (also in `scripts/download_efi_dbs.sh:10`), filename, add `--fasta-db /data/efi/blastdb/combined.fasta`, export `EFI_DATA_DIR`, and make Docker/Singularity examples consistent. |
| **`docs/source/guides/testing.rst` L52–148** | **L108 wrong flag `--efi-config`** (actual flag in `tests/test_env.sh:99` is `--config-file`); omits 3 flags (`--blast-import-fasta-db`, `--shortbred-source-dir`, `--metagenome-db-dir`); **L148 references nonexistent `tests/modules/01_est_sequence_blast.sh`** (actual: `01a_est_family.sh`, `02a_est_blast.sh`); L131 omits `.config` suffix & `kbase.config`; L104 grammar typo. | Fix `--config-file`, document all `test_env.sh` flags, update test module script paths, and fix `tests/download_example.sh:24,32` metagenome extraction path mismatch. |
| **`docs/source/reference/params_yml.rst` L33–92** | Stale YAML keys: EST lists `num_blast_matches` (`blast_num_matches`), `exclude_fragments` (removed -> `filter`), `blast_query_file` (removed -> `input_file`); GenerateSSN lists `filter_parameter` (`threshold_metric`), `filter_min_val` (`threshold_min_val`), `ssn_title` (`job_name`), `uniref_version` (removed) and omits required `source_ids_file`. | Regenerate EST & GenerateSSN parameter tables directly from `bin/create_*_nextflow_params.py` and `conf/default_params.config`. |
| **`docs/source/reference/common_args.rst` & `bin/shared_args.py:19`** | Omits `--workflow-def`, `--templates-dir`, `--template`, `conf/pbstorque.config`, `conf/kbase.config`; `shared_args.py:19` references nonexistent `conf/est/docker.config`. | Document all `shared_args.py` flags and all 7 `conf/*.config` files; fix `conf/est/docker.config` -> `conf/docker.config`. |
| **`docs/source/pipelines/index.rst` & `bin/create_nextflow_job.py`** | Only lists 5 of 11 active pipelines (missing `cgfpidentify`, `cgfpquantify`, `clusteranalysis`, `convergenceratio`, `neighborhoodconnectivity`, `taxonomy`). | Add all 6 newer pipelines to `docs/source/pipelines/index.rst` and `bin/create_nextflow_job.py`. |
| **`docs/source/developer/documentation.rst` L69, L90, L231–245** | Broken RST link (L69), `--optional-optin` (L90), wrong path `docs/source/pipeline/` (L231), stale `src/` search path (L233, actually `pipelines/`), `To built` (L245). | Fix paths/links/typos and document the new `DIAGNOSTICS` / `EXIT STATUS` POD template & `EFI::ExitCodes`. |
| **`README.md`, `BUILD.md`, `conf/README.md`** | `README.md` has empty `[KBase]()` link (L5) and typo `respository` (L6); `BUILD.md` & `conf/README.md` are 5-line stubs missing Sphinx build instructions, `$EFI_DATA_DIR`, and profile table. | Fix links/typos and expand `conf/README.md` with the profile matrix and `error_handling.config` overview. |
