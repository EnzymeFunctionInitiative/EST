#!perl -w
use strict;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Getopt::Long;
use List::MoreUtils qw{uniq};

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_OK EX_USAGE EX_UNAVAILABLE);

$| = 1;

my $dbh;

run_cli(sub {
    eval { require Biocluster::Database; 1; } or EFI::Exception->throw(
        code    => EX_UNAVAILABLE,
        message => "Required module Biocluster::Database is not installed",
    );

    my ($configFile, $family, $unique, $statsOnly, $allClans);

    my $ok = GetOptions(
        "config=s"          => \$configFile,
        "family=s"          => \$family,
        "unique"            => \$unique,
        "stats-only"        => \$statsOnly,
        "all-clans"         => \$allClans,
    );
    if (!$ok) {
        EFI::Exception->throw(code => EX_USAGE, message => "Invalid command-line options.\n" . help());
    }

    $unique = 0 if not defined $unique;
    $allClans = 0 if not defined $allClans;
    $family = "" if not defined $family;

    if (not $configFile or not -f $configFile and exists $ENV{EFICONFIG}) {
        $configFile = $ENV{EFICONFIG};
    }

    if (not (defined $configFile and -f $configFile)) {
        EFI::Exception->throw(code => EX_USAGE, message => "Invalid arguments given: no config file.\n" . help());
    }
    if (not $family and not $allClans) {
        EFI::Exception->throw(code => EX_USAGE, message => "Invalid arguments given: no family.\n" . help());
    }

    my $db = Biocluster::Database->new(config_file_path => $configFile);
    $dbh = $db->getHandle();

    my @args = split(/,/, $family);

    if ($allClans) {
        @args = retrieveAllClans();
        print "Number of Clans\t", scalar(@args), "\n";
        print join("\t", "Clan", "#Fams", "Total # IDs", "Unique # IDs"), "\n";
    }

    my @families;

    foreach my $item (@args) {
        if ($item =~ /^cl/i) {
            my @fams = retrieveFamiliesForClan($item);

            my @accIds;
            foreach my $fam (@fams) {
                my @ids = retrieveForFamily($fam, "PFAM");
                print join("\t", "Family", $fam, scalar @ids), "\n" if not $allClans;
                push(@accIds, @ids);
            }

            if ($allClans) {
                my @uniqueAccIds = uniq @accIds;
                print join("\t", $item, scalar(@fams), scalar(@accIds), scalar(@uniqueAccIds)), "\n";
            }
        } else {
            push(@families, $item);
        }
    }

    if ($allClans) {
        $dbh->disconnect();
        exit(EX_OK);
    }

    my @accIds;
    foreach my $fam (@families) {
        my $table = "";
        $table = "PFAM" if $fam =~ /^pf/i;
        $table = "INTERPRO" if $fam =~ /^ip/i;
        warn "Invalid family given" if not $table;

        my @ids = retrieveForFamily($fam, $table);
        print join("\t", "Family", $fam, scalar @ids), "\n";
        push(@accIds, @ids);
    }

    $dbh->disconnect();

    print "Total IDs\t", scalar @accIds, "\n";

    if ($unique) {
        my @uniqueAccIds = uniq @accIds;
        @accIds = @uniqueAccIds;
        print "Unique IDs\t", scalar @uniqueAccIds, "\n";
    }

    if (not $statsOnly) {
        foreach my $id (@accIds) {
            print $id, "\n";
        }
    }
});









sub retrieveAllClans {
    my $sql = "select distinct clan_id from PFAM_clans where clan_id != '' order by clan_id";
    my $sth = $dbh->prepare($sql);
    $sth->execute;

    my @clans;
    while (my $row = $sth->fetchrow_arrayref) {
        push @clans, $row->[0];
    }

    return @clans;
}

sub retrieveFamiliesForClan {
    my ($clan, $table) = @_;

    my $sql = "select pfam_id from PFAM_clans where clan_id = '$clan'";
    my $sth = $dbh->prepare($sql);
    $sth->execute;

    my @fams;
    while (my $row = $sth->fetchrow_arrayref) {
        push @fams, $row->[0];
    }

    return @fams;
}

sub retrieveForFamily {
    my ($family, $table) = @_;

    my $sql = "select accession from $table where id = '$family'";
    my $sth = $dbh->prepare($sql);
    $sth->execute;

    my @ids;
    while (my $row = $sth->fetchrow_arrayref) {
        #print $row->[0], "\n";
        push @ids, $row->[0];
    }

    return @ids;
}


sub help {
    return <<HELP;
Usage: $0 --family=family_list [--unique --config=config_file_path]

    --family        one or more comma-separated families or Pfam clans
    --unique        output a unique list of accession IDs (accession IDs may be in multiple families)
    --stats-only    only output the statistics, don't output the accession IDs

HELP
    ;
}


