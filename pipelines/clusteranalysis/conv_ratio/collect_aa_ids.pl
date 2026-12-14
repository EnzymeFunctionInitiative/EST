
use strict;
use warnings;

use FindBin;
use Getopt::Long;

use lib "$FindBin::Bin/../../../lib";

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_USAGE EX_NOINPUT EX_CANTCREAT);


my ($countFile, $idMappingFile, $outputDir);

run_cli(sub {
    my $result = GetOptions(
        "aa-count-file=s"   => \$countFile,
        "id-mapping=s"      => \$idMappingFile,
        "output-dir=s"      => \$outputDir,
    );

    if (!$result) {
        EFI::Exception->throw(code => EX_USAGE, message => "Invalid command-line options");
    }
    if (not $countFile) {
        EFI::Exception->throw(code => EX_USAGE, message => "Missing required --aa-count-file argument");
    }
    if (not -f $countFile) {
        EFI::Exception->throw(code => EX_NOINPUT, message => "Input --aa-count-file '$countFile' does not exist");
    }
    if (not $idMappingFile) {
        EFI::Exception->throw(code => EX_USAGE, message => "Missing required --id-mapping argument");
    }
    if (not -f $idMappingFile) {
        EFI::Exception->throw(code => EX_NOINPUT, message => "Input --id-mapping '$idMappingFile' does not exist");
    }
    if (not $outputDir) {
        EFI::Exception->throw(code => EX_USAGE, message => "Missing required --output-dir argument");
    }
    if (not -d $outputDir) {
        EFI::Exception->throw(code => EX_CANTCREAT, message => "Output directory '$outputDir' does not exist");
    }


    my $groupCounts = parseCountGroup($countFile);

    getIdListFiles($idMappingFile, $groupCounts);
});


#
# Create files for each residue count and save the IDs in the cluster to the files.
# For example, the output will be count_3.txt, count_4.txt, etc., and count_3.txt
# will contain a list of UniProt IDs that have clusters with 3 residues, etc.
#
sub getIdListFiles {
    my $file = shift;
    my $counts = shift;

    my %rev;
    foreach my $count (keys %$counts) {
        open my $fh, ">", "$outputDir/count_$count.txt" or EFI::Exception->throw(
            code    => EX_CANTCREAT,
            message => "Unable to write to output '$outputDir/count_$count.txt': $!",
        );
        map { $rev{$_} = $fh } @{$counts->{$count}};
    }

    open my $fh, "<", $file or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read id mapping file '$file': $!",
    );

    while (<$fh>) {
        chomp;
        my ($id, $clId, @junk) = split(m/\t/);
        $id =~ s/:\d+:\d+$//;
        if (exists $rev{$clId}) {
            $rev{$clId}->print($id, "\n");
        }
    }

    close $fh;
}


#
# Parse the consensus residue position file and return a hash ref that maps residue count to
# list of clusters.
#
sub parseCountGroup {
    my $file = shift;

    open my $fh, "<", $file or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read input count file '$file': $!",
    );

    my %counts;

    scalar <$fh>;
    while (<$fh>) {
        chomp;
        my ($clId, $size, $numSeq, $numUniprot, @pos) = split(m/\t/);
        push @{$counts{scalar @pos}}, $clId;
    }

    close $fh;

    return \%counts;
}


