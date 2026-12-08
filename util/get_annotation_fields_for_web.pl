#!/usr/bin/env perl

use strict;
use warnings;

use FindBin;
use Getopt::Long;

use lib "$FindBin::Bin/../lib";
BEGIN {
    if ($ENV{EFISHARED}) {
        unshift @INC, $ENV{EFISHARED};
    }
}

use EFI::Annotations;
use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_USAGE EX_CANTCREAT);

run_cli(sub {
    my ($annoOut);
    my $result = GetOptions(
        "out=s" => \$annoOut,
    );
    if (!$result || !$annoOut) {
        EFI::Exception->throw(code => EX_USAGE, message => "Usage: get_annotation_fields_for_web.pl --out <FILE>");
    }

    my $annoData = EFI::Annotations::get_annotation_data();

    my @ids = sort { $annoData->{$a}->{order} <=> $annoData->{$b}->{order} } keys %$annoData;

    # Always include these attributes
    my %excludes = (
        "ACC" => 1,
        "ACC_CDHIT" => 1,
        "ACC_CDHIT_COUNT" => 1,
        "Cluster Size" => 1,
        "STATUS" => 1,
        "Sequence" => 1,
        "seq_len" => 1,
        "Sequence_Source" => 1,
        "Cluster_ID_Sequence_Length" => 1,
        "UniRef50_IDs" => 1,
        "UniRef50_Cluster_Size" => 1,
        "UniRef90_IDs" => 1,
        "UniRef90_Cluster_Size" => 1,
        "UniRef100_IDs" => 1,
        "UniRef100_Cluster_Size" => 1,
    );

    open my $outFh, ">", $annoOut or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to write to annotation output file '$annoOut': $!",
    );

    foreach my $id (@ids) {
        next if exists $excludes{$id};
        print $outFh join("\t", $id, $annoData->{$id}->{display}), "\n";
    }

    close $outFh;
});


