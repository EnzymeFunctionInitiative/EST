
use strict;
use warnings;

use FindBin;
use Getopt::Long;

use lib "$FindBin::Bin/../../../lib";

use EFI::Exception qw(run_cli);
use EFI::ExitCodes qw(EX_OK EX_USAGE EX_NOINPUT EX_CANTCREAT);
use EFI::SSN::Util::ID qw(resolve_mapping parse_cluster_map_file parse_metanode_map_file);
use EFI::Options;


run_cli(sub {
    # Exits if help is requested or errors are encountered
    my $opts = validateAndProcessOptions();


    # Get the map of cluster number to list of IDs
    my ($clusterToId) = parse_cluster_map_file($opts->{cluster_map});

    # Get the metanode data (mapping of repnode/UniRef to UniProt)
    my ($idType, $sourceIdMap) = parse_metanode_map_file($opts->{seqid_source_map});

    # Get the node degrees from the edgelist
    my $nodeDegrees = computeNodeDegreesFromEdgelist($opts->{edgelist});

    # Get the mapping of node index to node sequence ID
    my $indexMap = parseIndexSeqidMap($opts->{index_seqid_map});

    # Compute degrees, metanode only
    my $degrees = computeDegrees($nodeDegrees, $indexMap);

    # Expand the metanodes
    my $fullNetworkIds = resolve_mapping($clusterToId, $idType, $sourceIdMap);

    my $convRatios = computeConvRatio($clusterToId, $fullNetworkIds, $degrees, $opts->{use_metanodes});

    saveConvRatioData($opts->{conv_ratio}, $convRatios);
});














#
# saveConvRatioData
#
# Save the convergence ratio data to a file
#
# Parameters:
#    $file - path to the output file
#    $data - array ref of data to save
#
sub saveConvRatioData {
    my $file = shift;
    my $data = shift;

    open my $fh, ">", $file or EFI::Exception->throw(
        code    => EX_CANTCREAT,
        message => "Unable to write to convergence ratio file '$file': $!",
    );

    $fh->print(join("\t", "Cluster Number", "Convergence Ratio", "Number of SSN Nodes", "Number of UniProt IDs", "Number of Edges"), "\n");

    foreach my $row (@$data) {
        $fh->print(join("\t", @$row), "\n");
    }

    close $fh;
}


#
# computeConvRatio
#
# Compute the cluster-based convergence ratio
#
# Parameters:
#    $clusterToId - mapping of cluster to SSN nodes (e.g. metanodes/IDs)
#    $fullClusterToId - mapping of cluster to sequences (expanded from metanodes, if relevant)
#    $degrees - node degree hash ref
#    $useMetanodes - true to use metanodes for the computation rather than full expanded UniProt IDs
#
# Returns:
#    array ref of data rows
#
sub computeConvRatio {
    my $clusterToId = shift;
    my $fullClusterToId = shift;
    my $degrees = shift;
    my $useMetanodes = shift || 0;

    # cluster to conv ratio
    my @data;

    my @clusters = sort { $a <=> $b } keys %$clusterToId;
    foreach my $cnum (@clusters) {
        my @fullIds = @{ $fullClusterToId->{$cnum} };
        my $numNodes = @{ $clusterToId->{$cnum} };
        my $numIds = @fullIds;

        my @clusterIds = $useMetanodes ? @{ $clusterToId->{$cnum} } : @{ $fullClusterToId->{$cnum} };
        my $numDegree = 0;
        foreach my $id (@clusterIds) {
            next if not $degrees->{$id};
            $numDegree += $degrees->{$id};
        }

        my $denom = $useMetanodes ? $numNodes * ($numNodes - 1) : $numIds * ($numIds - 1);
        my $convRatio = 0;
        $convRatio = $numDegree / $denom if $denom > 0;
        $convRatio = sprintf("%.2e", $convRatio);
        push @data, [$cnum, $convRatio, $numNodes, $numIds, $numDegree / 2];
    }

    return \@data;
}


#
# computeDegrees
#
# Compute the node degrees (the degree of connectivity of each node)
#
# Parameters:
#    $nd - node degrees computed from the edgelist
#    $indexMap - the mapping that comes from parseIndexSeqidMap
#
# Returns:
#    hash ref of sequence ID to degree
#
sub computeDegrees {
    my $nd = shift;
    my $indexMap = shift;

    my %degrees;
    foreach my $idx (keys %$nd) {
        $degrees{$indexMap->{$idx}} = $nd->{$idx};
    }

    return \%degrees;
}


