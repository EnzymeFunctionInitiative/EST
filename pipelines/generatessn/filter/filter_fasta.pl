#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use Getopt::Long;

use lib "$FindBin::Bin/../../../lib";

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_USAGE EX_NOINPUT EX_CANTCREAT);


run_cli(sub {
    my ($minLen, $maxLen, $inputFasta, $outputFasta, $domainLenMeta, $idListFile);
    my $result = GetOptions(
        "minlen=s"          => \$minLen,
        "maxlen=s"          => \$maxLen,
        "fastain=s"         => \$inputFasta,
        "fastaout=s"        => \$outputFasta,
        "domain-meta=s"     => \$domainLenMeta,
        "filter-id-list=s"  => \$idListFile,
    );

    if (!$result || !$inputFasta || !$outputFasta) {
        EFI::Exception->throw(
            code    => EX_USAGE,
            message => "Usage: filter_fasta.pl --fastain <FILE> --fastaout <FILE> [--minlen N --maxlen N --domain-meta FILE --filter-id-list FILE]",
        );
    }

    $minLen = 0 if not defined $minLen;
    $maxLen = 0 if not defined $maxLen;


    my $idList = {};
    if ($idListFile) {
        $idList = getIdsFromFile($idListFile);
    }


    open my $fastaIn, "<", $inputFasta or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Cannot open input FASTA file '$inputFasta': $!",
    );
    open my $fastaOut, ">", $outputFasta or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Cannot write to output FASTA file '$outputFasta': $!",
    );
    my $sequence = "";
    my @seqLines; # keep track of individual lines in the sequence since we write them out as they come in
    my $key = "";
    my %lenMap;
    while (my $line = <$fastaIn>) {
        chomp $line;
        if ($line =~ /^>/) {
            if ($key and length $sequence >= $minLen and (length $sequence <= $maxLen or $maxLen == 0)) {
                print $fastaOut "$key\n", join("\n", @seqLines), "\n\n";
                $key =~ s/^\>(.+?):\d+:\d+$/$1/;
                $lenMap{$key} = length $sequence;
            }
            (my $upId = $line) =~ s/^>([A-Z0-9]+).*$/$1/;
            $key = (not $idListFile or $idList->{$upId}) ? $line : "";
            $sequence = "";
            @seqLines = ();
        } elsif ($key) {
            $sequence .= $line;
            push @seqLines, $line;
        }
    }
    print $fastaOut "$key\n", join("\n", @seqLines), "\n\n" if $key;
    close $fastaOut;
    close $fastaIn;


    if ($domainLenMeta) {
        my $field = "Cluster_ID_Domain_Length";
        open my $metaFh, ">>", $domainLenMeta or EFI::Exception->throw(
            code    => EX_CANTCREAT,
            message => "Cannot append to domain metadata file '$domainLenMeta': $!",
        );
        foreach my $id (keys %lenMap) {
            print $metaFh "$id\n\t$field\t$lenMap{$id}\n";
        }
        close $metaFh;
    }
});


sub getIdsFromFile {
    my $idListFile = shift;

    my %idList;

    open my $fh, "<", $idListFile or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to open id list file '$idListFile': $!",
    );
    while (<$fh>) {
        chomp;
        next if m/^\s*$/;
        $idList{$_} = 1;
    }
    close $fh;

    return \%idList;
}



