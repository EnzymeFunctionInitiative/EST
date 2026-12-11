#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use Getopt::Long;
use lib "$FindBin::Bin/../../../lib";

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_USAGE EX_NOINPUT EX_EFI_EMPTY_SOURCE);
use EFI::Util::FASTA qw(
    count_distinct_fasta_sequences
    validate_protein_fasta
    validate_blast_query_file
);

run_cli(sub {
    my ($fastaFile, $minSeqs, $mode);
    $minSeqs = 2;
    $mode = "fasta";

    my $ok = GetOptions(
        "fasta=s"         => \$fastaFile,
        "min-sequences=i" => \$minSeqs,
        "mode=s"          => \$mode,
    );
    if (!$ok || !defined $fastaFile || !length($fastaFile)) {
        EFI::Exception->throw(
            code    => EX_USAGE,
            message => "Usage: validate_fasta.pl --fasta <file> [--min-sequences N] [--mode fasta|blast|blast_query|family|accessions]",
        );
    }
    if (!-f $fastaFile) {
        EFI::Exception->throw(
            code    => EX_NOINPUT,
            message => "FASTA file '$fastaFile' does not exist.",
        );
    }

    if ($mode eq "blast_query") {
        validate_blast_query_file($fastaFile);
    } elsif ($mode eq "fasta") {
        validate_protein_fasta($fastaFile, $minSeqs);
    } elsif ($minSeqs > 0) {
        my $count = count_distinct_fasta_sequences($fastaFile, $minSeqs);
        if ($count < $minSeqs) {
            EFI::Exception->throw(
                code    => EX_EFI_EMPTY_SOURCE,
                message => "Only $count distinct non-empty sequence(s) found after retrieval and merge; at least $minSeqs are required.",
            );
        }
    }
});
