#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use Getopt::Long;
use List::MoreUtils qw(uniq);

use lib "$FindBin::Bin/../lib";

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_USAGE EX_NOINPUT);


run_cli(sub {
    my ($inputFile, $clanFile);

    my $ok = GetOptions(
        "fam=s"   => \$inputFile,
        "clans=s" => \$clanFile,
    );
    if (!$ok || !$inputFile || !$clanFile) {
        EFI::Exception->throw(
            code    => EX_USAGE,
            message => "Usage: quick_clan_count.pl --fam <FILE> --clans <FILE>",
        );
    }

    my %clanData;
    my %famToClan;

    open my $clansFh, "<", $clanFile or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to open '$clanFile': $!",
    );

    while (<$clansFh>) {
        chomp;
        my ($fam, $clan, @stuff) = split /\t/;
        next if not $clan;

        $clanData{$clan} = {fams => [], ids => [], ur50 => [], ur90 => []} if not exists $clanData{$clan};
        push @{$clanData{$clan}->{fams}}, $fam;
        $famToClan{$fam} = $clan;
    }

    close $clansFh;

    open my $famFh, "<", $inputFile or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to open '$inputFile': $!",
    );

    while (<$famFh>) {
        chomp;
        my ($fam, $acc, $s, $e, $ur50, $ur90) = split /\t/;

        next if not exists $famToClan{$fam};

        my $clan = $famToClan{$fam};

        push @{ $clanData{$clan}->{ids} }, $acc;
        push @{ $clanData{$clan}->{ur50} }, $ur50;
        push @{ $clanData{$clan}->{ur90} }, $ur90;
    }

    close $famFh;

    foreach my $clan (sort keys %clanData) {
        my @allIds = @{ $clanData{$clan}->{ids} };
        my @ids = uniq @allIds;
        my @ur50 = uniq @{ $clanData{$clan}->{ur50} };
        my @ur90 = uniq @{ $clanData{$clan}->{ur90} };
        my @fams = @{ $clanData{$clan}->{fams} };
        print join("\t", $clan, scalar(@fams), scalar(@allIds), scalar(@ids), scalar(@ur50), scalar(@ur90)), "\n";
    }
});



