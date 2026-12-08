#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use Getopt::Long;
use lib "$FindBin::Bin/../../../lib";

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_USAGE EX_NOINPUT EX_EFI_EMPTY_SOURCE);
use EFI::Util::FASTA qw(count_distinct_fasta_sequences validate_fasta_min_sequences);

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
            message => "Usage: validate_fasta.pl --fasta <file> [--min-sequences N] [--mode fasta|blast|family|accessions]",
        );
    }
    if (!-f $fastaFile) {
        EFI::Exception->throw(
            code    => EX_NOINPUT,
            message => "FASTA file '$fastaFile' does not exist.",
        );
    }

    if ($minSeqs > 0) {
        if ($mode eq "fasta") {
            validate_fasta_min_sequences($fastaFile, $minSeqs);
        } else {
            my $count = count_distinct_fasta_sequences($fastaFile);
            if ($count < $minSeqs) {
                EFI::Exception->throw(
                    code    => EX_EFI_EMPTY_SOURCE,
                    message => "Only $count distinct non-empty sequence(s) found after retrieval and merge; at least $minSeqs are required.",
                );
            }
        }
    }
});