#
# parseIndexSeqidMap
#
# Parse the file that maps node indices to sequence IDs (e.g. UniProt ID)
#
# Parameters:
#    $file - path to map file
#
# Returns:
#    hash ref mapping node index to sequence ID
#
sub parseIndexSeqidMap {
    my $file = shift;

    open my $fh, "<", $file or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to read index-seqid-map file '$file': $!",
    );

    my $header = <$fh>; # "node_index", "node_seqid", "node_size"

    my $data = {};

    while (my $line = <$fh>) {
        chomp $line;
        next if not $line;
        my ($nodeIdx, $seqId, $nodeSize) = split(m/\t/, $line);
        $data->{$nodeIdx} = $seqId;
    }

    close $fh;

    return $data;
}


#
# computeNodeDegreesFromEdgelist
#
# Read the edgelist file, where each line is an edge with the start and node indices
# being the columns and compute the degrees for each node index
#
# Parameters:
#    $file - path to edgelist file
#
# Returns:
#    hash ref of node degrees
#
sub computeNodeDegreesFromEdgelist {
    my $file = shift;

    open my $fh, "<", $file or EFI::Exception->throw(
        code    => EX_NOINPUT,
        message => "Unable to open edgelist file '$file' for reading: $!",
    );

    my %nd;
    while (my $line = <$fh>) {
        chomp $line;
        next if not $line;
        my ($n1, $n2) = split(m/[\t ]/, $line);
        $nd{$n1}++;
        $nd{$n2}++;
    }

    close $fh;

    return \%nd;
}


sub validateAndProcessOptions {

    my $optParser = new EFI::Options(app_name => $0, desc => "Outputs a file listing the convergence ratio for each cluster in the input cluster map");

    $optParser->addOption("cluster-map=s", 1, "path to a file mapping sequence ID to cluster number", OPT_FILE);
    $optParser->addOption("index-seqid-map=s", 1, "path to a file mapping the node index (edgelist ID) to sequence ID", OPT_FILE);
    $optParser->addOption("edgelist=s", 1, "path to a file with the edgelist", OPT_FILE);
    $optParser->addOption("conv-ratio=s", 1, "path to an output file to save convergence ratios", OPT_FILE);
    $optParser->addOption("seqid-source-map=s", 0, "path to a file mapping repnode or UniRef IDs in the SSN to sequence IDs within the repnode or UniRef ID cluster (optional)", OPT_FILE);
    $optParser->addOption("use-metanodes", 0, "use metanodes (e.g. SSN/UniRef nodes) to compute convergence ratio; otherwise use the full UniProt set of sequences in the cluster");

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

1;
__END__

=head1 compute_conv_ratio.pl

=head2 NAME

C<compute_conv_ratio.pl> - compute the cluster-based convergence ratio

=head2 SYNOPSIS

    compute_conv_ratio.pl --cluster-map <FILE> --index-seqid-map <FILE> --edgelist <FILE>
        --conv-ratio <FILE> [--seqid-source-map <FILE>]

=head2 DESCRIPTION

C<compute_conv_ratio.pl> computes the convergence ratio for each cluster in the input
cluster map file and outputs it to a tab-separated table.

=head3 Arguments

=over

=item C<--cluster-map>

Path to a file that maps UniProt sequence ID to a cluster number

=item C<--index-seqid-map>

Path to a file that maps the node index (value in the edgelist) to the sequence ID (e.g node label)

=item C<--edgelist>

Path to a file containing the edgelist of the SSN; each line is space-separated pair of node indices

=item C<--conv-ratio>

Path to an output file to store the convergence ratios in

=item C<--seqid-source-map>

Optional path to a file that maps metanodes (e.g. RepNodes or UniRef IDs) that are in the SSN
to sequence IDs that are within the metanode. If present the convergence ratio is calculated
by taking into account the full cluster size.

=item C<--use-metanodes>

If the input is an UniRef SSN and this flag is provided, then metanodes (e.g. SSN nodes) are used
to compute the convergence ratio.  Otherwise the UniProt sequences in the cluster are used.  If
the input is UniProt, then the number of sequences are equivalent to the number of nodes.

=back


