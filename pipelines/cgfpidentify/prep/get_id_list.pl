
use strict;
use warnings;

use Getopt::Long;
use FindBin;

use lib "$FindBin::Bin/../../../lib";

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_OK EX_USAGE EX_CANTCREAT);
use EFI::Options;
use EFI::SSN::Util::ID qw(resolve_mapping parse_cluster_map_file parse_metanode_map_file parse_singletons_file);


run_cli(sub {
    # Exits if help is requested or errors are encountered
    my $opts = validateAndProcessOptions();


    # Get the map of cluster number to list of IDs
    my ($clusterToId) = parse_cluster_map_file($opts->{cluster_map});

    # Get the metanode data (mapping of repnode/UniRef to UniProt)
    my ($idType, $sourceIdMap) = parse_metanode_map_file($opts->{seqid_source_map});

    my $fullClusterToId = resolve_mapping($clusterToId, $idType, $sourceIdMap);

    my $singletons = parse_singletons_file($opts->{singletons});


    my @allIds = @$singletons;
    foreach my $clusterId (keys %$fullClusterToId) {
        push @allIds, @{ $fullClusterToId->{$clusterId} };
    }

    open my $fh, ">", $opts->{id_list} or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to write to ID list file '$opts->{id_list}': $!",
    );
    $fh->print("$_\n") for (@allIds);
    close $fh;
});

















sub validateAndProcessOptions {

    my $optParser = new EFI::Options(app_name => $0, desc => "Outputs a file with all of the IDs, not just metanode IDs");

    $optParser->addOption("cluster-map=s", 1, "path to a file mapping sequence ID to cluster number", OPT_FILE);
    $optParser->addOption("seqid-source-map=s", 1, "path to a file mapping repnode or UniRef IDs in the SSN to sequence IDs within the repnode or UniRef ID cluster (optional)", OPT_FILE);
    $optParser->addOption("singletons=s", 1, "path to a file containing a list of singletons", OPT_FILE);
    $optParser->addOption("id-list=s", 1, "path to an output file containing the list of IDs", OPT_FILE);

    if (not $optParser->parseOptions() or $optParser->wantHelp()) {
        if ($optParser->wantHelp()) {
            print $optParser->printHelp();
            exit(EX_OK);
        }
        print STDERR $optParser->printHelp();
        exit(EX_USAGE);
    }

    return $optParser->getOptions();
}

