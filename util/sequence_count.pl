#!/usr/bin/env perl
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Getopt::Long;

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_USAGE EX_NOINPUT EX_UNAVAILABLE);

my ($Table, $dbh, $useUniref);

run_cli(sub {
    eval { require Biocluster::Database; 1; } or EFI::Exception->throw(
        code    => EX_UNAVAILABLE,
        message => "Required module Biocluster::Database is not installed",
    );

    my ($configFile, $family, $familyType, $apiMode);

    my $ok = GetOptions(
        "config=s"      => \$configFile,
        "family-type=s" => \$familyType,
        "family=s"      => \$family,
        "api"           => \$apiMode,
        "uniref"        => \$useUniref,
    );
    if (!$ok) {
        EFI::Exception->throw(code => EX_USAGE, message => "Invalid arguments given.\n" . help());
    }
    if (not defined $configFile) {
        EFI::Exception->throw(code => EX_USAGE, message => "Missing --config argument.\n" . help());
    }
    if (not -f $configFile) {
        EFI::Exception->throw(code => EX_NOINPUT, message => "Config file '$configFile' does not exist.");
    }
    if (not defined $familyType or not $familyType) {
        EFI::Exception->throw(code => EX_USAGE, message => "Missing --family-type argument.\n" . help());
    }

    $Table = "";
    if ($familyType =~ m/pfam/i) {
        $Table = "PFAM";
    } elsif ($familyType =~ m/i[a-z]pro/i) {
        $Table = "INTERPRO";
    } else {
        EFI::Exception->throw(code => EX_USAGE, message => "Invalid family type '$familyType' (expected pfam or interpro)");
    }

    my $db = Biocluster::Database->new(config_file_path => $configFile);
    $dbh = $db->getHandle();

    if (defined $family and length $family) {
        my @parts = split(m/,+/, $family);
        foreach my $fam (@parts) {
            retrieveForFamily($fam);
        }
    } else {
        my $sql = "select distinct id from $Table";
        my $sth = $dbh->prepare($sql);
        $sth->execute;

        while (my $row = $sth->fetchrow_arrayref) {
            my $fam = $row->[0];
            retrieveForFamily($fam);
        }
    }

    $dbh->disconnect();
});









sub retrieveForFamily {
    my ($family) = @_;

    my $sql = "select count(1) from (select distinct accession from $Table where id = '$family') temp";
    my $sth = $dbh->prepare($sql);
    $sth->execute;

    my @values;
    my $row = $sth->fetchrow_arrayref;
    if (not $row) {
        print STDERR "No members found for family $family\n";
        return;
    } else {
        push(@values, $family, $row->[0]);
        print "$family\t", $row->[0], "\n";
    }

    if ($useUniref) {
        $sql = "select count(1) from (select distinct uniref50_cluster_id from $Table where id = '$family') temp";
        $sth = $dbh->prepare($sql);
        $sth->execute;
        $row = $sth->fetchrow_arrayref;
        if ($row) {
            push @values, $row->[0];
        } else {
            push @values, "";
        }

        $sql = "select count(1) from (select distinct uniref90_cluster_id from $Table where id = '$family') temp";
        $sth = $dbh->prepare($sql);
        $sth->execute;
        $row = $sth->fetchrow_arrayref;
        if ($row) {
            push @values, $row->[0];
        } else {
            push @values, "";
        }
    }

    print join("\t", @values), "\n";
}


sub help {
    return <<HELP;
Usage: $0 --config=config_file_path --family-type=(pfam|interpro) [--family=family] [--api]
HELP
    ;
}


