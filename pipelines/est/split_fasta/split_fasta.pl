#!/usr/bin/env perl

#version 0.5.0  fixed a problem where one less file was created if number of sequences were around the value of np
#version 0.8.1  rewrote program to use an array of filehandles instead of chopping into parts.
#version 0.9.0  made program more generic so that it can split up any fasta file into N parts, useful for generating pdb blast info

use strict;
use warnings;

use FindBin;
use Getopt::Long;

use lib "$FindBin::Bin/../../../lib";

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_OK EX_USAGE EX_NOINPUT EX_CANTCREAT);

run_cli(sub {
    my ($source, $parts, $help);
    my $result = GetOptions(
        "source=s" => \$source,
        "parts=i"  => \$parts,
        "help"     => \$help,
    );

    if ($help) {
        print 'Usage: perl split_fasta.pl --source SOURCE --parts PARTS

Description:
    Splits a FASTA file into approximately evenly-sized shards by round-robin
    distribution. Shards will be named "fracfile-<number>.fa". <number> starts at 1.

Options:
    --source        FASTA file to split
    --parts         number of shards to create
';
        exit(EX_OK);
    }

    if (!$result) {
        EFI::Exception->throw(code => EX_USAGE, message => "Invalid command-line options");
    }
    if (!defined $source || !length($source)) {
        EFI::Exception->throw(code => EX_USAGE, message => "Missing required --source FASTA file argument");
    }
    if (!-f $source) {
        EFI::Exception->throw(code => EX_NOINPUT, message => "Input sequence file '$source' does not exist");
    }
    if (!defined $parts || $parts < 1) {
        EFI::Exception->throw(code => EX_USAGE, message => "Number of parts (--parts) must be a positive integer");
    }

    # Open all the filehandles and store them in an array of $parts elements
    my @filehandles;
    for (my $i = 0; $i < $parts; $i++) {
        my $filenumber = $i + 1;
        my $outFile = "fracfile-$filenumber.fa";
        open(my $fh, ">", $outFile) or EFI::Exception->throw(
            code    => EX_CANTCREAT,
            message => "Could not create fractional blast file '$outFile': $!",
        );
        push(@filehandles, $fh);
    }

    # Read through sequences and write each sequence to different filehandle in round-robin fashion
    open(my $seqFh, "<", $source) or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Could not open sequence file '$source': $!",
    );
    my $sequence = "";
    my $arrayid = 0;
    while (my $line = <$seqFh>) {
        if ($line =~ /^>/ and $sequence ne "") {
            print { $filehandles[$arrayid] } $sequence;
            $sequence = $line;
            $arrayid++;
            if ($arrayid >= scalar @filehandles) {
                $arrayid = 0;
            }
        } else {
            $sequence .= $line;
        }
    }
    close $seqFh;

    print { $filehandles[$arrayid] } $sequence;
    close $_ for @filehandles;
});


