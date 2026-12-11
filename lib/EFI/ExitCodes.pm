package EFI::ExitCodes;

use strict;
use warnings;
use Exporter qw(import);

# Unified cross-language exit codes for EFI-EST / EFI-GNT.
# All application exit codes are strictly < 124 to avoid collisions with
# GNU timeout (124), shell errors (126-127), POSIX/scheduler signals (128+N),
# and Perl raw die/exit(-1) (255).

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
    0  => 'EX_OK',
    1  => 'EX_GENERAL',
    2  => 'EX_CLI_USAGE',
    64 => 'EX_USAGE',
    65 => 'EX_DATAERR',
    66 => 'EX_NOINPUT',
    69 => 'EX_UNAVAILABLE',
    70 => 'EX_SOFTWARE',
    71 => 'EX_OSERR',
    73 => 'EX_CANTCREAT',
    74 => 'EX_IOERR',
    75 => 'EX_TEMPFAIL',
    76 => 'EX_PROTOCOL',
    77 => 'EX_NOPERM',
    78 => 'EX_CONFIG',
    80 => 'EX_EFI_FASTA_SINGLE_SEQ',
    81 => 'EX_EFI_NUCLEOTIDE_SEQ',
    82 => 'EX_EFI_TAXONOMY_EMPTY',
    83 => 'EX_EFI_NO_GENOMIC_CONTEXT',
    84 => 'EX_EFI_BLAST_NO_HITS',
    85 => 'EX_EFI_MAX_EDGES_EXCEEDED',
    86 => 'EX_EFI_EMPTY_SOURCE',
    87 => 'EX_EFI_INVALID_SSN',
    88 => 'EX_EFI_INVALID_QUERY_FORMAT',
    89 => 'EX_EFI_INVALID_FILTER_SPEC',
);

my @CONSTANTS = qw(
    EX_OK
    EX_GENERAL
    EX_CLI_USAGE
    EX_USAGE
    EX_DATAERR
    EX_NOINPUT
    EX_UNAVAILABLE
    EX_SOFTWARE
    EX_OSERR
    EX_CANTCREAT
    EX_IOERR
    EX_TEMPFAIL
    EX_PROTOCOL
    EX_NOPERM
    EX_CONFIG
    EX_EFI_FASTA_SINGLE_SEQ
    EX_EFI_NUCLEOTIDE_SEQ
    EX_EFI_TAXONOMY_EMPTY
    EX_EFI_NO_GENOMIC_CONTEXT
    EX_EFI_BLAST_NO_HITS
    EX_EFI_MAX_EDGES_EXCEEDED
    EX_EFI_EMPTY_SOURCE
    EX_EFI_INVALID_SSN
    EX_EFI_INVALID_QUERY_FORMAT
    EX_EFI_INVALID_FILTER_SPEC
);

our @EXPORT_OK = (@CONSTANTS, qw(%CODE_NAMES exit_code_name is_valid_exit_code));
our %EXPORT_TAGS = (
    all       => \@EXPORT_OK,
    constants => \@CONSTANTS,
);

sub exit_code_name {
    my ($code) = @_;
    return 'EX_GENERAL' unless defined $code;
    return $CODE_NAMES{$code} // 'EX_GENERAL';
}

sub is_valid_exit_code {
    my ($code) = @_;
    return 0 unless defined $code && $code =~ /^\d+$/;
    return ($code >= 0 && $code < 124) ? 1 : 0;
}

1;
