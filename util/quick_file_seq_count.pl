#!/usr/bin/env perl
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Getopt::Long;

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_USAGE EX_NOINPUT);

run_cli(sub {
    my ($inputFile);

    my $ok = GetOptions(
        "input=s" => \$inputFile,
    );
    if (!$ok || !$inputFile) {
        EFI::Exception->throw(code => EX_USAGE, message => "Usage: quick_file_seq_count.pl --input <FILE>");
    }

    my %data;

    open my $fh, "<", $inputFile or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to open '$inputFile': $!",
    );

    while (<$fh>) {
        chomp;

        my ($fam, $acc, $s, $e, $ur50, $ur90) = split /\t/;
        if (not exists $data{$fam}) {
            $data{$fam} = {
                full => { count => 0, ids => {} },
                ur50 => { count => 0, ids => {} },
                ur90 => { count => 0, ids => {} },
            };
        }

        if (not exists $data{$fam}->{full}->{ids}->{$acc}) {
            $data{$fam}->{full}->{ids}->{$acc} = 1;
            $data{$fam}->{full}->{count}++;
        }
        if (not exists $data{$fam}->{ur50}->{ids}->{$ur50}) {
            $data{$fam}->{ur50}->{ids}->{$ur50} = 1;
            $data{$fam}->{ur50}->{count}++;
        }
        if (not exists $data{$fam}->{ur90}->{ids}->{$ur90}) {
            $data{$fam}->{ur90}->{ids}->{$ur90} = 1;
            $data{$fam}->{ur90}->{count}++;
        }
    }

    close $fh;

    foreach my $fam (sort keys %data) {
        print join("\t", $fam, $data{$fam}->{full}->{count}, $data{$fam}->{ur50}->{count}, $data{$fam}->{ur90}->{count}), "\n";
    }
});



